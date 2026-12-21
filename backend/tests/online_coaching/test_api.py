from backend.tests.support import client, module
from fastapi.testclient import TestClient

ROOT = '/api/online-coaching'


def other():
    with module.database.get_engine(module.DB).begin() as db:
        u = module.auth.new_user(db)
        token = module.auth.create_session(db, u, 'coaching-test')['access_token']
    c = TestClient(client.app)
    c.headers['Authorization'] = 'Bearer ' + token
    return u['id'], c


def setup_order(scopes=None):
    uid, coach = other()
    assert coach.put(ROOT + '/application', json={'name': '真人教练', 'bio': '力量训练', 'qualifications': '待人工核实证书'}).status_code == 200
    assert client.post(f'{ROOT}/applications/{uid}/approve').status_code == 200
    student, learner = other()
    response = learner.post(ROOT + '/orders', json={'coach_id': uid, 'scopes': scopes or ['plans', 'videos', 'analysis']})
    assert response.status_code == 200, response.text
    return student, learner, coach, response.json()['id']


def test_application_requires_admin_and_approval():
    uid, coach = other()
    coach.put(ROOT + '/application', json={'name': '教练', 'bio': '训练', 'qualifications': '自述'})
    assert client.get(ROOT + '/coaches').json() == []
    assert coach.post(f'{ROOT}/applications/{uid}/approve').status_code == 403
    assert coach.get(ROOT + '/applications').status_code == 403
    assert client.post(f'{ROOT}/applications/{uid}/approve').status_code == 200
    assert client.get(ROOT + '/coaches').json()[0]['id'] == uid


def test_invite_accept_sources_review_revoke(tmp_path):
    student, learner, coach, key = setup_order()
    assert coach.get(f'{ROOT}/orders/{key}/sources').status_code == 403
    outsider_id, outsider = other()
    assert outsider.get(f'{ROOT}/orders/{key}/sources').status_code == 404
    assert outsider.post(f'{ROOT}/orders/{key}/decision', json={'action': 'end'}).status_code == 404
    assert learner.post(f'{ROOT}/orders/{key}/decision', json={'action': 'accept'}).status_code == 409
    assert coach.post(f'{ROOT}/orders/{key}/decision', json={'action': 'accept'}).status_code == 200
    d = module.database
    context = d.owner_context.set(student)
    try:
        with module.connection() as db:
            db.write('plan', 'p1', {'name': '学员计划', 'days': [], 'profile_snapshot': {'secret_health': 1}})
            db.write('media', 'v1', {'kind': 'video', 'stored_name': 'coaching-test.mp4',
                                     'bytes': len(b'synthetic-video')})
            db.write('media', 'm1', {'kind': 'meal', 'stored_name': 'secret.jpg'})
        root = module.DATA / 'uploads'
        root.mkdir(exist_ok=True)
        (root / 'coaching-test.mp4').write_bytes(b'synthetic-video')
        data = coach.get(f'{ROOT}/orders/{key}/sources').json()
        assert data['plans'][0]['name'] == '学员计划'
        assert 'profile_snapshot' not in data['plans'][0]
        assert len(data['videos']) == 1
        assert 'stored_name' not in data['videos'][0]
        assert coach.get(f'{ROOT}/orders/{key}/videos/v1').content == b'synthetic-video'
        video = f'{ROOT}/orders/{key}/videos/v1'
        params = {'revision': data['revision'], 'preview': True, 'offset': 10}
        chunk = coach.get(video, params=params)
        assert chunk.status_code == 206 and chunk.content == b'video'
        assert chunk.headers['content-range'] == 'bytes 10-14/15'
        assert coach.get(video, params={**params, 'offset': 15}).status_code == 416
        assert coach.get(video, params={**params, 'revision': 'stale'}).status_code == 409
        assert coach.get(f'{ROOT}/orders/{key}/videos/m1').status_code == 404
        review = {'text': '建议先降低重量，待你确认', 'revision': data['revision']}
        assert learner.post(f'{ROOT}/orders/{key}/reviews', json=review).status_code == 403
        assert coach.post(f'{ROOT}/orders/{key}/reviews', json=review).status_code == 200
        assert learner.get(ROOT + '/orders').json()[0]['reviews'][0]['valid']
        with module.connection() as db:
            db.write('plan', 'p1', {'name': '修改后的计划', 'days': []})
        assert coach.post(f'{ROOT}/orders/{key}/reviews', json=review).status_code == 409
        assert not learner.get(ROOT + '/orders').json()[0]['reviews'][0]['valid']
        assert learner.post(f'{ROOT}/orders/{key}/decision', json={'action': 'end'}).status_code == 200
        assert coach.get(f'{ROOT}/orders/{key}/sources').status_code == 403
        assert coach.get(f'{ROOT}/orders/{key}/videos/v1').status_code == 403
        assert coach.post(f'{ROOT}/orders/{key}/reviews', json=review).status_code == 403
    finally:
        d.owner_context.reset(context)


