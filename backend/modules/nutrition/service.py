"""Owner-scoped nutrition use cases shared by HTTP and Agent tools."""
from datetime import datetime, timedelta, timezone

from fastapi import HTTPException

from . import rules
try:
    from ... import library
    from ...services import privacy
except ImportError:
    import library
    from services import privacy


def today():
    return datetime.now(timezone(timedelta(hours=8))).date()


class NutritionService:
    def __init__(self, connection, clock=today):
        self.connection = connection
        self.today = clock

    def add_meal(self, meal):
        day = self.today()
        if meal.day is not None and meal.day != day:
            raise HTTPException(422, '饮食仅支持记录当天，请刷新页面后重试')
        food = library.find_entry(self.connection, 'foods', meal.food_id)
        if not food:
            raise HTTPException(422, '食物不存在')
        with self.connection() as db:
            return rules.record_meal(db, meal.model_dump(mode='json'), food, day.isoformat())

    def meals(self):
        day = self.today().isoformat()
        with self.connection() as db:
            return [item for item in db.records('meal') if item['day'] == day]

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
