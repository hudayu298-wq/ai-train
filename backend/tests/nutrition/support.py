"""Shared synthetic nutrition windows and authorized API fixture."""
from datetime import datetime, timedelta, timezone
import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient
from backend.tests.support import module, client, PROFILE, isolate_records
from modules.nutrition import guidance
from modules.nutrition import rules as nutrition

@pytest.fixture
def api(monkeypatch, isolate_records):
    stamp = datetime.now(timezone.utc).replace(microsecond=0)
    monkeypatch.setattr(guidance, 'now', lambda: stamp)
    monkeypatch.setattr(module.health_data, 'today', lambda: stamp.astimezone(guidance.TZ).date())
    app = FastAPI()
    module.auth.install_middleware(app, module.DB)
    app.include_router(guidance.router(module.connection))
    result = TestClient(app)
    result.headers['Authorization'] = client.headers['Authorization']
    assert client.put('/api/profile', json=PROFILE).status_code == 200
    return result


def authorize(api):
    assert client.put('/api/health-data/settings', json={'storage_enabled': True, 'ai_context_enabled': False}).status_code == 200
    config = {**nutrition.default_settings(), 'eligibility': 'eligible', 'calibration_enabled': True}
    assert api.put('/api/nutrition-guidance/settings', json=config).status_code == 200
    return config


def seed_window(api, *, rate=0.0, calorie_offset=0, weight_days=14, portion='weighed', goal='muscle_gain'):
    user = {**PROFILE, 'goal': goal}
    assert client.put('/api/profile', json=user).status_code == 200
    config = authorize(api)
    baseline = nutrition.target(user, config)['kcal']
    with module.connection() as db:
        for index in range(14):
            day = guidance.today() - timedelta(days=14 - index)
            stamp = datetime.combine(day, datetime.min.time(), guidance.TZ) + timedelta(hours=7)
            day = day.isoformat()
            db.write('nutrition_diary', day, {'status': 'complete'})
            db.write('meal', 'window-' + day, {'day': day, 'name': '全天食物（测试夹具）', 'portion_confirmed': True,
                'portion_source': portion, 'nutrients': {'kcal': baseline + calorie_offset, 'protein': 112, 'fat': 56, 'carbs': 300}})
            if index < weight_days:
                module.health_data.store(db, module.health_data.Observation(metric='weight_kg',
                    value=70 * (1 + (rate / 100 if index >= 7 else 0)), unit='kg',
                    observed_at=stamp, external_id='weight-window-' + day, device='同一体重秤',
                    method='scale', conditions='晨起如厕后'))
    return baseline


def make(api, key='calibration-request-1'):
    return api.post('/api/nutrition-guidance/suggestions', json={'request_id': key})
