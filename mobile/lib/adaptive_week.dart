import 'package:flutter/material.dart';

String _target(Map v) =>
    "${v['weight_kg']} kg × ${v['reps']} 次 × ${v['sets']} 组";

class AdaptiveWeek extends StatelessWidget {
  const AdaptiveWeek({
    super.key,
    required this.data,
    required this.selected,
    required this.onChanged,
  });
  final Map data;
  final bool selected;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Divider(height: 24),
      Text('可选的下周调整', style: Theme.of(context).textTheme.titleMedium),
      for (final change in data['changes']) ...[
        const SizedBox(height: 10),
        Text(
          "${change['day']} · ${change['name']}",
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        Text("${_target(change['before'])} → ${_target(change['after'])}"),
        Text(change['reason']),
        Text("达标日期 · ${(change['evidence']['days'] as List).join('、')}"),
        Text(
          "最高 RPE ${change['evidence']['peak_rpe']} · ${change['evidence']['equipment_id'] == '' ? '器械未标记，请核对是否一致' : change['evidence']['equipment_id']}",
        ),
      ],
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('采用逐动作调整'),
        subtitle: Text(selected ? '确认后才会应用下方目标。' : '当前保留原定下周目标。'),
        value: selected,
        onChanged: onChanged,
      ),
    ],
  );
}

class AdaptiveOutcomes extends StatelessWidget {
  const AdaptiveOutcomes({super.key, required this.entries});
  final List entries;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: const Text('历次调整效果'),
    children: [
      const Text('仅对照关联到调整后版本的训练。按日期计数，不适和高用力优先单列。缺少记录不代表未训练。'),
      for (final entry in entries)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            "${entry['started']} · ${entry['day']} · ${entry['name']}",
          ),
          subtitle: Text(
            [
              _target(entry['after']),
              if (entry['days'] == 0)
                '等待可对照的训练记录'
              else
                "记录 ${entry['days']} 天 · 达标 ${entry['met']} 天 · 疲劳或高用力 ${entry['fatigue']} 天 · 不适 ${entry['pain']} 天",
              if (entry['pain'] > 0)
                '先复核不适，暂停诱发症状的动作。'
              else if (entry['fatigue'] > 0)
                '复核余力与休息，暂不追赶目标。',
            ].join('\n'),
          ),
        ),
    ],
  );
}
