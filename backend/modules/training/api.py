"""Legacy single-exercise records. Full sessions remain owned by workouts."""
from datetime import date
from . import schedule, guidance
from uuid import uuid4

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, Field

try:
    from ... import workouts
    from ...services import privacy
except ImportError:
    import workouts
    from services import privacy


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