def test_scope_duplicate_and_suspended_coach():
    student, learner, coach, key = setup_order(['plans'])
    coach_id = learner.get(ROOT + '/orders').json()[0]['coach_id']
    assert learner.post(ROOT + '/orders', json={'coach_id': coach_id, 'scopes': ['plans']}).status_code == 409
    coach.post(f'{ROOT}/orders/{key}/decision', json={'action': 'accept'})
    data = coach.get(f'{ROOT}/orders/{key}/sources').json()
    assert 'videos' not in data and 'analysis' not in data
    assert coach.get(f'{ROOT}/orders/{key}/videos/anything').status_code == 403
    assert coach.post(f'{ROOT}/orders/{key}/reviews', json={'text': '暂停审核前的建议', 'revision': data['revision']}).status_code == 200
    client.post(f'{ROOT}/applications/{coach_id}/reject')
    assert '暂停审核前的建议' not in str(coach.get(ROOT + '/orders').json())
    assert coach.get(f'{ROOT}/orders/{key}/sources').status_code == 403


def test_privacy_revision_invalidates_review():
    student, learner, coach, key = setup_order()
    coach.post(f'{ROOT}/orders/{key}/decision', json={'action': 'accept'})
    data = coach.get(f'{ROOT}/orders/{key}/sources').json()
    review = {'text': '根据资料提出建议', 'revision': data['revision']}
    assert coach.post(f'{ROOT}/orders/{key}/reviews', json=review).status_code == 200
    context = module.database.owner_context.set(student)
    try:
        with module.connection() as db:
            from importlib import import_module
            import_module('services.privacy').invalidate(db, reason='test', domains=['health'])
            assert db.records('coaching_review')[0]['text'] == ''
    finally:
        module.database.owner_context.reset(context)
    assert coach.post(f'{ROOT}/orders/{key}/reviews', json=review).status_code == 409
    assert '根据资料' not in str(learner.get(ROOT + '/orders').json())


def test_text_attachment_bound_to_message_and_service():
    _, learner, coach, key = setup_order(['plans'])
    path = f'{ROOT}/orders/{key}/messages'
    assert coach.post(f'{ROOT}/orders/{key}/decision', json={'action': 'accept'}).status_code == 200
    note = {'name': '训练.txt', 'content': '训练反馈'}
    body = {'text': '见附件', 'request_id': '2' * 32, 'attachment': note,
            'revision': learner.get(path).json()['revision']}
    assert learner.post(path, json=body).status_code == 200
    assert coach.get(path).json()['messages'][0]['attachment'] == note
    for name in ('../a.txt', 'file.exe'):
        assert learner.post(path, json={**body, 'attachment': {**note, 'name': name}}).status_code == 422
    assert learner.post(path, json={**body, 'attachment': None}).status_code == 409
    learner.post(f'{ROOT}/orders/{key}/decision', json={'action': 'end'})
    assert coach.get(path).status_code == 403


