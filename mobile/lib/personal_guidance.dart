import 'package:flutter/material.dart';

class PersonalGuidance extends StatelessWidget {
  const PersonalGuidance({
    super.key,
    required this.data,
    required this.onChoice,
  });
  final Map data;
  final ValueChanged<String>? onChoice;

  static const votes = {'adopted': '已采纳', 'skipped': '暂不采纳', 'fast': '进度太快'};
  static const styles = {'brief': '简洁', 'standard': '常规', 'explain': '详细'};

  Widget choices(Map<String, String> labels, String? selected) => Wrap(
    spacing: 8,
    children: [
      for (final e in labels.entries)
        ChoiceChip(
          label: Text(e.value),
          selected: e.key == selected,
          onSelected: onChoice == null
              ? null
              : (value) {
                  if (value) onChoice!(e.key);
                },
        ),
    ],
  );

  Widget window(String title, Map w) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Text(
      "$title · ${w['from']} 至 ${w['through']}\n"
      "${w['sessions'] == 0 ? '没有整场训练记录' : "${w['days']} 天 · ${w['sets']} 个独立工作组 · 疲劳或恢复不足 ${w['fatigue']} 次 · 不适 ${w['pain']} 次"}",
    ),
  );

  @override
  Widget build(BuildContext context) {
    final counts = data['counts'];
    final review = data['evaluation'];
    final style = data['style'];
    final heading = Theme.of(context).textTheme.titleMedium;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 28),
        Text('今天的建议合适吗？', style: heading),
        const Text('每天保留最后一次反馈，不会执行计划或写入训练记录。'),
        if (data['has_today'] && data['today_vote'] == null)
          const Text('今天已有其他版本的反馈，重新选择会覆盖。'),
        choices(votes, data['today_vote']),
        if (data['has_today'])
          TextButton(
            onPressed: onChoice == null ? null : () => onChoice!('undo'),
            child: const Text('撤销今日反馈'),
          ),
        Text(
          "近 28 天 · 采纳 ${counts['adopted']} 天 · 暂不采纳 ${counts['skipped']} 天 · 进度太快 ${counts['fast']} 天",
        ),
        if (data['offer']) ...[
          const SizedBox(height: 10),
          const Text('近 28 天至少两天反馈进度太快。可将进阶前所需的达标训练日从 2 天调到 3 天，其他限制保持不变。'),
          OutlinedButton(
            onPressed: onChoice == null ? null : () => onChoice!('tighten'),
            child: const Text('核对进阶设置'),
          ),
        ],
        const SizedBox(height: 12),
        Text('下阶段建议', style: heading),
        Text(review['advice']),
        ExpansionTile(
          key: ValueKey(style),
          tilePadding: EdgeInsets.zero,
          initiallyExpanded: style == 'explain',
          title: const Text('对照最近两个 28 天'),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            window('最近', review['current']),
            window('此前', review['previous']),
            const SizedBox(height: 10),
            const Text('同动作、同器械标识与重量口径，比较同次数的独立工作组。器械未标识时请自行核对。'),
            for (final m in review['matches'])
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  "${m['name']} · ${m['equipment_id'] == '' ? '器械未标识' : m['equipment_id']} · ${m['reps']} 次\n"
                  "${m['previous_day']}   ${m['previous_kg']} kg · RPE ${m['previous_rpe']}\n"
                  "${m['day']}   ${m['weight_kg']} kg · RPE ${m['rpe']}"
                  "${m['pain'] ? '\n有不适记录，先核对恢复，不据此加重。' : ''}",
                ),
              ),
          ],
        ),
        Text('建议表达偏好', style: heading),
        choices(styles, style),
        const Text('用于建议页和手动起草的问题。反馈统计不会发给模型。'),
        if (data['has_history'])
          TextButton(
            onPressed: onChoice == null ? null : () => onChoice!('clear'),
            child: const Text('清空全部建议反馈'),
          ),
      ],
    );
  }
}
