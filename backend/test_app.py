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

temp = tempfile.TemporaryDirectory()
os.environ['FIT_DATA_DIR'] = temp.name
sys.path.insert(0, str(Path(__file__).parent))
module = importlib.import_module('app')
client = TestClient(module.app)
PROFILE = {'age': 28, 'height_cm': 175, 'weight_kg': 70, 'sex': 'male',
           'goal': 'muscle_gain', 'experience': 'beginner', 'days': 3}
PLAN = {'name': '我的周计划', 'days': [{'name': '周一', 'exercises': [
    {'exercise_id': 'bench', 'weight_kg': 75, 'sets': 4, 'reps': 5, 'rest_seconds': 150}]}]}

@pytest.fixture(autouse=True)
def isolate_records(monkeypatch):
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

def test_coach_partial_profile_complete_sync_and_retry(monkeypatch):
    replies = []
    async def fake(message, history, profile, context):
        replies.append((message, history, profile, context))
        if not history:
            return {'reply': '了解，你希望优先增肌。每周可以训练几天？', 'profile_updates': [
                {'field': 'age', 'value': 28, 'evidence': '28岁'},
                {'field': 'goal', 'value': 'muscle_gain', 'evidence': '想增肌'}]}, 'test-model'
        return {'reply': '资料已足够制定草稿，可以到训练计划页生成。', 'profile_updates': [
            {'field': 'height_cm', 'value': 175, 'evidence': '175cm'},
            {'field': 'weight_kg', 'value': 70, 'evidence': '70kg'},
            {'field': 'sex', 'value': 'male', 'evidence': '男性'},
            {'field': 'experience', 'value': 'beginner', 'evidence': '刚开始训练'},
            {'field': 'days', 'value': 3, 'evidence': '每周3天'},
            {'field': 'dietary_preferences', 'value': '不喝牛奶', 'evidence': '不喝牛奶'}]}, 'test-model'
    monkeypatch.setattr(module.coach, 'respond', fake)
    first = {'request_id': 'request-0001', 'message': '我28岁，想增肌'}
    result = client.post('/api/coach/messages', json=first)
    assert result.status_code == 200
    assert result.json()['profile']['facts'] == {'age': 28, 'goal': 'muscle_gain'}
    assert not result.json()['profile']['complete']
    assert client.get('/api/profile').json() is None
    assert client.get('/api/nutrition/today').json()['target_status'] == 'missing'
    assert client.post('/api/coach/messages', json=first).status_code == 200
    assert len(replies) == 1  # Retry does not bill another request or duplicate the turn.
    assert client.post('/api/coach/messages', json={**first, 'message': '其他消息'}).status_code == 409
    second = {'request_id': 'request-0002',
              'message': '我175cm、70kg，男性，刚开始训练，每周3天，不喝牛奶'}
    assert client.post('/api/coach/messages', json=second).json()['profile']['complete']
    profile = client.get('/api/profile').json()
    assert profile['age'] == 28 and profile['weight_kg'] == 70 and profile['days'] == 3
    assert client.get('/api/nutrition/today').json()['target_status'] == 'ready'
    assert len(client.get('/api/coach/messages').json()['turns']) == 2
    assert replies[1][2]['age'] == 28 and len(replies[1][1]) == 1
    assert replies[0][3]['video_evidence_available'] is False
    assert client.patch('/api/coach/profile', json={'weight_kg': 72}).status_code == 200
    assert client.get('/api/profile').json()['weight_kg'] == 72
    assert client.get('/api/coach/profile').json()['facts']['dietary_preferences'] == '不喝牛奶'
    client.put('/api/profile', json={**PROFILE, 'weight_kg': 74})
    assert client.get('/api/coach/profile').json()['facts']['weight_kg'] == 74

@pytest.mark.parametrize('update', [
    {'field': 'age', 'value': 28, 'evidence': '历史消息28岁'},
    {'field': 'age', 'value': 12, 'evidence': '28岁'},
    {'field': 'age', 'value': 50, 'evidence': '28岁'},
    {'field': 'unknown', 'value': 'test', 'evidence': '28岁'},
    {'field': 'days', 'value': True, 'evidence': '28岁'},
])
def test_coach_invalid_extraction_does_not_save_anything(monkeypatch, update):
    async def fake(*args):
        return {'reply': '回复', 'profile_updates': [update]}, 'test-model'
    monkeypatch.setattr(module.coach, 'respond', fake)
    result = client.post('/api/coach/messages', json={'request_id': 'invalid-0001', 'message': '我28岁'})
    assert result.status_code == 502
    assert client.get('/api/coach/profile').json()['facts'] == {}
    assert client.get('/api/coach/messages').json()['turns'] == []

def test_coach_does_not_overwrite_profile_changed_while_waiting(monkeypatch):
    client.put('/api/profile', json=PROFILE)
    async def fake(*args):
        module.put_profile(module.Profile(**{**PROFILE, 'weight_kg': 73}))
        return {'reply': '回复', 'profile_updates': [
            {'field': 'weight_kg', 'value': 72, 'evidence': '72kg'}]}, 'test-model'
    monkeypatch.setattr(module.coach, 'respond', fake)
    assert client.post('/api/coach/messages', json={
        'request_id': 'conflict-0001', 'message': '我72kg'}).status_code == 409
    assert client.get('/api/profile').json()['weight_kg'] == 73
    assert client.get('/api/coach/messages').json()['turns'] == []

def test_plan_uses_coach_preferences_and_rejects_changed_preferences(monkeypatch):
    client.put('/api/profile', json=PROFILE)
    client.patch('/api/coach/profile', json={'equipment': '健身房器械', 'schedule': '晚上训练'})
    async def fake(profile, *args):
        assert profile['equipment'] == '健身房器械' and profile['schedule'] == '晚上训练'
        return ai_result(), 'test-model'
    monkeypatch.setattr(module.ai_planner, 'generate', fake)
    response = client.post('/api/plans/generate')
    assert response.status_code == 200
    draft = response.json()
    client.patch('/api/coach/profile', json={'equipment': '只有哑铃'})
    assert client.post('/api/plans', json={
        k: draft[k] for k in ('name', 'days', 'generation_id')}).status_code == 409

def test_reminder_preferences_update_schedule_and_keep_other_facts():
    client.put('/api/profile', json=PROFILE)
    defaults = client.get('/api/coach/reminders').json()
    assert not defaults['training_enabled'] and not defaults['meals_enabled']
    settings = {**defaults, 'coach_name': '小林', 'training_enabled': True,
                'training_days': [2, 4], 'training_time': '20:10', 'meals_enabled': True}
    result = client.put('/api/coach/reminders', json=settings)
    assert result.status_code == 200
    facts = result.json()['profile']['facts']
    assert facts['age'] == PROFILE['age'] and facts['days'] == 2
    assert facts['schedule'] == '周二、周四 20:10训练（北京时间）'
    assert client.get('/api/profile').json()['days'] == 2
    assert client.get('/api/coach/reminders').json()['coach_name'] == '小林'
    context = module.coach_context('提醒我训练')
    assert context['coach_persona']['coach_name'] == '小林'
    assert context['reminder_settings']['training_time'] == '20:10'
    client.put('/api/coach/reminders', json={**settings, 'training_enabled': False})
    assert client.get('/api/profile').json()['days'] == 2

