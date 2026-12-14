from datetime import datetime, timezone

from backend.tests.support import client


def test_device_reconcile_is_explicit_atomic_and_revision_bound():
    root = '/api/health-data'
    assert client.put(root + '/settings', json={'storage_enabled': True}).status_code == 200
    stamp = datetime.now(timezone.utc).isoformat()
    item = {'metric': 'weight_kg', 'unit': 'kg', 'value': 70, 'observed_at': stamp,
            'provider': 'health_connect', 'external_id': 'device-weight-001',
            'source_updated_at': stamp}
    key = client.post(root + '/measurements', json=item).json()['id']
    state = client.get(root + '/import-state').json()
    records = {key: state['known'][item['external_id']]}
    body = {'expected_revision': state['revision'], 'records': records, 'confirmed': True}
    path = root + '/reconcile'
    assert client.post(path, json={**body, 'confirmed': False}).status_code == 422
    assert client.post(path, json={**body, 'expected_revision': '0' * 64}).status_code == 409
    assert client.post(path, json={**body, 'records': {**records, 'missing': stamp}}).status_code == 409
    assert client.post(path, json=body).json() == {'deleted': 1}
    assert not client.get(root + '/measurements').json()['items']
