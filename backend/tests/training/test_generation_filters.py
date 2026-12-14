from backend.plan_candidates import GenerationFilters


def test_generation_filters_handle_multi_equipment_and_missing_metadata():
    filters = GenerationFilters(excluded_equipment=['杠铃'], excluded_regions=['肩'],
                                max_difficulty='intermediate')
    item = {'equipment': '哑铃', 'body_regions': ['腿'], 'difficulty': 'beginner'}
    assert filters.allows(item)
    assert not filters.allows({**item, 'equipment': '深蹲架 / 杠铃'})
    assert not filters.allows({**item, 'body_regions': ['腿', '肩']})
    assert not filters.allows({**item, 'body_regions': []})
    assert not filters.allows({**item, 'difficulty': 'advanced'})
    assert not filters.allows({**item, 'difficulty': None})
