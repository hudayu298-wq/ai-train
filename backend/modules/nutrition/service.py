"""Owner-scoped nutrition use cases shared by HTTP and Agent tools."""
from datetime import datetime, timedelta, timezone

from fastapi import HTTPException

from . import rules
from .schemas import Meal
try:
    from ...services import privacy
except ImportError:
    from services import privacy


def today():
    return datetime.now(timezone(timedelta(hours=8))).date()


class NutritionService:
    def __init__(self, connection, clock=today):
        self.connection = connection
        self.today = clock

    def add_meal(self, meal):
        with self.connection() as db:
            db.lock_user()
            day = self.today()
            if meal.day is not None and meal.day != day:
                raise HTTPException(422, '饮食仅支持记录当天，请刷新页面后重试')
            return self._record(db, meal.model_dump(mode='json'), day)

    @staticmethod
    def _record(db, payload, day):
        key = payload['food_id']
        food = db.catalog_read('foods', key) or db.read('external_food', key)
        return rules.record_meal(db, payload, food, day.isoformat())

    def preview(self, body):
        with self.connection() as db:
            today = self.today()
            if body.day != today:
                raise HTTPException(422, '日期已变化，请刷新后重新核对这一餐')
            rows = []
            for item in body.items:
                food = db.catalog_read('foods', item.food_id) or db.read('external_food', item.food_id)
                if not food:
                    raise HTTPException(422, '食物已不可用，请重新选择')
                rows.append({'food_id': item.food_id, 'name': food['name'], 'state': food['state'],
                             'grams': item.grams, 'nutrients': rules.nutrients_for(food, item.grams)})
            logged = [r for r in db.records('meal') if r['day'] == today.isoformat()]
            profiles = db.records('profile')
            target = rules.effective_target(db, profiles[0] if profiles else None)
            projected = rules.totals(logged + rows)
            return {'day': today, 'items': rows, 'totals': rules.totals(rows), 'projected': projected,
                    'target': target, 'uncertain': sum(
                        x.portion_source not in ('weighed', 'label') for x in body.items)}

    def add_mixed_meal(self, meal):
        # One owner transaction. A conflict or tombstone on any item rolls back all writes.
        with self.connection() as db:
            db.lock_user()
            day = self.today()
            if meal.day != day:
                raise HTTPException(422, '日期已变化，请刷新后重新核对这一餐')
            records = []
            for index, item in enumerate(meal.items):
                key = f'mix-{meal.request_id}-{index}'
                payload = Meal(**item.model_dump(), day=day, meal_type=meal.meal_type,
                               request_id=key).model_dump(mode='json')
                # Bind the length as well as the order so a shorter retry cannot
                # silently succeed, or a longer retry append extra ingredients.
                payload['batch_size'] = len(meal.items)
                records.append(self._record(db, payload, day))
            return {'records': records, 'day': day.isoformat()}

    def meals(self):
        day = self.today().isoformat()
        with self.connection() as db:
            return [item for item in db.records('meal') if item['day'] == day]

    def save_label(self, body):
        from hashlib import sha256
        try:
            from ...library import FoodEntry
        except ImportError:
            from library import FoodEntry
        key = 'label_' + sha256(body.model_dump_json().encode()).hexdigest()[:32]
        kcal = body.energy / 4.184 if body.energy_unit == 'kJ' else body.energy
        try:
            entry = FoodEntry(id=key, name=body.name, category='包装食品', kcal=kcal,
                              protein=body.protein, fat=body.fat, carbs=body.carbs,
                              source_label='本人核对包装 · 每100克').model_dump()
        except ValueError:
            raise HTTPException(422, '请核对每100克的能量、营养素及单位') from None
        value = {**entry, 'basis_g': 100, 'source_kind': 'personal_label',
                 'review_status': 'user_confirmed_label', 'label': body.model_dump()}
        with self.connection() as db:
            db.lock_user()
            if db.catalog_read('foods', key):
                raise HTTPException(409, '该编号与公共食物冲突')
            privacy.require_not_deleted(db, 'external_food', key)
            if not db.read('external_food', key):
                db.write('external_food', key, value)
        return value

    def recipes(self):
        with self.connection() as db:
            return db.records('meal_recipe')

    def save_recipe(self, body):
        key = body.request_id
        value = body.model_dump(exclude={'request_id'}, exclude_none=True)
        with self.connection() as db:
            db.lock_user()
            privacy.require_not_deleted(db, 'meal_recipe', key)
            saved = db.read('meal_recipe', key)
            if saved is not None:
                if saved != value:
                    raise HTTPException(409, '编号已用于其他配方')
                return {'id': key, **saved}
            for part in body.items:
                if not (db.catalog_read('foods', part.food_id) or db.read('external_food', part.food_id)):
                    raise HTTPException(422, '配方中有不可用的食物，请重新选择')
            if len(db.records('meal_recipe', limit=100)) >= 100:
                raise HTTPException(409, '个人配方已满，请先删除不再使用的配方')
            db.write('meal_recipe', key, value)
            return {'id': key, **value}

    def delete_recipe(self, key):
        with self.connection() as db:
            db.lock_user()
            if not db.remove('meal_recipe', key):
                raise HTTPException(404, '配方不存在')
            privacy.remember_deleted(db, 'meal_recipe', key)
            return {'deleted': True}

    def summary(self):
        with self.connection() as db:
            profiles = db.records('profile')
            return rules.summary(db, self.today().isoformat(), profiles[0] if profiles else None)

    def save_diary(self, body):
        with self.connection() as db:
            db.write('nutrition_diary', self.today().isoformat(), body.model_dump())
        return body

    def delete_meal(self, record_id):
        with self.connection() as db:
            db.lock_user()
            existing = db.read('meal', record_id)
            if not existing:
                raise HTTPException(404, '记录不存在')
            day = self.today().isoformat()
            if existing['day'] != day:
                raise HTTPException(422, '该记录不属于当天，请刷新当天饮食')
            rules.invalidate_diary(db, day)
            if not db.remove('meal', record_id):
                raise HTTPException(404, '记录不存在')
            privacy.invalidate(db, reason='meal_source_deleted', domains={'nutrition'})
            privacy.remember_deleted(db, 'meal', record_id)
        return {'deleted': True}