def test_four_coaches_have_independent_prompts_and_persisted_identity(monkeypatch):
    items = client.get('/api/coach/personas').json()['items']
    assert {p['id'] for p in items} == {'steady', 'energetic', 'analytical', 'gentle'}
    prompts = [client.get('/api/coach/prompt', params={'coach_id': p['id']}).json() for p in items]
    assert len({p['personality_prompt'] for p in prompts}) == 4
    assert all('用户画像记录规则' in p['prompt'] for p in prompts)
    for persona, prompt in zip(items, prompts):
        assert persona['name'] in prompt['personality_prompt']
        assert prompt['coach']['id'] == persona['id']
    assert client.get('/api/coach/prompt?coach_id=unknown').status_code == 422
    captured = []
    async def fake(message, history, profile, context):
        captured.append(context['coach_persona'])
        return {'reply': '具体建议', 'profile_updates': []}, 'test-model'
    monkeypatch.setattr(module.coach, 'respond', fake)
    first = client.post('/api/coach/messages', json={'request_id': 'persona-0001', 'message': '聊聊训练',
                        'coach_id': 'energetic'})
    assert first.status_code == 200
    assert first.json()['coach_name'] == '小燃'
    assert first.json()['coach_id'] == 'energetic'
    assert captured[0]['id'] == 'energetic'
    settings = client.get('/api/coach/reminders').json()
    settings.pop('updated_at', None)
    settings.update(coach_id='gentle', coach_name='棉棉')
    assert client.put('/api/coach/reminders', json=settings).status_code == 200
    second = client.post('/api/coach/messages', json={'request_id': 'persona-0002', 'message': '聊聊饮食'})
    assert second.json()['coach_id'] == 'gentle'
    history = client.get('/api/coach/messages').json()['turns']
    assert [t['coach_name'] for t in history] == ['小燃', '棉棉']
    assert client.post('/api/coach/messages', json={'request_id': 'persona-0001', 'message': '聊聊训练',
                        'coach_id': 'gentle'}).status_code == 409
    assert client.put('/api/coach/reminders', json={**settings, 'coach_id': 'fake'}).status_code == 422

@pytest.mark.parametrize('coach_id', ['steady', 'energetic', 'analytical', 'gentle'])
def test_model_request_contains_selected_coach_prompt(monkeypatch, coach_id):
    import json
    import httpx
    monkeypatch.setattr(module.ai_planner, 'settings', lambda: {
        'AI_API_KEY': 'secret', 'AI_BASE_URL': 'https://model.example/v1', 'AI_MODEL': 'test-model'})
    def handler(request):
        body = json.loads(request.content)
        prompt = body['messages'][0]['content']
        assert module.coach.coaches.PERSONALITY_PROMPTS[coach_id] in prompt
        assert '用户画像记录规则' in prompt
        return httpx.Response(200, json={'choices': [{'finish_reason': 'stop', 'message': {
            'content': json.dumps({'reply': '建议', 'profile_updates': []})}}]})
    original = httpx.AsyncClient
    monkeypatch.setattr(module.ai_planner.httpx, 'AsyncClient',
        lambda **kwargs: original(transport=httpx.MockTransport(handler), **kwargs))
    result = client.post('/api/coach/messages', json={'request_id': f'prompt-{coach_id}',
        'message': '我想聊训练', 'coach_id': coach_id})
    assert result.status_code == 200
    assert result.json()['coach_id'] == coach_id

@pytest.mark.parametrize('invalid', [
    {'training_enabled': True, 'training_days': []},
    {'training_days': [1, 1]}, {'training_days': [8]},
    {'training_time': '24:00'}, {'lead_minutes': -1},
    {'meals_enabled': True, 'meal_times': {}}, {'meal_times': {'lunch': '12:70'}},
    {'timezone': 'unsupported'},
])
def test_invalid_reminder_settings_do_not_change_profile(invalid):
    client.put('/api/profile', json=PROFILE)
    initial = client.get('/api/profile').json()
    assert client.put('/api/coach/reminders', json=invalid).status_code == 422
    assert client.get('/api/profile').json() == initial
    assert not client.get('/api/coach/reminders').json()['training_enabled']

def test_coach_provider_sends_prompt_context_and_explicit_errors(monkeypatch):
    import httpx
    config = {'AI_API_KEY': 'test-secret', 'AI_BASE_URL': 'https://model.example/v1', 'AI_MODEL': 'test-model'}
    monkeypatch.setattr(module.ai_planner, 'settings', lambda: config)
    def handler(request):
        body = __import__('json').loads(request.content)
        assert request.headers['Authorization'] == 'Bearer test-secret'
        assert 'AI 健身教练' in body['messages'][0]['content']
        assert body['messages'][-1] == {'role': 'user', 'content': '如何找到深蹲动作库？'}
        assert '蹲：髋膝屈伸' in body['messages'][1]['content']
        return httpx.Response(200, json={'choices': [{'finish_reason': 'stop', 'message': {'content':
            __import__('json').dumps({'reply': '打开侧边栏 AI 陪训中的动作库。', 'profile_updates': []})}}]})
    original_client = httpx.AsyncClient
    monkeypatch.setattr(module.ai_planner.httpx, 'AsyncClient',
                        lambda **kwargs: original_client(transport=httpx.MockTransport(handler), **kwargs))
    result = client.post('/api/coach/messages', json={
        'request_id': 'provider-0001', 'message': '如何找到深蹲动作库？'})
    assert result.status_code == 200 and result.json()['profile_changes'] == []
    assert 'test-secret' not in result.text
    assert client.get('/api/coach/profile').json()['facts'] == {}
    assert 'AI 健身教练' in client.get('/api/coach/prompt').json()['prompt']
    monkeypatch.setattr(module.ai_planner, 'settings', lambda: {k: '' for k in config})
    assert not client.get('/api/coach/status').json()['configured']
    assert client.post('/api/coach/messages', json={
        'request_id': 'provider-0002', 'message': '你好'}).status_code == 503
    assert len(client.get('/api/coach/messages').json()['turns']) == 1

def test_library_search_categories_and_sources():
    assert len(client.get('/api/catalog').json()['exercises']) == 3
    assert len(client.get('/api/catalog?extended=true').json()['exercises']) == 38
    result = client.get('/api/library/foods?q=香蕉').json()
    assert result['total'] == 1
    assert result['items'][0]['source_id'] == '173944'
    assert result['items'][0]['basis_g'] == 100
    assert result['items'][0]['kcal'] == 89
    assert client.get('/api/library/foods?limit=1').json()['total'] == 44
    assert len(client.get('/api/library/foods?limit=1').json()['items']) == 1
    assert client.get('/api/library/exercises?type=weighted').json()['total'] == 31
    assert client.get('/api/library/exercises?type=bodyweight').json()['total'] == 7
    assert client.get('/api/library/exercises?q=哑铃&category=背部').json()['items'][0]['id'] == 'dumbbell_row'

CUSTOM_FOOD = {'name':'测试酸奶','category':'乳制品','state':'prepared',
    'kcal':100,'protein':8,'fat':4,'carbs':8,'source_label':'测试包装每100g标签'}

def test_library_edits_do_not_recalculate_old_meals_and_archive_is_durable():
    entry = client.post('/api/library/foods',json=CUSTOM_FOOD).json()
    meal = client.post('/api/meals',json={'food_id':entry['id'],'grams':150}).json()
    assert meal['nutrients']['kcal'] == 150
    assert meal['food_source'] == CUSTOM_FOOD['source_label']
    updated = client.put('/api/library/foods/'+entry['id'],json={**CUSTOM_FOOD,'kcal':120})
    assert updated.status_code == 200
    assert client.get('/api/meals').json()[0]['nutrients']['kcal'] == 150
    assert client.post('/api/meals',json={'food_id':entry['id'],'grams':100}).json()['nutrients']['kcal'] == 120
    assert client.delete('/api/library/foods/'+entry['id']).status_code == 200
    assert client.post('/api/meals',json={'food_id':entry['id'],'grams':100}).status_code == 422
    assert len(client.get('/api/meals').json()) == 2
    client.delete('/api/library/foods/rice')
    module.library.initialize(module.connection)
    assert client.get('/api/library/foods/rice').status_code == 404

