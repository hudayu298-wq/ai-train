"""Local, synthetic recall smoke test. No user database or external model requests."""
import argparse
import json
import os
from pathlib import Path

from scripts.cloud_workspace import STATE, environment


CASES = (
    ('平板杠铃卧推', '平板杠铃卧推上次推了几次'),
    ('杠铃深蹲', '深蹲记录里感觉吃力吗'),
    ('罗马尼亚硬拉', '罗马尼亚硬拉最近的重量'),
    ('坐姿划船', '坐着划船拉了多少次'),
    ('哑铃肩推', '哑铃肩推做了几组'),
    ('高位下拉', '高位下拉用多重'),
    ('引体向上', '引体向上的次数有变化吗'),
    ('杠铃弯举', '上回杠铃弯举练得如何'),
)
UNRELATED = ('最近天气怎么样', '一碗粥有多少热量', '帮我安排出差酒店')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--models', type=Path, default=STATE / 'models')
    args = parser.parse_args()
    os.environ.update(environment(test=True), KNOWLEDGE_MODEL_DIR=str(args.models.resolve()))
    os.environ['KNOWLEDGE_RETRIEVAL_MODE'] = 'hybrid'
    from backend import memory
    from backend.services import retrieval_inference as neural

    rows = []
    for i, (name, _) in enumerate(CASES):
        exercise = {
            'exercise_id': str(i), 'name': name, 'weight_basis': '总重', 'load_basis': 'catalog',
            'equipment_id': '', 'sets': [
                {'weight_kg': 30, 'reps': 8, 'rpe': 7, 'pain': False, 'set_type': 'working', 'assisted': False}
                for _ in range(3)],
        }
        rows.append(memory.item(str(i), 'long', 'training', 'session', '已确认训练',
                                {'exercises': [exercise]}, start='2026-11-10'))
    names = {memory.digest(row): name for row, (name, _) in zip(rows, CASES, strict=True)}
    results = []
    for expected, query in (*CASES, *((None, q) for q in UNRELATED)):
        status, hits, _ = memory.related_memories(query, rows, {}, min_score=0.60)
        if status != 'local':
            raise SystemExit(f'Local encoder required, observed {status}')
        terms = memory.movement_terms(query)
        scoped = [row for row in rows if not terms or memory.matches_movement(
            row['value']['exercises'][0]['name'], terms)]
        ordered = memory.order_context(scoped, query, None, terms, 'chat', None)
        results.append({'query': query, 'expected': expected, 'semantic_only': [names[k] for k in hits[:2]],
                        'top_two': [names[memory.digest(row)] for row in ordered[:2]]})
    print(json.dumps({
        'model': neural.model_hash(), 'threshold_exclusive': 0.60,
        'top_one_correct': sum(r['top_two'][:1] == [r['expected']] for r in results if r['expected']),
        'semantic_only_correct': sum(r['semantic_only'][:1] == [r['expected']] for r in results if r['expected']),
        'irrelevant_in_top_two': sum(name != r['expected'] for r in results for name in r['top_two']),
        'supported': len(CASES), 'unrelated': len(UNRELATED),
        'false_hits_on_unrelated': sum(bool(r['top_two']) for r in results if not r['expected']),
        'cases': results,
    }, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
