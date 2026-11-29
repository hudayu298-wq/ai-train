import importlib
import os
import sys
import tempfile
from pathlib import Path
from datetime import date
import pytest

from fastapi.testclient import TestClient
from sqlalchemy import delete, insert
from uuid import uuid4
from backend.test_support import assert_isolated_database

assert_isolated_database()

temp = tempfile.TemporaryDirectory()
os.environ['FIT_DATA_DIR'] = temp.name
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
entry = importlib.import_module('app')
module = importlib.import_module('legacy_api')
client = TestClient(entry.app)
PROFILE = {'age': 28, 'height_cm': 175, 'weight_kg': 70, 'sex': 'male',
           'goal': 'muscle_gain', 'experience': 'beginner', 'days': 3}
PLAN = {'name': '我的周计划', 'days': [{'name': '周一', 'exercises': [
    {'exercise_id': 'bench', 'weight_kg': 75, 'sets': 4, 'reps': 5, 'rest_seconds': 150}]}]}

@pytest.fixture(autouse=True)
def isolate_records(monkeypatch):
    monkeypatch.setenv('AGENT_ROUTING_MODE','rules')
    monkeypatch.setattr(module.auth, 'rate_limit', lambda *args, **kwargs: None)
    d = module.database
    with d.get_engine(module.DB).begin() as db:
        db.execute(delete(d.users))
        db.execute(delete(d.catalog))
        db.execute(delete(d.rate_buckets))
        user = module.auth.new_user(db, email='legacy-tests@example.com', password_hash=module.auth.DUMMY_HASH)
        db.execute(d.users.update().where(d.users.c.id == user['id']).values(role='admin'))
        token = module.auth.create_session(db, user, 'test')['access_token']
    client.headers['Authorization'] = 'Bearer ' + token
    context = d.owner_context.set(user['id'])
    module.library.initialize(module.connection)
    yield
    d.owner_context.reset(context)



def workout_payload(key='workout-test-0001', **changes):
    return {'request_id': key, 'day': module.nutrition_today().isoformat(),
        'duration_minutes': 40, 'notes': '昨晚睡眠较少，本次感觉有点疲劳',
        'exercises': [{'exercise_id': 'bench', 'notes': '下次注意控制下降',
            'detected_reps': 99, 'sets': [
                {'weight_kg': 40, 'reps': 8, 'rpe': 7, 'pain': False},
                {'weight_kg': 40, 'reps': 6, 'rpe': 9, 'pain': True}]}], **changes}


def complete_strength_profile():
    body = {'items': [{'region': r, 'exercise_id': eid, 'weight_kg': weight, 'reps': 8, 'rir': 2,
        'measured_on': module.nutrition_today().isoformat(), 'equipment_id': '', 'pain': False, 'confirmed': True}
        for r, eid, weight in [('chest', 'bench', 60), ('back', 'barbell_row', 40), ('legs', 'squat', 80)]],
        'base_revision': client.get('/api/strength-profile').json()['revision']}
    response = client.put('/api/strength-profile', json=body)
    assert response.status_code == 200, response.text
    return response.json()


def ai_result():
    return {'name': 'AI周计划', 'split_type': 'full_body', 'days': [{'name': f'训练日{i + 1}',
        'focus': 'full_body', 'session_goal': '按实际余力核对起始负重', 'training_method': 'straight_sets', 'primary_exercise_id': 'bench',
        'exercises': [{**PLAN['days'][0]['exercises'][0], 'weight_kg': 50}]} for i in range(3)],
        'rationale': '根据增肌目标安排', 'warmup': '逐步热身',
        'recovery': '训练日之间恢复', 'progression': '根据完成情况复核'}


def _progress_plan():
    client.put('/api/profile', json=PROFILE)
    client.post('/api/rm', json={'exercise_id': 'bench', 'weight_kg': 100, 'reps': 1,
        'measured_on': module.nutrition_today().isoformat(), 'confirmed_maximum': True})
    return client.post('/api/plans', json=PLAN).json()


def _plan_workout(plan, key, *, pain=False, rpe=7, complete=True, readiness='normal', day=None):
    return client.post('/api/workouts', json={'request_id': key, 'day': (day or module.nutrition_today()).isoformat(),
        'plan_id': plan['id'], 'plan_day': plan['days'][0]['name'], 'completed_plan_day': complete,
        'readiness': readiness, 'exercises': [{'exercise_id': 'bench',
        'sets': [{'weight_kg': 75, 'reps': 5, 'rpe': rpe, 'pain': pain} for _ in range(4)]}]}).json()