def test_library_import_is_atomic_and_limits_nutrients():
    first={**CUSTOM_FOOD,'id':'import_a'}
    invalid={**CUSTOM_FOOD,'id':'import_b','protein':90,'fat':90}
    assert client.post('/api/library/foods/import',json=[first,invalid]).status_code == 422
    assert client.get('/api/library/foods/import_a').status_code == 404
    assert client.post('/api/library/foods/import',json=[first,{**CUSTOM_FOOD,'id':'rice'}]).status_code == 409
    assert client.get('/api/library/foods/import_a').status_code == 404
    assert client.post('/api/library/foods/import',json=[first]).json()['imported'] == 1
    assert client.get('/api/library/foods/export').json()['kind'] == 'foods'
    assert client.post('/api/library/foods',json={**CUSTOM_FOOD,'kcal':-10}).status_code == 422

def test_more_weighted_exercises_work_in_plan_training_and_rm():
    entry=client.post('/api/library/exercises',json={'name':'测试划船','category':'背部',
        'equipment':'器械','realtime_supported':True}).json()
    assert entry['realtime_supported'] is False
    assert client.put('/api/library/exercises/'+entry['id'],json={**entry,'equipment':'另一器械'}).status_code == 422
    assert client.post('/api/training',json={'exercise_id':entry['id'],'weight_kg':20,'sets':3,'reps':8,'rpe':7}).status_code == 200
    assert client.post('/api/rm',json={'exercise_id':entry['id'],'weight_kg':20,'reps':8,
        'measured_on':module.nutrition_today().isoformat(),'confirmed_maximum':True}).status_code == 200
    plan={'name':'扩展计划','days':[{'name':'周一','exercises':[{**PLAN['days'][0]['exercises'][0],'exercise_id':entry['id'],'weight_kg':10}]}]}
    assert client.post('/api/plans',json=plan).status_code == 200
    assert client.post('/api/training',json={'exercise_id':'pushup','weight_kg':0,'sets':3,'reps':8,'rpe':7}).status_code == 422
    plan['days'][0]['exercises'][0]['exercise_id']='unknown'
    assert client.post('/api/plans/assess',json=plan).status_code == 422
    assert client.put('/api/library/exercises/bench',json={'name':'不同卧推','category':'胸部','equipment':'哑铃'}).status_code == 422

def test_ai_uses_weighted_catalog_and_rejects_unknown_actions(monkeypatch):
    client.put('/api/profile',json=PROFILE)
    result=ai_result()
    async def fake(profile,rm,schema):
        assert 'dumbbell_row' in schema['$defs']['PlanExercise']['properties']['exercise_id']['enum']
        assert 'pushup' not in schema['$defs']['PlanExercise']['properties']['exercise_id']['enum']
        result['days'][0]['exercises'][0]['exercise_id']='pushup'
        return result,'test-model'
    monkeypatch.setattr(module.ai_planner,'generate',fake)
    assert client.post('/api/plans/generate').status_code == 502

def test_joint_classification_and_gif_assets():
    result=client.get('/api/library/exercises?category=肘屈曲&body_part=手臂').json()
    assert result['category_dimension']=='joint_movement'
    assert len(result['items'])==3
    assert '水平推' in result['categories']
    assert '胸部' in result['body_parts']
    assert client.get('/api/library/foods?category=乳制品').json()['category_dimension']=='food_type'
    from PIL import Image
    for entry in client.get('/api/catalog?extended=true').json()['exercises']:
        assert entry['joint_actions'] and entry['primary_muscles']
        assert entry['technique']['key_points']
        file=module.ROOT/'backend'/entry['demo']['url'].lstrip('/')
        with Image.open(file) as gif:
            assert gif.format=='GIF' and gif.n_frames>1
    assert client.get('/assets/exercise-demos/bench.gif').status_code==200

def test_reference_is_shared_with_prompts_and_edits_change_hash():
    payload={'name':'测试肘屈曲','category':'手臂','equipment':'哑铃',
        'movement_pattern':'肘屈曲','joint_actions':['肘屈伸'],'body_regions':['手臂'],
        'primary_muscles':['肱二头肌'],'secondary_muscles':['肱肌'],
        'technique':{'setup':['站稳'],'execution':['屈肘并控制返回'],'key_points':['不要摆动'],
            'common_errors':[{'id':'custom_swing','description':'观察躯干摆动','guidance':'站稳后复核'}]}}
    entry=client.post('/api/library/exercises',json=payload).json()
    before=client.get('/api/library/exercises/'+entry['id']+'/analysis-context').json()
    assert before['reference']['joint_actions']==entry['joint_actions']
    assert before['reference']['technique']==entry['technique']
    assert '膝超过脚尖' in before['system_prompt']
    payload['technique']['key_points']=['新的共同提示文案']
    assert client.put('/api/library/exercises/'+entry['id'],json=payload).status_code==200
    after=client.get('/api/library/exercises/'+entry['id']+'/analysis-context').json()
    assert after['reference_hash']!=before['reference_hash']
    assert after['reference']['technique']['key_points']==['新的共同提示文案']
    bench=module.library.find_entry(module.connection,'exercises','bench')
    context=module.library.exercise_content.analysis_context(bench,'front',2)
    assert 'bench_visible_control' in context['allowed_cue_ids']
    assert 'bench_bar_path' not in context['allowed_cue_ids']  # Unvalidated book candidate stays reference-only.
    changed={**bench,'technique':{**bench['technique'],'key_points':['更新的共同教学文案']}}
    update=client.put('/api/library/exercises/bench',json=changed)
    assert update.status_code==200
    assert update.json()['realtime_supported'] is True
    assert client.get('/api/library/exercises/bench/analysis-context').json()['reference']['technique']['key_points']==['更新的共同教学文案']

def test_visual_analysis_sends_shared_reference_and_rejects_wrong_evidence(monkeypatch):
    import base64, io, json, httpx
    from PIL import Image
    stream=io.BytesIO();Image.new('RGB',(32,32),'white').save(stream,format='JPEG')
    frame={'mime_type':'image/jpeg','image_base64':base64.b64encode(stream.getvalue()).decode()}
    config={'VISION_API_KEY':'test-secret','VISION_BASE_URL':'https://example.com/v1','VISION_MODEL':'test-vision'}
    monkeypatch.setattr(module.movement_analysis,'settings',lambda:config)
    observed=[]
    result={'status':'observations','summary':'疑似观察，建议复核','observations':[{
        'cue_id':'bench_visible_control','evidence':'截图中的左右位置疑似不一致',
        'frame_indices':[0,1],'confidence':'medium'}]}
    def handler(request):
        body=json.loads(request.content)
        reference=json.loads(body['messages'][1]['content'][0]['text'])['analysis_context']['reference']
        observed.append(reference)
        return httpx.Response(200,json={'choices':[{'finish_reason':'stop','message':{'content':json.dumps(result)}}]})
    original_client=httpx.AsyncClient
    monkeypatch.setattr(module.movement_analysis.httpx,'AsyncClient',lambda **kwargs:original_client(transport=httpx.MockTransport(handler),**kwargs))
    request={'exercise_id':'bench','camera_view':'front','frames':[frame,frame]}
    response=client.post('/api/movement/analyze',json=request)
    assert response.status_code==200
    assert observed[0]['primary_muscles']==['胸大肌']
    assert observed[0]['movement_pattern']=='水平推'
    assert response.json()['reference']==observed[0]
    assert response.json()['observations'][0]['guidance']==observed[0]['technique']['common_errors'][0]['guidance']
    assert 'image_base64' not in json.dumps(module.records('movement_analysis'))
    result['observations'][0]['frame_indices']=[99]
    assert client.post('/api/movement/analyze',json=request).status_code==502
    result['observations'][0]['frame_indices']=[0]
    result['observations'][0]['cue_id']='squat_visible_control'
    assert client.post('/api/movement/analyze',json=request).status_code==502
    assert len(module.records('movement_analysis'))==1
    invalid={**frame,'image_base64':base64.b64encode(b'not an image').decode()}
    assert client.post('/api/movement/analyze',json={**request,'frames':[invalid,invalid]}).status_code==422
    assert client.post('/api/movement/analyze',json={**request,'camera_view':'side'}).json()['status']=='insufficient_evidence'

