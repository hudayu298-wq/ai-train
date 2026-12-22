"""Legacy single-exercise records. Full sessions remain owned by workouts."""
from datetime import date
from . import schedule, guidance, coach_support
from uuid import uuid4

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, Field

try:
    from ... import memory, workouts
    from ...services import knowledge_store, privacy
except ImportError:
    import memory, workouts
    from services import knowledge_store, privacy


class Training(BaseModel):
    exercise_id: str
    weight_kg: float = Field(ge=0, le=500)
    sets: int = Field(ge=1, le=20)
    reps: int = Field(ge=1, le=100)
    rpe: float = Field(ge=1, le=10)
    pain: bool = False
    day: date = Field(default_factory=date.today)


def router(connection, require_weighted):
    api = APIRouter(prefix='/api/training')

    schedule.attach(api, connection)
    guidance.attach(api, connection)
    coach_support.attach(api, connection)

    @api.get('/decisions')
    def training_decisions():
        with connection() as db:
            items = memory.training_decisions(db, workouts.today(), owner_review=True)
            if items:
                guides = knowledge_store.exercise_cards(db, {row['exercise_id'] for row in items})
                for report in items:
                    if report['exercise_id'] in guides:
                        report['guide'] = guides[report['exercise_id']]
            return {'items': items}

    @api.post('')
    def add_training(training: Training):
        selected = require_weighted(training.exercise_id)
        payload = {
            **training.model_dump(mode='json'),
            'name': selected['name'],
            'weight_basis': selected['weight_basis'],
            'feedback': ('记录到不适，请停止自动加重并寻求专业评估。' if training.pain
                         else '已记录；当前版本不会自动增加重量。'),
        }
        key = str(uuid4())
        with connection() as db:
            db.write('training', key, payload)
        return {'id': key, **payload}

    @api.delete('/{record_id}')
    def delete_legacy_training(record_id: str):
        with connection() as db:
            db.lock_user()
            row = db.read('training', record_id)
            if not row:
                raise HTTPException(404, '训练记录不存在')
            if row.get('workout_id'):
                raise HTTPException(409, '逐组记录属于整次训练，请在训练记录中删除整次训练')
            db.remove('training', record_id)
            workouts.refresh_summaries(db)
            privacy.invalidate(db, reason='legacy_training_source_deleted', domains={'training'})
        return {'deleted': True}

    @api.get('')
    def get_training():
        with connection() as db:
            return db.records('training')

    return api
