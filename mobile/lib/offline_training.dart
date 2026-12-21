import 'package:flutter/material.dart';

/// Only the fields needed to run sets or review prior performance.
Map<String, dynamic> trainingSnapshot(Map? plan, List history, DateTime now) {
  Map<String, dynamic> select(Map data, List<String> keys) => {
    for (final key in keys)
      if (data.containsKey(key)) key: data[key],
  };
  return {
    'saved': now.millisecondsSinceEpoch,
    'days': [
      for (final day in plan?['days'] ?? [])
        {
          'name': day['name'],
          'execution_groups': day['execution_groups'] ?? [],
          'exercises': [
            for (final row in day['exercises'])
              select(row, [
                'exercise_id',
                'sets',
                'weight_kg',
                'reps',
                'target_rir',
                'rest_seconds',
              ]),
          ],
        },
    ],
    'history': [
      for (final record in history.take(10))
        {
          'day': record['day'],
          'exercises': [
            for (final row in record['exercises'])
              {
                ...select(row, [
                  'exercise_id',
                  'name',
                  'weight_basis',
                  'load_basis',
                ]),
                'sets': [
                  for (final set in row['sets'])
                    select(set, [
                      'weight_kg',
                      'reps',
                      'rpe',
                      'set_type',
                      'assisted',
                      'pain',
                    ]),
                ],
              },
          ],
        },
    ],
  };
}

class OfflineTraining extends StatelessWidget {
  const OfflineTraining({
    super.key,
    required this.data,
    required this.catalog,
    required this.onUse,
  });
  final Map data;
  final Map<String, Map<String, dynamic>> catalog;
  final ValueChanged<Map>? onUse;

  @override
  Widget build(BuildContext context) {
    final saved = DateTime.fromMillisecondsSinceEpoch(data['saved']);
    final history = data['history'] as List;
    final days = data['days'] as List;
    String name(Map row) =>
        catalog[row['exercise_id']]?['name'] ??
        row['name'] ??
        row['exercise_id'];
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const Text('离线计划与历史'),
      subtitle: Text(
        '${saved.toString().substring(0, 16)} 保存 · ${days.length} 个训练日 · ${history.length} 次记录',
      ),
      children: [
        const Text('仅供参考，可能与云端不同。套用前请清空当前动作。目标不会写入实绩，也不会自动完成计划。'),
        for (final day in days)
          ExpansionTile(
            title: Text(day['name']),
            children: [
              for (final row in day['exercises'])
                ListTile(
                  title: Text(name(row)),
                  subtitle: Text(
                    "${row['sets']} 组 × ${row['reps']} 次 · ${row['weight_kg'] == null ? '重量待确认' : "${row['weight_kg']} kg"}",
                  ),
                ),
              TextButton(
                onPressed: onUse == null ? null : () => onUse!(day),
                child: const Text('按此训练日开练'),
              ),
            ],
          ),
        for (final record in history)
          ExpansionTile(
            title: Text(
              "${record['day']} · ${(record['exercises'] as List).map((row) => name(row)).join('、')}",
            ),
            children: [
              for (final row in record['exercises'])
                ListTile(
                  title: Text(name(row)),
                  subtitle: Text(
                    [
                      if (row['load_basis'] != null &&
                          row['load_basis'] != 'catalog')
                        const {
                              'per_hand': '单手',
                              'total': '总重',
                              'machine_display': '器械读数',
                            }[row['load_basis']] ??
                            '口径待核实'
                      else if (row['weight_basis'] != null)
                        row['weight_basis'],
                      for (final s in row['sets'])
                        "${s['set_type'] == 'warmup' ? '热身 · ' : ''}${s['weight_kg']} kg × ${s['reps']} 次 · RPE ${s['rpe']}${s['assisted'] == true ? ' · 辅助' : ''}${s['pain'] == true ? ' · 不适' : ''}",
                    ].join('\n'),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}