def test_user_plan_is_preserved_and_versioned():
    assert client.put('/api/profile', json=PROFILE).status_code == 200
    first = client.post('/api/plans', json=PLAN).json()
    second = client.post('/api/plans', json=PLAN).json()
    assert first['id'] != second['id']
    assert len(first['days']) == 1
    assert first['days'][0]['exercises'][0]['weight_kg'] == 75
    assert first['days'][0]['exercises'][0]['sets'] == 4
    assert first['days'][0]['exercises'][0]['rest_seconds'] == 150
    assert first['source'] == 'user'
    assert first['assessment']['items'][0]['status'] == 'missing_rm'
    assert client.post('/api/plans').status_code == 422  # No automatic generation.

def test_restrictions_require_review_but_keep_user_plan():
    client.put('/api/profile', json={**PROFILE, 'restrictions': '肩部疼痛'})
    result = client.post('/api/plans', json=PLAN)
    assert result.status_code == 200
    assert result.json()['assessment']['items'][0]['status'] == 'missing_rm'
    assert result.json()['assessment']['items'][0]['risk_warning']
    client.put('/api/profile', json=PROFILE)

def test_nutrients_and_delete():
    response = client.post('/api/meals', json={'food_id': 'rice', 'grams': 150})
    meal = response.json()
    assert meal['nutrients']['kcal'] == 174
    assert meal['nutrients']['carbs'] == 38.9
    assert client.delete('/api/meals/' + meal['id']).status_code == 200
    assert client.delete('/api/meals/' + meal['id']).status_code == 404
    assert client.post('/api/meals', json={'food_id': 'unknown', 'grams': 150}).status_code == 422
    assert client.post('/api/meals', json={'food_id': 'rice', 'grams': -1}).status_code == 422

def test_pain_does_not_prescribe_more_load():
    response = client.post('/api/training', json={'exercise_id': 'bench', 'weight_kg': 20,
        'sets': 3, 'reps': 5, 'rpe': 7, 'pain': True})
    assert response.status_code == 200
    assert '停止自动加重' in response.json()['feedback']


def workout_payload(key='workout-test-0001', **changes):
    return {'request_id': key, 'day': module.nutrition_today().isoformat(),
        'duration_minutes': 40, 'notes': '昨晚睡眠较少，本次感觉有点疲劳',
        'exercises': [{'exercise_id': 'bench', 'notes': '下次注意控制下降',
            'detected_reps': 99, 'sets': [
                {'weight_kg': 40, 'reps': 8, 'rpe': 7, 'pain': False},
                {'weight_kg': 40, 'reps': 6, 'rpe': 9, 'pain': True}]}], **changes}


def test_workout_saved_once_and_profile_memory_uses_confirmed_sets():
    payload = workout_payload()
    result = client.post('/api/workouts', json=payload)
    assert result.status_code == 200
    first = result.json()
    assert first['summary']['total_sets'] == 2
    assert first['summary']['total_reps'] == 14  # Not the detector's 99.
    assert first['summary']['total_volume_kg'] == 560
    assert first['summary']['has_pain']
    assert '暂停' in first['summary']['exercises'][0]['next_step']
    assert client.post('/api/workouts', json=payload).json()['id'] == first['id']
    assert client.post('/api/workouts', json={**payload, 'notes': '变更'}).status_code == 409
    profile = client.get('/api/coach/profile').json()
    assert profile['facts'] == {}  # No automatic diagnosis or experience changes.
    memory = profile['training_memory']
    assert memory['session_count'] == 1 and memory['total_sets'] == 2
    assert memory['training_days_last_28'] == 1
    assert memory['exercise_progress'][0]['reps'] == 14
    assert memory['recent_discomfort'][0]['source_workout_id'] == first['id']
    assert len(client.get('/api/training').json()) == 2
    assert len(client.get('/api/workouts').json()['items']) == 1
    assert client.get('/api/rm').json() == []


def test_workout_validation_atomicity_and_dates():
    from datetime import timedelta
    base = workout_payload()
    invalid = {**base, 'exercises': base['exercises'] + [{**base['exercises'][0], 'exercise_id': 'pushup'}]}
    assert client.post('/api/workouts', json=invalid).status_code == 422
    assert client.get('/api/training').json() == []
    assert client.get('/api/workouts').json()['items'] == []
    assert client.post('/api/workouts', json={**base,
        'day': (module.nutrition_today() + timedelta(days=1)).isoformat()}).status_code == 422
    assert client.post('/api/workouts', json={**base, 'exercises': base['exercises'] * 2}).status_code == 422
    base['exercises'][0]['sets'][0]['reps'] = 0
    assert client.post('/api/workouts', json=base).status_code == 422


def test_high_effort_set_is_not_hidden_by_average_rpe():
    data = workout_payload()
    for s in data['exercises'][0]['sets']:
        s['pain'] = False
    result = client.post('/api/workouts', json=data).json()['summary']['exercises'][0]
    assert result['average_rpe'] == 8 and result['max_rpe'] == 9
    assert '用力较高' in result['next_step']


def test_workout_comparison_never_mixes_weight_basis():
    result = client.post('/api/workouts', json=workout_payload()).json()
    old = __import__('copy').deepcopy(result)
    old['exercises'][0]['weight_basis'] = '另一种负重口径'
    assert module.workouts.summarize(result, [old])['exercises'][0]['comparison'] is None


def test_workout_comparison_uses_exact_variant_and_previous_date():
    from datetime import timedelta
    old_day = (module.nutrition_today() - timedelta(days=3)).isoformat()
    before = workout_payload('workout-compare-1', day=old_day)
    before['exercises'][0]['sets'] = [{'weight_kg': 40, 'reps': 5, 'rpe': 7, 'pain': False}]
    first = client.post('/api/workouts', json=before).json()
    latest = client.post('/api/workouts', json=workout_payload('workout-compare-2')).json()
    comparison = latest['summary']['exercises'][0]['comparison']
    assert comparison['workout_id'] == first['id'] and comparison['volume_delta_kg'] == 360
    other = workout_payload('workout-compare-3')
    other['exercises'][0]['exercise_id'] = 'squat'
    assert client.post('/api/workouts', json=other).json()['summary']['exercises'][0]['comparison'] is None
    oldest = workout_payload('workout-compare-4', day=(module.nutrition_today() - timedelta(days=10)).isoformat())
    assert client.post('/api/workouts', json=oldest).json()['summary']['exercises'][0]['comparison'] is None
    assert client.get('/api/coach/profile').json()['training_memory']['last_training_day'] == module.nutrition_today().isoformat()