def test_chat_between_parties_and_revoke():
    student, learner, coach, key = setup_order(['plans'])
    path = f'{ROOT}/orders/{key}/messages'
    assert learner.get(path).status_code == 403
    assert coach.post(f'{ROOT}/orders/{key}/decision', json={'action': 'accept'}).status_code == 200
    _, outsider = other()
    assert outsider.get(path).status_code == 404
    empty = learner.get(path)
    assert empty.headers['cache-control'] == 'no-store'
    body = {'text': '下次训练需要减重吗？', 'request_id': '1' * 32,
            'revision': empty.json()['revision']}
    assert outsider.post(path, json=body).status_code == 404
    sent = learner.post(path, json=body).json()
    assert sent['mine'] and sent['sender'] == 'student'
    assert learner.get(path).json()['messages'][0]['request_id'] == body['request_id']
    assert learner.post(path, json=body).json()['id'] == sent['id']
    assert learner.post(path, json={**body, 'text': '另一句话'}).status_code == 409
    incoming = coach.get(path).json()['messages']
    assert 'request_id' not in incoming[0]
    assert coach.get(ROOT + '/orders').json()[0]['unread'] == 1
    assert learner.get(ROOT + '/orders').json()[0]['unread'] == 0
    seen = {'message_id': sent['id'], 'revision': body['revision']}
    assert coach.post(path + '/seen', json=seen).status_code == 200
    assert coach.get(ROOT + '/orders').json()[0]['unread'] == 0
    assert len(incoming) == 1 and incoming[0]['text'] == body['text'] and not incoming[0]['mine']
    reply = {**body, 'text': '先告诉我最后一组还剩几次余力。'}
    assert coach.post(path, json=reply).json()['sender'] == 'coach'
    result = learner.get(path, params={'after': sent['id']}).json()
    assert len(result['messages']) == 1 and result['messages'][0]['text'] == reply['text']
    assert learner.post(f'{ROOT}/orders/{key}/decision', json={'action': 'end'}).status_code == 200
    assert coach.get(path).status_code == 403
    assert coach.post(path, json=reply).status_code == 403
    with module.connection() as db:
        records = db.conn.execute(module.database.records_table.select().where(
            module.database.records_table.c.user_id == student,
            module.database.records_table.c.kind == 'coaching_message',
        )).all()
        assert records == []


def test_chat_cursor_and_privacy_reset():
    student, learner, coach, key = setup_order()
    assert coach.post(f'{ROOT}/orders/{key}/decision', json={'action': 'accept'}).status_code == 200
    path = f'{ROOT}/orders/{key}/messages'
    revision = coach.get(path).json()['revision']
    sent = []
    for index in range(42):
        response = coach.post(path, json={
            'text': f'观察 {index}', 'request_id': f'{index:032x}', 'revision': revision,
        })
        assert response.status_code == 200
        sent.append(response.json()['id'])
    latest = learner.get(path).json()
    assert latest['more']
    assert [message['id'] for message in latest['messages']] == sent[2:]
    older = learner.get(path, params={'before': sent[2]}).json()
    assert [message['id'] for message in older['messages']] == sent[:2]
    result = learner.get(path, params={'after': sent[0]}).json()
    assert result['more']
    assert [message['id'] for message in result['messages']] == sent[1:41]

    from importlib import import_module
    context = module.database.owner_context.set(student)
    try:
        with module.connection() as db:
            import_module('services.privacy').invalidate(db, reason='test', domains=['health'])
            assert db.records('coaching_message') == []
    finally:
        module.database.owner_context.reset(context)
    reset = coach.get(path, params={'after': sent[-1]}).json()
    assert reset['reset'] and reset['messages'] == [] and reset['revision'] != revision
    assert coach.post(path, json={
        'text': '旧请求', 'request_id': '0' * 32, 'revision': revision,
    }).status_code == 409


