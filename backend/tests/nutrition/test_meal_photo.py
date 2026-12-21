import base64
import io
import json

import httpx
from PIL import Image

from backend.tests.support import client
from modules.nutrition import meal_photo


def test_photo_returns_only_confirmable_catalog_candidates(monkeypatch):
    monkeypatch.setattr(meal_photo.movement_analysis, 'settings',
                        lambda: {'VISION_MODEL': 'synthetic', 'VISION_BASE_URL': 'https://test.invalid', 'VISION_API_KEY': 'test'})
    output = io.BytesIO()
    metadata = Image.Exif()
    metadata[305] = 'private-camera-text'
    Image.new('RGB', (8, 8)).save(output, format='JPEG', exif=metadata)
    payload = {'image_base64': base64.b64encode(output.getvalue()).decode(), 'consent_to_send': True}
    candidate = {'label': '米粉', 'food_id': 'usda_168914', 'estimated_grams': 150,
                 'confidence': 'low', 'uncertainty': '无法核对烹调方式'}

    def respond(request):
        packet = json.loads(request.content)
        contents = packet['messages'][1]['content']
        photo = base64.b64decode(contents[1]['image_url']['url'].split(',')[1])
        with Image.open(io.BytesIO(photo)) as image:
            assert not image.getexif()
        suggestions = {'items': [candidate, {**candidate, 'food_id': 'invented', 'estimated_grams': None},
            {**candidate, 'food_id': 'usda_168877', 'label':'煮熟米饭'}, candidate]}
        return httpx.Response(200, json={'choices': [{
            'finish_reason': 'stop', 'message': {'content': json.dumps(suggestions)},
        }]})

    async_client = httpx.AsyncClient
    monkeypatch.setattr(meal_photo.httpx, 'AsyncClient',
                        lambda **kw: async_client(transport=httpx.MockTransport(respond), **kw))
    path = '/api/nutrition/meal-photo/analyze'
    assert client.post(path, json={**payload, 'consent_to_send': False}).status_code == 422
    response = client.post(path, json=payload)
    assert response.status_code == 200, response.text
    body = response.json()
    assert body['status'] == 'needs_review'
    assert body['items'][0]['food_id'] == 'usda_168914'
    assert body['items'][1]['food_id'] is None
    assert body['items'][2]['food_id'] is None and '生熟' in body['items'][2]['warnings'][0]
    assert '重复' in body['items'][3]['warnings'][0]
    assert not client.get('/api/meals').json()
    food = client.get('/api/library/foods/usda_168914').json()
    assert any(p['grams'] == 176 for p in food['portion_options'])


def test_no_vision_configuration_allows_manual_fallback(monkeypatch):
    monkeypatch.setattr(meal_photo.movement_analysis, 'settings', lambda: {'VISION_MODEL': ''})
    response = client.post('/api/nutrition/meal-photo/analyze',
                           json={'image_base64': 'AA==', 'consent_to_send': True})
    assert response.status_code == 200 and response.json()['status'] == 'unavailable'
