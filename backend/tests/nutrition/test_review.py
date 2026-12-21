from datetime import datetime, timedelta

from backend.tests.nutrition.support import api, seed_window, make
from backend.tests.support import client, module, isolate_records
from modules.nutrition import guidance


def test_meal_preview_matches_saved_batch_without_writing():
    path = '/api/nutrition/preview'
    payload = {'day': guidance.today().isoformat(), 'items': [
        {'food_id':'usda_168878', 'grams':103.5, 'portion_source':'estimated'},
        {'food_id':'usda_168877', 'grams':15, 'portion_source':'weighed'}]}
    response = client.post(path, json=payload)
    assert response.status_code == 200, response.text
    view = response.json()
    assert response.headers['cache-control'] == 'no-store'
    assert view['uncertain'] == 1 and view['items'][0]['state'] == 'cooked'
    assert view['totals'] == view['projected']
    assert client.get('/api/meals').json() == []
    assert client.post(path, json={**payload, 'day':'2000-01-01'}).status_code == 422
    assert client.post(path, json={**payload, 'kcal':10}).status_code == 422
    bad = {**payload['items'][0], 'food_id':'not-a-real-food'}
    assert client.post(path, json={**payload,'items':[bad]}).status_code == 422
    saved = client.post('/api/meals/batch', json={**payload, 'meal_type':'lunch', 'confirmed':True,
                                                 'request_id':'meal-review-batch'})
    assert saved.status_code == 200, saved.text
    assert client.get('/api/nutrition/today').json()['totals'] == view['totals']
    assert client.post(path, json=payload).json()['projected']['kcal'] == round(view['totals']['kcal']*2, 1)


def test_coverage_only_in_authorized_view_not_stored(api):
    path = '/api/nutrition-guidance/calibration'
    assert 'coverage' not in api.get(path).json()
    seed_window(api)
    view = api.get(path)
    assert view.headers['cache-control'] == 'no-store'
    days = view.json()['coverage']['days']
    assert len(days) == 14 and days[-1]['day'] == (guidance.today()-timedelta(days=1)).isoformat()
    assert all(d['weight_kg'] == 70 and d['complete'] and not d['uncertain'] for d in days)
    assert 'coverage' not in make(api).json()['assessment']
    assert client.put('/api/health-data/settings',json={'storage_enabled':False,'ai_context_enabled':False}).status_code == 200
    assert 'coverage' not in api.get(path).json()


def test_coverage_does_not_fill_gaps_from_other_scales(api):
    seed_window(api, weight_days=12, portion='estimated')
    with module.connection() as db:
        for i, kg in [(14,72),(1,68)]:
            stamp = datetime.combine(guidance.today()-timedelta(days=i), datetime.min.time(),guidance.TZ)
            module.health_data.store(db, module.health_data.Observation(metric='weight_kg',value=kg,
                unit='kg',observed_at=stamp,external_id='second-reading-'+str(i),
                device='同一体重秤' if i==14 else '其他设备', method='scale',conditions='晨起如厕后'))
    data = api.get('/api/nutrition-guidance/calibration').json()
    assert not data['eligible']
    coverage = data['coverage']
    assert coverage['other_source_days'] == 1
    assert coverage['days'][0]['weight_kg'] == 71 and coverage['days'][0]['samples'] == 2
    assert coverage['days'][-1]['weight_kg'] is None
    assert all(d['uncertain'] for d in coverage['days'])