def test_legacy_training_joins_memory_without_migration_or_fake_sessions():
    client.post('/api/training', json={'exercise_id': 'bench', 'weight_kg': 20,
        'sets': 3, 'reps': 5, 'rpe': 7, 'pain': False})
    listing = client.get('/api/workouts').json()
    assert listing['items'][0]['source'] == 'legacy'
    assert listing['training_memory']['session_count'] == 1
    assert listing['training_memory']['total_sets'] == 3
    assert listing['items'][0].get('ai_review') is None


def test_ai_review_failure_keeps_training_and_valid_review_is_cached(monkeypatch):
    from fastapi import HTTPException
    result = client.post('/api/workouts', json=workout_payload()).json()
    url = '/api/workouts/' + result['id'] + '/review'
    async def unavailable(*args, **kwargs):
        raise HTTPException(503, '未配置模型')
    monkeypatch.setattr(module.ai_planner, 'chat_json', unavailable)
    assert client.post(url, json={'coach_id': 'gentle'}).status_code == 503
    assert client.get('/api/coach/profile').json()['training_memory']['session_count'] == 1
    seen = []
    async def valid(messages, **kwargs):
        seen.append(messages)
        return {'summary': '卧推记录2组，最后一组有不适。', 'strengths': ['你记录了每组实际次数和RPE。'],
                'next_steps': ['暂停引起不适的动作，先确认当前恢复情况。']}, 'test-review'
    monkeypatch.setattr(module.ai_planner, 'chat_json', valid)
    reviewed = client.post(url, json={'coach_id': 'gentle'}).json()
    assert reviewed['ai_review']['coach_id'] == 'gentle'
    assert reviewed['ai_review']['source'] == 'ai_advice'
    assert '棉棉' in seen[0][0]['content'] and '不能声称看过动作' in seen[0][0]['content']
    context = __import__('json').loads(seen[0][1]['content'])
    assert context['context']['training_memory']['session_count'] == 1
    assert context['workout']['exercises'][0]['sets'][1]['pain']
    assert client.post(url, json={'coach_id': 'gentle'}).status_code == 200
    assert len(seen) == 1
    assert client.get('/api/coach/profile').json()['facts'] == {}


def test_invalid_review_is_not_persisted(monkeypatch):
    result = client.post('/api/workouts', json=workout_payload()).json()
    async def invalid(*args, **kwargs):
        return {'summary': '无效', 'strengths': [], 'next_steps': []}, 'bad-model'
    monkeypatch.setattr(module.ai_planner, 'chat_json', invalid)
    assert client.post('/api/workouts/' + result['id'] + '/review', json={}).status_code == 502
    assert client.get('/api/workouts').json()['items'][0]['ai_review'] is None


def test_chat_receives_training_memory_and_detects_concurrent_workout(monkeypatch):
    client.post('/api/workouts', json=workout_payload())
    seen = []
    async def fake(message, history, profile, context):
        seen.append(context)
        client.post('/api/workouts', json=workout_payload('workout-concurrent-02'))
        return {'reply': '训练已记录', 'profile_updates': []}, 'test-model'
    monkeypatch.setattr(module.coach, 'respond', fake)
    assert client.post('/api/coach/messages', json={
        'request_id': 'workout-chat-001', 'message': '我下次卧推怎么安排？'}).status_code == 409
    assert seen[0]['training_memory']['session_count'] == 1
    assert client.get('/api/coach/messages').json()['turns'] == []

def test_media_is_pending_not_fake_analysis():
    result = client.post('/api/media', data={'kind': 'video', 'exercise_id': 'squat'},
                         files={'file': ('test.mp4', b'local-test', 'video/mp4')})
    assert result.status_code == 200
    assert result.json()['status'] == 'awaiting_integration'
    assert 'score' not in result.json()
    assert (Path(temp.name) / 'uploads' / result.json()['stored_name']).exists()

def test_reject_empty_and_wrong_media_type():
    assert client.post('/api/media', data={'kind': 'meal'},
        files={'file': ('empty.jpg', b'', 'image/jpeg')}).status_code == 422
    assert client.post('/api/media', data={'kind': 'meal'},
        files={'file': ('bad.txt', b'bad', 'text/plain')}).status_code == 415
    assert client.post('/api/media', data={'kind': 'video', 'exercise_id': 'unknown'},
        files={'file': ('test.mp4', b'local-test', 'video/mp4')}).status_code == 422

def test_validation_and_preview():
    assert client.put('/api/profile', json={**PROFILE, 'age': 12}).status_code == 422
    assert client.get('/').status_code == 200
    assert client.get('/api/health').json()['vision_enabled'] is False

def test_today_meal_groups_and_target_comparison():
    client.put('/api/profile', json=PROFILE)
    target = module.nutrition_target(PROFILE)
    client.post('/api/meals', json={'food_id': 'rice', 'grams': 150, 'meal_type': 'breakfast'})
    client.post('/api/meals', json={'food_id': 'egg', 'grams': 100, 'meal_type': 'breakfast'})
    client.post('/api/meals', json={'food_id': 'chicken', 'grams': 100, 'meal_type': 'lunch'})
    summary = client.get('/api/nutrition/today').json()
    assert summary['totals'] == {'kcal': 494.0, 'protein': 47.5, 'fat': 14.7, 'carbs': 40.0}
    assert summary['groups'][0]['totals']['kcal'] == 329
    assert summary['groups'][1]['totals']['kcal'] == 165
    assert summary['target'] == target
    assert summary['comparison']['protein']['remaining'] == 64.5
    assert summary['comparison']['kcal']['excess'] == 0

def test_rollover_excludes_old_food_and_rejects_backdating(monkeypatch):
    monkeypatch.setattr(module, 'nutrition_today', lambda: date(2026, 10, 10))
    previous = client.post('/api/meals', json={'food_id': 'rice', 'grams': 150}).json()
    assert len(client.get('/api/meals').json()) == 1
    monkeypatch.setattr(module, 'nutrition_today', lambda: date(2026, 10, 11))
    assert client.get('/api/meals').json() == []
    summary = client.get('/api/nutrition/today').json()
    assert summary['totals']['kcal'] == 0
    assert summary['day'] == '2026-10-11'
    assert client.delete('/api/meals/' + previous['id']).status_code == 422
    assert client.post('/api/meals', json={'food_id': 'rice', 'grams': 150, 'day': '2026-10-10'}).status_code == 422
    assert client.post('/api/meals', json={'food_id': 'rice', 'grams': 150, 'day': '2026-10-12'}).status_code == 422
    assert len(module.records('meal')) == 1  # History retained; not included in today's totals.

def test_excess_and_delete_recalculates_totals():
    client.put('/api/profile', json=PROFILE)
    meal = client.post('/api/meals', json={'food_id': 'rice', 'grams': 3000, 'meal_type': 'dinner'}).json()
    comparison = client.get('/api/nutrition/today').json()['comparison']['kcal']
    assert comparison['excess'] > 0
    assert comparison['remaining'] == 0
    assert comparison['percent'] > 100
    client.delete('/api/meals/' + meal['id'])
    assert client.get('/api/nutrition/today').json()['totals']['kcal'] == 0

