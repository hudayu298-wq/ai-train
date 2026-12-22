"""Bind a narrow continuation to the last explicit exercise, never to model text."""
from datetime import datetime, timedelta
import re

from .entity_mentions import mentions

_CONTINUATION = re.compile(
    r'(?:那|那么|这个动作|它)?(?:我)?(?:下次|下周|下一次|接下来)?(?:训练)?'
    r'(?:怎么练|怎么调整|怎么安排|练几组|做几组|做几次|用多重|该怎么练|'
    r'(?:能不能|能|可以|要不要|该不该)?加重|要减量|需要减量|怎么进阶)(?:吗|呢)?[？?。！!]*'
)


def continuation(message):
    return bool(_CONTINUATION.fullmatch(re.sub(r'[\s，,]', '', message)))


def previous_exercise(turns, catalog, now, access, blocked, movements):
    """Newest first, stop at every boundary, including an inaccessible turn."""
    for turn in turns[:3]:
        if (turn['id'] in blocked or turn.get('privacy_invalidated') or turn.get('context_access') != access
                or any(entry.get('from_seq', 0) <= turn['seq'] <= entry.get('through_seq', -1)
                       for entry in blocked.values())):
            return None
        try:
            age = now - datetime.fromisoformat(turn['created_at'])
        except (KeyError, TypeError, ValueError):
            return None
        if not timedelta() <= age <= timedelta(minutes=30):
            return None
        route = turn.get('routing')
        if route and 'training' not in route.get('domains', ()):
            return None
        text = turn['user_message']
        if continuation(text):
            continue
        matches = mentions(text, catalog)
        terms = movements(text)
        if not matches and len(terms) == 1:
            movement, *modifiers = terms[0]
            return {'name': ''.join(modifiers) + movement}, text
        if len(matches) != 1 or len(terms) > 1:
            return None
        if terms and terms[0][0] not in matches[0]['name']:
            return None
        return matches[0], text
    return None
