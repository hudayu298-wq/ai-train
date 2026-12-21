"""Human coaching: explicit grants, live source reads, no copied private dossiers."""
import hashlib
import json
from uuid import uuid4
from typing import Literal
from fastapi import APIRouter, HTTPException, Query, Response
from pydantic import BaseModel, Field, ConfigDict
from sqlalchemy import select, func
try:
    from ... import database as d
except ImportError:
    import database as d


class Input(BaseModel):
    model_config = ConfigDict(str_strip_whitespace=True, extra='forbid')


class Application(Input):
    name: str = Field(min_length=1, max_length=80)
    bio: str = Field(min_length=1, max_length=2000)
    qualifications: str = Field(min_length=1, max_length=2000)


class Grant(Input):
    coach_id: str
    scopes: list[Literal['plans', 'videos', 'analysis']] = Field(min_length=1, max_length=3)


class Decision(Input):
    action: Literal['accept', 'decline', 'end']


class Review(Input):
    text: str = Field(min_length=1, max_length=6000)
    revision: str
    request_id: str | None = Field(default=None, pattern=r'^[0-9a-f]{32}$')


class ReviewFeedback(Input):
    choice: Literal['consider', 'question', 'decline']
    version: int = Field(ge=0, strict=True)


class TextAttachment(BaseModel):
    model_config = ConfigDict(extra='forbid')
    name: str = Field(pattern=r'^[^/\\:\x00-\x1f]{1,90}\.(txt|csv|md)$')
    content: str = Field(min_length=1, max_length=8192, pattern=r'^[^\x00]+$')


class Message(Input):
    attachment: TextAttachment | None = None
    text: str = Field(min_length=1, max_length=2000)
    request_id: str = Field(pattern=r'^[0-9a-f]{32}$')
    revision: str = Field(min_length=1, max_length=64)
    video_id: str | None = Field(default=None, min_length=1, max_length=100)


class Seen(Input):
    message_id: str = Field(pattern=r'^[0-9a-f]{32}$')
    revision: str = Field(min_length=1, max_length=64)


def message_scope(student_id, order_id):
    records = d.records_table.c
    return (
        records.user_id == student_id,
        records.kind == 'coaching_message',
        records.payload['order_id'].as_string() == order_id,
    )


def seen_key(uid, key):
    return key + ('-student' if uid == d.owner() else '-coach')


def message_view(payload, message_id, db=None, uid=None, order=None):
    attachment = {}
    if payload.get('attachment'):
        attachment['attachment'] = payload['attachment']
    if payload['author_id'] == d.owner() and payload.get('request_id'):
        attachment['request_id'] = payload['request_id']
    if payload.get('video_id') and order and 'videos' in order['scopes']:
        media = read(db, uid, 'media', payload['video_id'])
        if media and media.get('kind') == 'video':
            attachment['video'] = {'id': payload['video_id'], 'exercise_id': media.get('exercise_id')}
    return {
        **attachment,
        'id': message_id,
        'text': payload['text'],
        'sender': payload['sender'],
        'mine': payload['author_id'] == d.owner(),
        'created_at': payload['created_at'],
    }


def rows(db, kind, uid=None):
    q = select(d.records_table.c.user_id, d.records_table.c.id, d.records_table.c.payload).where(d.records_table.c.kind == kind)
    if uid is not None:
        q = q.where(d.records_table.c.user_id == uid)
    return [dict(r._mapping) for r in db.conn.execute(q)]


def read(db, uid, kind, key):
    return db.conn.execute(select(d.records_table.c.payload).where(
        d.records_table.c.user_id == uid, d.records_table.c.kind == kind,
        d.records_table.c.id == key)).scalar_one_or_none()


def lock_student(db, uid):
    # All grant transitions and cross-owner reads serialize with student writes.
    if db.conn.dialect.name == 'sqlite':
        db.conn.execute(d.users.update().where(d.users.c.id == uid).values(active=d.users.c.active))
    user = db.conn.execute(select(d.users.c.id).where(d.users.c.id == uid,
        d.users.c.active.is_(True)).with_for_update()).first()
    if not user:
        raise HTTPException(404, '学员不存在')


def relation(db, key):
    r = db.conn.execute(select(d.records_table.c.user_id).where(
        d.records_table.c.kind == 'coaching_order', d.records_table.c.id == key)).first()
    if not r:
        raise HTTPException(404, '服务单不存在')
    uid = r[0]
    lock_student(db, uid)
    value = read(db, uid, 'coaching_order', key)
    if not value or d.owner() not in (uid, value['coach_id']):
        raise HTTPException(404, '服务单不存在')
    return uid, value