def test_nutrition_targets_update_without_a_training_plan():
    assert client.get('/api/nutrition/today').json()['target_status'] == 'missing'
    client.put('/api/profile', json=PROFILE)
    assert client.get('/api/nutrition/today').json()['target']['protein'] == 112
    client.put('/api/profile', json={**PROFILE, 'weight_kg': 75})
    summary = client.get('/api/nutrition/today').json()
    assert summary['target_status'] == 'ready'
    assert summary['target']['protein'] == 120
    assert client.get('/api/plans').json() == []

def test_rm_reference_and_draft_assessment_do_not_change_plan():
    rm = client.post('/api/rm', json={'exercise_id':'bench','weight_kg':87,'reps':5,
        'measured_on':module.nutrition_today().isoformat(),'confirmed_maximum':True}).json()
    assert rm['reference_1rm_kg'] == 100
    result = client.post('/api/plans/assess', json=PLAN).json()
    assert result['items'][0]['load_percent'] == 75
    assert result['items'][0]['reference_1rm_kg'] == 100
    assert result['items'][0]['status'] == 'reference_only'
    assert client.get('/api/plans').json() == []
    saved = client.post('/api/plans', json=PLAN).json()
    assert saved['days'][0]['exercises'][0]['weight_kg'] == 75

def test_rm_evaluation_flags_high_load_and_rejects_unsupported_rm():
    from copy import deepcopy
    client.post('/api/rm',json={'exercise_id':'bench','weight_kg':100,'reps':1,
        'measured_on':module.nutrition_today().isoformat(),'confirmed_maximum':True})
    plan = deepcopy(PLAN)
    plan['days'][0]['exercises'][0]['weight_kg'] = 95
    assert client.post('/api/plans/assess',json=plan).json()['items'][0]['status'] == 'high_relative_load'
    plan['days'][0]['exercises'][0]['weight_kg'] = 105
    assert client.post('/api/plans/assess',json=plan).json()['items'][0]['status'] == 'above_reference'
    assert client.post('/api/rm',json={'exercise_id':'bench','weight_kg':80,'reps':11,
        'measured_on':module.nutrition_today().isoformat(),'confirmed_maximum':True}).status_code == 422

def test_rm_expiry_future_dates_and_nonmaximum_sets(monkeypatch):
    monkeypatch.setattr(module,'nutrition_today',lambda:date(2026,10,11))
    fields={'exercise_id':'bench','weight_kg':100,'reps':1,'confirmed_maximum':True}
    assert client.post('/api/rm',json={**fields,'measured_on':'2026-10-12'}).status_code == 422
    client.post('/api/rm',json={**fields,'measured_on':'2026-06-01'})
    assert client.post('/api/plans/assess',json=PLAN).json()['items'][0]['status'] == 'stale_rm'
    client.post('/api/rm',json={**fields,'measured_on':'2026-10-11','confirmed_maximum':False})
    assert client.post('/api/plans/assess',json=PLAN).json()['items'][0]['status'] == 'missing_rm'

def test_rm_is_matched_by_variant_and_measurement_date(monkeypatch):
    monkeypatch.setattr(module,'nutrition_today',lambda:date(2026,10,11))
    fields={'exercise_id':'bench','reps':1,'confirmed_maximum':True}
    client.post('/api/rm',json={**fields,'weight_kg':100,'measured_on':'2026-10-10'})
    client.post('/api/rm',json={**fields,'weight_kg':80,'measured_on':'2026-10-01'})
    assert client.get('/api/rm').json()[0]['weight_kg'] == 100
    plan={'name':'深蹲','days':[{'name':'周二','exercises':[{**PLAN['days'][0]['exercises'][0],'exercise_id':'squat'}]}]}
    assert client.post('/api/plans/assess',json=plan).json()['items'][0]['status'] == 'missing_rm'

def test_old_generated_templates_are_not_active_user_plans():
    module.save('plan',{'status':'starter_template','days':[]})
    assert client.get('/api/plans').json() == []

def test_legacy_meals_are_not_silently_assigned_to_breakfast():
    module.save('meal', {'day': module.nutrition_today().isoformat(), 'name': '旧记录',
        'nutrients': {'kcal': 100, 'protein': 10, 'fat': 2, 'carbs': 10}})
    summary = client.get('/api/nutrition/today').json()
    assert summary['groups'][-1]['meal_type'] == 'unassigned'
    assert summary['totals']['kcal'] == 100

def ai_result():
    return {'name': 'AI周计划', 'days': [{'name': f'训练日{i + 1}',
        'exercises': [{**PLAN['days'][0]['exercises'][0], 'weight_kg': None}]} for i in range(3)],
        'rationale': '根据增肌目标安排', 'warmup': '逐步热身',
        'recovery': '训练日之间恢复', 'progression': '根据完成情况复核'}


def test_onboarding_schedule_injury_context_and_confirmation(monkeypatch):
    assert client.get('/api/onboarding').json()['required']
    assert client.post('/api/onboarding/complete').status_code == 422
    facts = {**PROFILE, 'training_weekdays': [1, 3, 5], 'preferred_time': '19:00',
             'session_minutes': 45, 'equipment': '健身房杠铃哑铃', 'training_months': 8,
             'sleep_hours': 7, 'recovery_status': 'normal', 'restrictions': '历史肩伤',
             'injury_status': 'historical', 'goal_detail': '提高力量', 'load_increment_kg': 2.5}
    assert client.patch('/api/coach/profile', json=facts).status_code == 200
    assert client.get('/api/onboarding').json()['profile_ready']
    async def fake(profile, *args):
        assert profile['training_weekdays'] == [1, 3, 5] and profile['training_months'] == 8
        assert profile['restrictions'] == '历史肩伤'
        return ai_result(), 'test-model'
    monkeypatch.setattr(module.ai_planner, 'generate', fake)
    response = client.post('/api/plans/generate')
    assert response.status_code == 200, response.text
    draft = response.json()
    assert [d['weekday'] for d in draft['days']] == [1, 3, 5]
    assert all(d['start_time'] == '19:00' and d['duration_minutes'] == 45 for d in draft['days'])
    assert draft['risk_warnings'] and len(draft['weeks']) == draft['cycle_weeks'] == 4
    plan = client.post('/api/plans', json={k: draft[k] for k in ('name', 'days', 'generation_id')})
    assert plan.status_code == 200
    assert client.post('/api/onboarding/complete').status_code == 200
    assert client.get('/api/onboarding').json()['required'] is False
    assert client.patch('/api/coach/profile', json={'training_weekdays': [1, 1]}).status_code == 422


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


def test_progression_versions_idempotence_and_undo(monkeypatch):
    plan = _progress_plan()
    _plan_workout(plan, 'prior-plan-workout', day=module.nutrition_today() - module.timedelta(days=7))
    workout = _plan_workout(plan, 'current-plan-workout')
    calls = []
    async def fake(messages, **kwargs):
        import json
        context = json.loads(messages[1]['content'])
        assert context['increase_eligible']
        calls.append(1)
        return {'summary': '两次达标且保留余力，下次增加次数。', 'changes': [
            {'exercise_id': 'bench', 'weight_kg': 75, 'reps': 6, 'reason': '连续完成目标，先增加每组1次。'}]}, 'test-model'
    monkeypatch.setattr(module.ai_planner, 'chat_json', fake)
    event = client.post(f"/api/workouts/{workout['id']}/progression")
    assert event.status_code == 200, event.text
    assert event.json()['status'] == 'applied'
    current = client.get('/api/plans').json()[0]
    assert current['version'] == 2 and current['days'][0]['exercises'][0]['reps'] == 6
    assert current['cycle_week'] == 2
    assert client.post(f"/api/workouts/{workout['id']}/progression").json() == event.json()
    assert len(calls) == 1 and len(client.get('/api/plans').json()) == 2
    assert client.get('/api/rm').json()[0]['weight_kg'] == 100
    assert client.post(f"/api/plans/changes/{event.json()['id']}/undo").status_code == 200
    assert client.get('/api/plans').json()[0]['days'][0]['exercises'][0]['reps'] == 5


