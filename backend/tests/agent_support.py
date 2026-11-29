import json

def tool_message(name, args, key='call-1'):
    return {'model': 'test-tools', 'message': {'role': 'assistant', 'content': None, 'tool_calls': [
        {'id': key, 'type': 'function', 'function': {'name': name, 'arguments': json.dumps(args)}}]},
        'usage': {'total_tokens': 20}, 'latency_ms': 1}


def final_message(reply='请核对草稿后确认。', citations=None, updates=None):
    return {'model': 'test-tools', 'message': {'role': 'assistant', 'content': json.dumps({
        'reply': reply, 'profile_updates': updates or [], 'citations': citations or []})}, 'usage': {'total_tokens': 20}}