def test_review_feedback_owner_version_and_revocation():
    student, learner, coach, key = setup_order(['plans'])
    path = f'{ROOT}/orders/{key}'
    assert coach.post(path + '/decision', json={'action': 'accept'}).status_code == 200
    revision = coach.get(path + '/sources').json()['revision']
    review = coach.post(path + '/reviews', json={'text': '请核对节奏', 'revision': revision}).json()
    url = path + '/reviews/' + review['id'] + '/feedback'
    first = {'version': 0, 'choice': 'question'}
    assert coach.put(url, json=first).status_code == 403
    assert other()[1].put(url, json=first).status_code == 404
    assert learner.put(url, json={**first, 'choice': 'activate'}).status_code == 422
    reply = learner.put(url, json=first)
    assert reply.status_code == 200 and reply.headers['cache-control'] == 'no-store'
    assert learner.put(url, json=first).json() == reply.json()
    assert coach.get(ROOT + '/orders').json()[0]['reviews'][0]['feedback'] == reply.json()
    assert learner.put(url, json={'choice': 'decline', 'version': 0}).status_code == 409
    assert learner.put(url, json={'choice': 'consider', 'version': 1}).json()['version'] == 2
    assert coach.get(path + '/sources').json()['revision'] == revision
    assert learner.put(url, json=first).status_code == 409
    assert learner.post(path + '/decision', json={'action': 'end'}).status_code == 200
    assert learner.put(url, json=first).status_code == 403
    assert coach.get(ROOT + '/orders').json()[0]['reviews'][0]['feedback'] is None


def test_changed_source_masks_feedback_and_blocks_retry():
    student, learner, coach, key = setup_order(['plans'])
    path = f'{ROOT}/orders/{key}'
    coach.post(path + '/decision', json={'action': 'accept'})
    revision = coach.get(path + '/sources').json()['revision']
    review = coach.post(path + '/reviews', json={'text': '核对次数', 'revision': revision}).json()
    url = path + '/reviews/' + review['id'] + '/feedback'
    body = {'choice': 'question', 'version': 0}
    assert learner.put(url, json=body).status_code == 200
    token = module.database.owner_context.set(student)
    try:
        with module.connection() as db:
            db.write('plan', 'changed', {'name': '新计划', 'days': []})
    finally:
        module.database.owner_context.reset(token)
    assert learner.put(url, json=body).status_code == 409
    item = coach.get(ROOT + '/orders').json()[0]['reviews'][0]
    assert not item['valid'] and item['feedback'] is None


def test_health_revocation_invalidates_feedback_via_public_routes():
    student, learner, coach, key = setup_order(['analysis'])
    path = f'{ROOT}/orders/{key}'
    consent = '/api/health-data/settings'
    assert learner.put(consent, json={'storage_enabled': True}).status_code == 200
    assert coach.post(path + '/decision', json={'action': 'accept'}).status_code == 200
    source = coach.get(path + '/sources').json()
    assert 'plans' not in source and 'videos' not in source
    review = coach.post(path + '/reviews', json={'text': '核对训练记录', 'revision': source['revision']}).json()
    url = path + '/reviews/' + review['id'] + '/feedback'
    body = {'choice': 'question', 'version': 0}
    assert learner.put(url, json=body).status_code == 200
    assert learner.put(consent, json={'storage_enabled': False}).status_code == 200
    assert learner.put(url, json=body).status_code == 409
    for viewer in (learner, coach):
        item = viewer.get(ROOT + '/orders').json()[0]['reviews'][0]
        assert not item['valid'] and item['feedback'] is None and '核对训练记录' not in item['text']
    token = module.database.owner_context.set(student)
    try:
        with module.connection() as db:
            stored = db.read('coaching_review', review['id'])
            assert stored['privacy_invalidated'] and not stored['text'] and not stored.get('feedback')
    finally:
        module.database.owner_context.reset(token)