def store_order(db, uid, key, value):
    db.conn.execute(d.records_table.update().where(d.records_table.c.user_id == uid,
        d.records_table.c.kind == 'coaching_order', d.records_table.c.id == key).values(payload=value))


def epoch(db, uid):
    return (read(db, uid, 'privacy_meta', 'context_epoch') or {}).get('nonce', 'legacy')


def source_revision(db, uid, order):
    kinds = {'plans': ['plan'], 'videos': ['media'], 'analysis': ['movement_analysis', 'workout']}
    content = [epoch(db, uid), order['grant_revision']]
    for scope in sorted(order['scopes']):
        for kind in kinds[scope]:
            content.append(rows(db, kind, uid))
    return hashlib.sha256(json.dumps(content, sort_keys=True, default=str).encode()).hexdigest()


def coach_available(db, coach_id):
    coach = read(db, coach_id, 'online_coach', 'profile') or {}
    active = db.conn.execute(select(d.users.c.active).where(d.users.c.id == coach_id)).scalar()
    return coach.get('status') == 'approved' and bool(active)


def require_active(db, uid, order):
    if order['status'] != 'active' or not coach_available(db, order['coach_id']):
        raise HTTPException(403, '服务或教练授权已结束')


def router(connection, data):
    api = APIRouter(prefix='/api/online-coaching', tags=['online-coaching'])

    @api.put('/application')
    def apply(body: Application):
        with connection() as db:
            db.lock_user()
            value = {**body.model_dump(), 'status': 'pending', 'updated_at': d.now().isoformat()}
            db.write('online_coach', 'profile', value)
            return value

    @api.get('/application')
    def application():
        with connection() as db:
            return db.read('online_coach', 'profile') or {}

    @api.get('/applications')
    def applications():
        with connection() as db:
            admin(db)
            return [{'id': r['user_id'], **r['payload']} for r in rows(db, 'online_coach')]

    def admin(db):
        role = db.conn.execute(select(d.users.c.role).where(d.users.c.id == d.owner())).scalar()
        if role != 'admin':
            raise HTTPException(403, '仅管理员可审核')

    @api.post('/applications/{uid}/{decision}')
    def approve(uid: str, decision: Literal['approve', 'reject']):
        with connection() as db:
            admin(db)
            lock_student(db, uid)
            value = read(db, uid, 'online_coach', 'profile')
            if not value:
                raise HTTPException(404, '申请不存在')
            value = {**value, 'status': 'approved' if decision == 'approve' else 'rejected',
                     'reviewed_by': d.owner(), 'reviewed_at': d.now().isoformat()}
            db.conn.execute(d.records_table.update().where(d.records_table.c.user_id == uid,
                d.records_table.c.kind == 'online_coach', d.records_table.c.id == 'profile').values(payload=value))
            return value

    @api.get('/coaches')
    def coaches():
        with connection() as db:
            return [{'id': r['user_id'], **{k: r['payload'][k] for k in ('name', 'bio', 'qualifications')}}
                for r in rows(db, 'online_coach') if r['payload'].get('status') == 'approved'
                and db.conn.execute(select(d.users.c.active).where(d.users.c.id == r['user_id'])).scalar()]

    @api.post('/orders')
    def hire(body: Grant):
        with connection() as db:
            db.lock_user()
            coach = read(db, body.coach_id, 'online_coach', 'profile') or {}
            active = db.conn.execute(select(d.users.c.active).where(d.users.c.id == body.coach_id)).scalar()
            if body.coach_id == d.owner() or coach.get('status') != 'approved' or not active:
                raise HTTPException(409, '请选择可接单的其他教练')
            if any(r['coach_id'] == body.coach_id and r['status'] in ('pending', 'active') for r in db.records('coaching_order')):
                raise HTTPException(409, '已有待接单或进行中的服务')
            key = str(uuid4())
            value = {'coach_id': body.coach_id, 'coach_name': coach['name'], 'scopes': sorted(set(body.scopes)),
                     'status': 'pending', 'created_at': d.now().isoformat(), 'grant_revision': str(uuid4())}
            db.write('coaching_order', key, value)
            return {'id': key, 'student_id': d.owner(), **value}

    @api.get('/orders')
    def orders(response: Response):
        response.headers['Cache-Control'] = 'no-store'
        with connection() as db:
            result = []
            records = d.records_table.c
            viewer = d.owner()
            orders_query = select(records.user_id, records.id, records.payload).where(
                records.kind == 'coaching_order',
                (records.user_id == viewer) | (records.payload['coach_id'].as_string() == viewer))
            for r in db.conn.execute(orders_query).mappings():
                v = r['payload']
                if d.owner() in (r['user_id'], v['coach_id']):
                    reviews = []
                    active = v['status'] == 'active' and coach_available(db, v['coach_id'])
                    revision = None
                    review_query = select(records.id, records.payload).where(
                        records.kind == 'coaching_review', records.user_id == r['user_id'],
                        records.payload['order_id'].as_string() == r['id'])
                    for item in db.conn.execute(review_query).mappings():
                        p = item['payload']
                        if p['order_id'] == r['id']:
                            if active and revision is None:
                                revision = source_revision(db, r['user_id'], v)
                            valid = (active and p['revision'] == revision
                                     and p['grant_revision'] == v['grant_revision']
                                     and not p.get('privacy_invalidated'))
                            reviews.append({
                                'id': item['id'], 'valid': valid, 'created_at': p['created_at'],
                                'text': p['text'] if valid else '来源或服务授权已变化，建议已失效',
                                'feedback': p.get('feedback') if valid else None,
                            })
                    student_name = db.conn.execute(select(d.users.c.display_name).where(d.users.c.id == r['user_id'])).scalar()
                    unread = 0
                    if active:
                        marker = read(db, r['user_id'], 'coaching_seen', seen_key(r['user_id'], r['id'])) or {}
                        records = d.records_table.c
                        unread = db.conn.execute(select(func.count()).select_from(d.records_table).where(
                            *message_scope(r['user_id'], r['id']),
                            records.payload['author_id'].as_string() != d.owner(),
                            records.seq > marker.get('seq', 0))).scalar_one()
                    result.append({'id': r['id'], 'student_id': r['user_id'], 'student_name': student_name,
                                   **v, 'reviews': reviews, 'unread': unread})
            return result

    @api.post('/orders/{key}/decision')
    def decide(key: str, body: Decision):
        with connection() as db:
            uid, v = relation(db, key)
            if body.action == 'end':
                if v['status'] not in ('pending', 'active'):
                    return v
                status = 'ended'
            else:
                if d.owner() != v['coach_id'] or v['status'] != 'pending':
                    raise HTTPException(409, '当前不能接单或拒单')
                require_coach = read(db, d.owner(), 'online_coach', 'profile') or {}
                if require_coach.get('status') != 'approved':
                    raise HTTPException(403, '教练未通过审核')
                status = 'active' if body.action == 'accept' else 'declined'
            v = {**v, 'status': status, 'grant_revision': str(uuid4())}
            store_order(db, uid, key, v)
            if status in ('ended', 'declined'):
                db.conn.execute(d.records_table.delete().where(*message_scope(uid, key)))
                db.conn.execute(d.records_table.delete().where(
                    d.records_table.c.user_id == uid, d.records_table.c.kind == 'coaching_seen',
                    d.records_table.c.id.in_([key + '-student', key + '-coach'])))
                for r in rows(db, 'coaching_review', uid):
                    if r['payload']['order_id'] == key:
                        db.conn.execute(d.records_table.update().where(d.records_table.c.user_id == uid,
                            d.records_table.c.kind == 'coaching_review', d.records_table.c.id == r['id']).values(
                            payload={**r['payload'], 'text': '', 'feedback': None, 'privacy_invalidated': True}))
            return v

    @api.get('/orders/{key}/messages')
    def get_messages(
        key: str, response: Response,
        after: str | None = Query(None, max_length=36),
        before: str | None = Query(None, max_length=36),
    ):
        if after and before:
            raise HTTPException(422, '请选择一个翻页方向')
        response.headers['Cache-Control'] = 'no-store'
        with connection() as db:
            uid, order = relation(db, key)
            require_active(db, uid, order)
            records = d.records_table.c
            conditions = message_scope(uid, key)
            cursor = after or before
            seq = None
            if cursor:
                seq = db.conn.execute(select(records.seq).where(
                    *conditions, records.id == cursor,
                )).scalar_one_or_none()
            reset = bool(cursor and seq is None)
            ascending = bool(after and not reset)
            query = select(records.id, records.payload).where(*conditions)
            if seq is not None:
                query = query.where(records.seq > seq if ascending else records.seq < seq)
            page_size = 40
            result = db.conn.execute(query.order_by(
                records.seq.asc() if ascending else records.seq.desc(),
            ).limit(page_size + 1)).all()
            page = result[:page_size]
            if not ascending:
                page.reverse()
            return {
                'messages': [message_view(row.payload, row.id, db, uid, order) for row in page],
                'more': len(result) > page_size,
                'reset': reset,
                'revision': epoch(db, uid),
            }

    @api.post('/orders/{key}/messages/seen')
    def mark_seen(key: str, body: Seen):
        with connection() as db:
            uid, order = relation(db, key)
            require_active(db, uid, order)
            if body.revision != epoch(db, uid):
                raise HTTPException(409, '共享资料已变更，请刷新对话')
            records = d.records_table.c
            seq = db.conn.execute(select(records.seq).where(
                *message_scope(uid, key), records.id == body.message_id)).scalar_one_or_none()
            if seq is None:
                raise HTTPException(404, '消息已失效')
            # Both cursors share the order's student lock, avoiding reversed owner locks.
            marker = seen_key(uid, key)
            if seq > (read(db, uid, 'coaching_seen', marker) or {}).get('seq', 0):
                stmt = d.dialect_insert(db.conn, d.records_table).values(
                    user_id=uid, kind='coaching_seen', id=marker, payload={'seq': seq})
                db.conn.execute(stmt.on_conflict_do_update(
                    index_elements=['user_id', 'kind', 'id'], set_={'payload': {'seq': seq}}))
            return {'saved': True}

    @api.post('/orders/{key}/messages')
    def send_message(key: str, body: Message, response: Response):
        response.headers['Cache-Control'] = 'no-store'
        with connection() as db:
            uid, order = relation(db, key)
            require_active(db, uid, order)
            if body.revision != epoch(db, uid):
                raise HTTPException(409, '共享资料已变更，请刷新对话')
            if body.video_id:
                if 'videos' not in order['scopes']:
                    raise HTTPException(403, '未授权视频')
                media = read(db, uid, 'media', body.video_id)
                if not media or media.get('kind') != 'video':
                    raise HTTPException(404, '视频不可用')
            # Scope retry keys to both the sender and the service.
            identity = f'{key}:{d.owner()}:{body.request_id}'
            message_id = hashlib.sha256(identity.encode()).hexdigest()[:32]
            saved = read(db, uid, 'coaching_message', message_id)
            attachment = body.attachment.model_dump() if body.attachment else None
            if saved:
                if saved.get('attachment') != attachment:
                    raise HTTPException(409, '附件已变化，请重新发送')
                if saved['text'] != body.text or saved.get('video_id') != body.video_id:
                    raise HTTPException(409, '发送内容已变化，请重新发送')
                return message_view(saved, message_id, db, uid, order)
            payload = {
                'order_id': key, 'text': body.text, 'author_id': d.owner(), 'request_id': body.request_id,
                'sender': 'student' if uid == d.owner() else 'coach',
                'created_at': d.now().isoformat(),
            }
            if attachment:
                payload['attachment'] = attachment
            if body.video_id:
                payload['video_id'] = body.video_id
            db.conn.execute(d.records_table.insert().values(
                user_id=uid, kind='coaching_message', id=message_id, payload=payload,
            ))
            return message_view(payload, message_id, db, uid, order)

    @api.get('/orders/{key}/sources')
    def sources(key: str, response: Response):
        response.headers['Cache-Control'] = 'no-store'
        with connection() as db:
            uid, v = relation(db, key)
            require_active(db, uid, v)
            result = {'revision': source_revision(db, uid, v), 'grant_revision': v['grant_revision']}
            kinds = {'plans': ['plan'], 'videos': ['media'], 'analysis': ['movement_analysis', 'workout']}
            for scope in v['scopes']:
                values = []
                for kind in kinds[scope]:
                    for r in rows(db, kind, uid):
                        p = r['payload']
                        if scope == 'plans':
                            p = {k: p[k] for k in ('name', 'days', 'status', 'source', 'created_at') if k in p}
                        if scope == 'analysis' and kind == 'workout':
                            if not p.get('ai_review'):
                                continue
                            p = {'ai_review': p['ai_review'], 'day': p.get('day'), 'source': 'ai_advice'}
                        if scope == 'videos':
                            if p.get('kind') != 'video':
                                continue
                            p = {k: p.get(k) for k in ('exercise_id', 'bytes', 'created_at')}
                        values.append({'id': r['id'], 'source_kind': kind, **p})
                result[scope] = values
            return result

    @api.get('/orders/{key}/sources/revision')
    def check_sources(key: str, response: Response):
        response.headers['Cache-Control'] = 'no-store'
        with connection() as db:
            uid, order = relation(db, key)
            require_active(db, uid, order)
            return {'revision': source_revision(db, uid, order)}

    @api.post('/orders/{key}/reviews')
    def review(key: str, body: Review, response: Response):
        response.headers['Cache-Control'] = 'no-store'
        with connection() as db:
            uid, v = relation(db, key)
            require_active(db, uid, v)
            if d.owner() != v['coach_id']:
                raise HTTPException(403, '仅接单教练可提交建议')
            if body.revision != source_revision(db, uid, v):
                raise HTTPException(409, '资料已变化，请重新查看')
            key_review = str(uuid4())
            if body.request_id:
                identity = f'{key}:{d.owner()}:{body.request_id}'
                key_review = hashlib.sha256(identity.encode()).hexdigest()[:32]
                saved = read(db, uid, 'coaching_review', key_review)
                if saved:
                    if (saved.get('privacy_invalidated') or saved.get('text') != body.text
                            or saved.get('revision') != body.revision
                            or saved.get('grant_revision') != v['grant_revision']):
                        raise HTTPException(409, '建议或授权已变化，请重新核对')
                    return {'id': key_review, **saved}
            payload = {'order_id': key, 'text': body.text, 'revision': body.revision,
                       'grant_revision': v['grant_revision'], 'created_at': d.now().isoformat(), 'author_id': d.owner()}
            db.conn.execute(d.records_table.insert().values(user_id=uid, kind='coaching_review', id=key_review, payload=payload))
            return {'id': key_review, **payload}

    @api.put('/orders/{key}/reviews/{review_id}/feedback')
    def feedback(key: str, review_id: str, body: ReviewFeedback, response: Response):
        response.headers['Cache-Control'] = 'no-store'
        with connection() as db:
            uid, order = relation(db, key)
            require_active(db, uid, order)
            if uid != d.owner():
                raise HTTPException(403, '仅学员可回应建议')
            item = read(db, uid, 'coaching_review', review_id)
            if not item or item['order_id'] != key or item['author_id'] != order['coach_id']:
                raise HTTPException(404, '建议不存在')
            if (item.get('privacy_invalidated') or item['grant_revision'] != order['grant_revision']
                    or item['revision'] != source_revision(db, uid, order)):
                raise HTTPException(409, '建议已失效，请重新核对资料')
            prior = item.get('feedback') or {}
            version = prior.get('version', 0)
            if body.version == version - 1 and prior.get('choice') == body.choice:
                return prior
            if version != body.version:
                raise HTTPException(409, '反馈已在其他设备更新，请刷新')
            if prior.get('choice') == body.choice:
                return prior
            result = {'choice': body.choice, 'version': version + 1, 'updated_at': d.now().isoformat()}
            db.write('coaching_review', review_id, {**item, 'feedback': result})
            return result

    @api.get('/orders/{key}/videos/{media_id}')
    def video(key: str, media_id: str, preview: bool = False, revision: str | None = None,
              offset: int | None = Query(default=None, ge=0)):
        from fastapi.responses import Response
        with connection() as db:
            uid, v = relation(db, key)
            require_active(db, uid, v)
            if 'videos' not in v['scopes']:
                raise HTTPException(403, '未授权视频')
            if (preview or offset is not None) and revision != source_revision(db, uid, v):
                raise HTTPException(409, '资料已变化，请刷新后重新播放')
            media = read(db, uid, 'media', media_id)
            if not media or media.get('kind') != 'video':
                raise HTTPException(404, '视频不存在')
            root = (data / 'uploads').resolve()
            path = (root / media['stored_name']).resolve()
            if path.parent != root or not path.is_file():
                raise HTTPException(404, '视频不存在')
            if offset is not None:
                length = path.stat().st_size
                if length != media.get('bytes') or offset >= length:
                    raise HTTPException(416, '视频长度或读取位置已变化')
                with path.open('rb') as stream:
                    stream.seek(offset)
                    chunk = stream.read(1024 * 1024)
                return Response(chunk, media_type='application/octet-stream', status_code=206,
                                headers={'Cache-Control': 'no-store',
                                         'Content-Range': f'bytes {offset}-{offset+len(chunk)-1}/{length}'})
            if preview and path.stat().st_size > 16 * 1024 * 1024:
                raise HTTPException(413, '视频超过应用内预览大小，请使用保存查看')
            # Read within grant lock; never hand out a reusable public file URL.
            return Response(path.read_bytes(), media_type='video/quicktime' if path.suffix == '.mov' else 'video/mp4', headers={'Cache-Control': 'no-store'})

    return api