@pytest.mark.parametrize('pain,rpe,complete,readiness', [(True, 7, True, 'normal'), (False, 9, True, 'normal'), (False, 7, False, 'normal'), (False, 7, True, 'poor')])
def test_progression_rejects_unsafe_increase_without_losing_workout(monkeypatch, pain, rpe, complete, readiness):
    plan = _progress_plan()
    _plan_workout(plan, 'prior-safe-workout', day=module.nutrition_today() - module.timedelta(days=7))
    workout = _plan_workout(plan, 'current-risk-workout', pain=pain, rpe=rpe, complete=complete, readiness=readiness)
    async def fake(*args, **kwargs):
        return {'summary': '增加重量', 'changes': [{'exercise_id': 'bench', 'weight_kg': 77.5, 'reps': 5, 'reason': '测试无效进阶'}]}, 'test-model'
    monkeypatch.setattr(module.ai_planner, 'chat_json', fake)
    assert client.post(f"/api/workouts/{workout['id']}/progression").status_code == 502
    assert len(client.get('/api/workouts').json()['items']) == 2
    assert client.get('/api/plans').json()[0]['id'] == plan['id']


def test_plan_edit_rejects_stale_base_and_keeps_old_version():
    plan = _progress_plan()
    edited = {**PLAN, 'name': '修改后计划', 'base_plan_id': plan['id']}
    assert client.post('/api/plans', json=edited).status_code == 200
    assert client.post('/api/plans', json=edited).status_code == 409
    assert len(client.get('/api/plans').json()) == 2


def test_same_day_records_do_not_count_as_two_progression_sessions(monkeypatch):
    plan = _progress_plan()
    _plan_workout(plan, 'same-day-first')
    workout = _plan_workout(plan, 'same-day-second')
    async def fake(messages, **kwargs):
        import json
        assert json.loads(messages[1]['content'])['increase_eligible'] is False
        return {'summary': '今天记录两次，只视为一个训练日，保持负荷。', 'changes': []}, 'test-model'
    monkeypatch.setattr(module.ai_planner, 'chat_json', fake)
    result = client.post(f"/api/workouts/{workout['id']}/progression")
    assert result.status_code == 200
    assert result.json()['changes'] == []
    assert client.get('/api/plans').json()[0]['days'][0]['exercises'][0]['reps'] == 5


def test_week_completion_uses_targets_at_time_of_each_workout(monkeypatch):
    _progress_plan()
    plan = client.post('/api/plans', json={**PLAN, 'days': [PLAN['days'][0],
        {**PLAN['days'][0], 'name': '周四'}]}).json()
    _plan_workout(plan, 'previous-week-day-a', day=module.nutrition_today() - module.timedelta(days=7))
    current = _plan_workout(plan, 'current-week-day-a')
    async def fake(messages, **kwargs):
        import json
        context = json.loads(messages[1]['content'])
        changes = [{'exercise_id': 'bench', 'weight_kg': 75, 'reps': 6, 'reason': '连续达标'}] if context['increase_eligible'] else []
        return {'summary': '根据确认记录评估。', 'changes': changes}, 'test-model'
    monkeypatch.setattr(module.ai_planner, 'chat_json', fake)
    first = client.post(f"/api/workouts/{current['id']}/progression")
    assert first.status_code == 200
    updated = client.get('/api/plans').json()[0]
    assert updated['cycle_week'] == 1 and updated['days'][0]['exercises'][0]['reps'] == 6
    second = client.post('/api/workouts', json={'request_id': 'current-week-day-b',
        'plan_id': updated['id'], 'plan_day': '周四', 'completed_plan_day': True,
        'exercises': [{'exercise_id': 'bench', 'sets': [{'weight_kg': 75, 'reps': 5, 'rpe': 7} for _ in range(4)]}]}).json()
    assert client.post(f"/api/workouts/{second['id']}/progression").status_code == 200
    assert client.get('/api/plans').json()[0]['cycle_week'] == 2


def test_plan_uses_workout_memory_and_rejects_stale_training_draft(monkeypatch):
    client.put('/api/profile', json=PROFILE)
    client.post('/api/workouts', json=workout_payload())
    captured = []
    async def fake(profile, rm, schema):
        captured.append(profile['training_memory'])
        return ai_result(), 'test-model'
    monkeypatch.setattr(module.ai_planner, 'generate', fake)
    draft = client.post('/api/plans/generate').json()
    assert captured[0]['session_count'] == 1
    assert captured[0]['recent_discomfort'][0]['exercise_id'] == 'bench'
    client.post('/api/workouts', json=workout_payload('workout-new-after-plan'))
    response = client.post('/api/plans', json={k: draft[k] for k in ('name', 'days', 'generation_id')})
    assert response.status_code == 409 and '训练档案' in response.text

def test_ai_generation_is_a_draft_and_preserves_provenance(monkeypatch):
    client.put('/api/profile', json=PROFILE)
    async def fake(profile, rm, schema):
        assert profile['goal'] == 'muscle_gain'
        assert rm == {}
        return ai_result(), 'test-model'
    monkeypatch.setattr(module.ai_planner, 'generate', fake)
    result = client.post('/api/plans/generate', json={})
    assert result.status_code == 200
    draft = result.json()
    assert client.get('/api/plans').json() == []
    assert draft['assessment']['items'][0]['status'] == 'missing_load'
    saved = client.post('/api/plans', json={k: draft[k] for k in ('name', 'days', 'generation_id')})
    assert saved.status_code == 200
    assert saved.json()['source'] == 'ai'
    assert saved.json()['model'] == 'test-model'
    assert len(client.get('/api/plans').json()) == 1
    client.put('/api/profile', json={**PROFILE, 'weight_kg': 80})
    assert client.post('/api/plans', json={k: draft[k] for k in ('name', 'days', 'generation_id')}).status_code == 200

def test_ai_rejects_invalid_day_count_and_excessive_load(monkeypatch):
    client.put('/api/profile', json=PROFILE)
    result = ai_result()
    async def fake(*args):
        return result, 'test-model'
    monkeypatch.setattr(module.ai_planner, 'generate', fake)
    result['days'].pop()
    assert client.post('/api/plans/generate').status_code == 502
    result['days'].append({'name': '训练日3', 'exercises': [PLAN['days'][0]['exercises'][0].copy()]})
    client.post('/api/rm', json={'exercise_id': 'bench', 'weight_kg': 50, 'reps': 1,
        'measured_on': module.nutrition_today().isoformat(), 'confirmed_maximum': True})
    assert client.post('/api/plans/generate').status_code == 502
    assert module.records('plan_draft') == []

def test_ai_missing_config_is_explicit_and_secrets_not_exposed(monkeypatch):
    monkeypatch.setattr(module.ai_planner, 'settings', lambda: {'AI_API_KEY': '', 'AI_BASE_URL': '', 'AI_MODEL': ''})
    assert client.post('/api/plans/generate').status_code == 422
    client.put('/api/profile', json=PROFILE)
    assert client.post('/api/plans/generate').status_code == 503
    assert client.get('/api/ai/status').json()['configured'] is False
    monkeypatch.setattr(module.ai_planner, 'settings', lambda: {'AI_API_KEY': 'secret', 'AI_BASE_URL': 'https://example.com', 'AI_MODEL': 'test'})
    assert 'secret' not in client.get('/api/ai/status').text


def test_memory_profile_edit_history_forget_and_owner_isolation(monkeypatch):
    message = '我以后每次只能练45分钟'

    async def respond(message, history, profile, context):
        return {'reply': '以后按45分钟安排。', 'profile_updates': [
            {'field': 'session_minutes', 'value': 45, 'evidence': '每次只能练45分钟'}]}, 'test'

    monkeypatch.setattr(module.coach, 'respond', respond)
    assert client.post('/api/coach/messages', json={'request_id': 'memory-profile-1', 'message': message}).status_code == 200
    endpoint = '/api/coach/memories'
    fact, = client.get(endpoint, params={'domain': 'profile'}).json()['items']
    path = endpoint + '/' + fact['id']
    assert client.get(path).json()['sources'][0]['kind'] == 'coach_turn'
    assert client.patch(path, json={'expected_version': 'wrong', 'value': 35}).status_code == 409
    updated = client.patch(path, json={'expected_version': fact['version'], 'value': 35}).json()
    assert updated['value']['value'] == 35
    assert client.get(path).json()['status'] == 'historical'
    d = module.database
    with d.get_engine(module.DB).begin() as conn:
        other = module.auth.new_user(conn, email='memory-other@example.com', password_hash=module.auth.DUMMY_HASH)
        token = module.auth.create_session(conn, other, 'test')['access_token']
    assert client.get(path, headers={'Authorization': 'Bearer ' + token}).status_code == 404
    assert client.delete(path).status_code == 200
    assert client.get(path).status_code == 404
    assert client.get('/api/coach/messages').json()['turns'][0]['user_message'] == message
    with module.connection() as db:
        assert not module.memory.recent_window(db, module.memory.exclusions(db))
    assert client.delete(endpoint + '/' + updated['id']).status_code == 200
    assert 'session_minutes' not in client.get('/api/coach/profile').json()['facts']


def test_memory_nutrition_range_tracks_deleted_source():
    day = module.nutrition_today().isoformat()
    food = client.get('/api/catalog').json()['foods'][0]
    record = client.post('/api/meals', json={'food_id': food['id'], 'grams': 100, 'meal_type': 'breakfast'}).json()
    search = {'query': '近7天吃了多少蛋白质', 'domain': 'nutrition'}
    endpoint = '/api/coach/memories'
    def summary():
        result = client.post(endpoint + '/search', json=search)
        assert result.status_code == 200
        row = result.json()['items'][0]
        assert row['valid_to'] == day
        assert client.get(endpoint + '/' + row['id']).status_code == 200
        return row['value']
    assert summary()['recorded_days'] == 1
    assert client.delete('/api/meals/' + record['id']).status_code == 200
    value = summary()
    assert value['recorded_days'] == 0
    assert value['days_in_range'] == 7
    assert value['average_per_recorded_day'] is None


def test_memory_compacts_without_replaying_and_retrieves_archived_dialogue(monkeypatch):
    import asyncio
    from backend import database, memory_worker
    monkeypatch.setattr(memory_worker.ai_planner, 'status', lambda: {'configured': False})
    monkeypatch.setattr(memory_worker.database, 'owner', module.database.owner)
    with module.connection() as db:
        for index in range(14):
            db.write('coach_turn', f'coach-turn-example-{index}', {
                'user_message': '原先决定练哑铃卧推' if index == 0 else f'安排第{index}天',
                'reply': '已收到', 'created_at': module.database.now().isoformat(),
            })
        module.memory.queue_dialogue(db)
    assert asyncio.run(memory_worker.process(module.connection))
    endpoint = '/api/coach/memories'
    result = client.get(endpoint, params={'domain': 'dialogue', 'layer': 'short'}).json()
    row, = result['items']
    assert row['id'] == 'dialogue-rolling'
    assert any('哑铃卧推' in entry['quote'] for entry in row['value'])
    recalled = module.coach_context('原先决定练哑铃卧推')['recalled_memory']
    echoed = [entry for entry in recalled if any(ref['id'] == 'coach-turn-example-0' for ref in entry['sources'])]
    assert len(echoed) == 1
    assert client.delete(endpoint + '/' + row['id']).status_code == 200
    assert not client.post(endpoint + '/search', json={'domain': 'dialogue', 'query': '哑铃卧推'}).json()['items']
    with module.connection() as db:
        assert db.read('coach_turn', 'coach-turn-example-0')['user_message'] == '原先决定练哑铃卧推'


def test_memory_plan_versions_and_forgotten_workout_in_coach_context():
    from copy import deepcopy
    endpoint = '/api/coach/memories'
    first = client.post('/api/plans', json=PLAN).json()
    edit = deepcopy(PLAN)
    edit['base_plan_id'] = first['id']
    edit['days'][0]['exercises'][0]['reps'] = 6
    second = client.post('/api/plans', json=edit).json()
    plans = client.get(endpoint, params={'domain': 'plan', 'historical': True}).json()['items']
    assert [(row['sources'][0]['id'], row['status']) for row in plans] == [
        (second['id'], 'current'), (first['id'], 'historical')]
    assert plans[0]['value']['changed_days'] == ['周一']

    workout = client.post('/api/workouts', json={
        'request_id': 'memory-workout-1', 'exercises': [{'exercise_id': 'bench', 'sets': [
            {'weight_kg': 64, 'reps': 8, 'rpe': 7}]}],
    }).json()
    result = client.post(endpoint + '/search', json={'domain': 'training', 'exercise_id': 'bench', 'query': '卧推'}).json()
    remembered = next(row for row in result['items'] if row['type'] == 'session')
    assert client.get(endpoint + '/' + remembered['id']).json()['value']['exercises'][0]['sets'][0]['weight_kg'] == 64
    assert client.delete(endpoint + '/' + remembered['id']).status_code == 200
    assert module.coach_context('上次卧推')['training_memory']['session_count'] == 0
    assert client.get('/api/workouts').json()['items'][0]['id'] == workout['id']


def test_memory_temporary_schedule_stays_out_of_profile(monkeypatch):
    async def respond(message, history, profile, context):
        return {'reply': '明白，今天先控制在30分钟。', 'profile_updates': [
            {'field': 'session_minutes', 'value': 30, 'evidence': '今天只练30分钟'}]}, 'test'

    monkeypatch.setattr(module.coach, 'respond', respond)
    response = client.post('/api/coach/messages', json={
        'request_id': 'memory-temporary-1', 'message': '我今天只练30分钟'})
    assert response.status_code == 200
    assert response.json()['profile_changes'] == []
    assert 'session_minutes' not in response.json()['profile']['facts']


def test_memory_model_compression_rejects_invented_quotes(monkeypatch):
    import asyncio
    from backend import memory_worker

    async def hallucinated_passage(messages, max_tokens):
        return {'passages': [{'turn_id': 'coach-turn-source', 'topic': '训练', 'evidence': '我已经练完深蹲'}]}, 'test'

    monkeypatch.setattr(memory_worker.ai_planner, 'status', lambda: {'configured': True})
    monkeypatch.setattr(memory_worker.ai_planner, 'chat_json', hallucinated_passage)
    rows = [{'id': 'coach-turn-source', 'user_message': '我计划明天练深蹲'}]
    with pytest.raises(ValueError, match='invalid summary evidence'):
        asyncio.run(memory_worker.summarize(rows, 0))
    fallback, = asyncio.run(memory_worker.summarize(rows, 3))
    assert fallback.evidence == rows[0]['user_message']
