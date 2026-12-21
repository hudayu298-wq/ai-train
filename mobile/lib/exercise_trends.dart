import 'package:flutter/material.dart';

import 'ui_components.dart';
import 'stage_goals.dart';

class ExerciseTrends extends StatefulWidget {
  const ExerciseTrends({
    super.key,
    required this.groups,
    this.onGoal,
    this.goals = const [],
  });
  final ValueChanged<Map>? onGoal;
  final List goals;
  final List groups;
  @override
  State<ExerciseTrends> createState() => _ExerciseTrendsState();
}

class _ExerciseTrendsState extends State<ExerciseTrends> {
  int index = 0;
  String metric = 'volume';

  static const labels = {
    'volume': '训练量',
    'top_weight': '最高组重量',
    'reps': '总次数',
    'max_rpe': '最高 RPE',
  };
  static const units = {
    'volume': ' kg·次',
    'top_weight': ' kg',
    'reps': ' 次',
    'max_rpe': '',
  };

  @override
  void didUpdateWidget(ExerciseTrends oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.groups != widget.groups) {
      final id = oldWidget.groups.isEmpty
          ? null
          : oldWidget.groups[index]['series_id'];
      final next = widget.groups.indexWhere((g) => g['series_id'] == id);
      index = next < 0 ? 0 : next;
    }
  }

  String signed(num n) => '${n > 0 ? "+" : ""}$n';

  @override
  Widget build(BuildContext context) {
    if (widget.groups.isEmpty) return const Text('暂无可展示的动作记录。');
    final group = widget.groups[index];
    final goal = widget.goals
        .where((g) => g['series_id'] == group['series_id'])
        .firstOrNull;
    final points = group['points'] as List;
    final maximum = points
        .map((p) => p[metric])
        .whereType<num>()
        .fold<num>(0, (a, b) => a > b ? a : b);
    final change = group['comparison'];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SectionHeading('动作表现', icon: Icons.insights),
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              key: ObjectKey(widget.groups),
              isExpanded: true,
              initialValue: index,
              decoration: const InputDecoration(labelText: '动作与器械'),
              items: [
                for (var i = 0; i < widget.groups.length; i++)
                  DropdownMenuItem(
                    value: i,
                    child: Text(
                      setupLabel(widget.groups[i]),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (i) {
                if (i != null) setState(() => index = i);
              },
            ),
            const SizedBox(height: 8),
            Text(setupLabel(group)),
            if (group['series_id'] != null)
              OutlinedButton.icon(
                onPressed: widget.onGoal == null
                    ? null
                    : () => widget.onGoal!(goal ?? group),
                icon: const Icon(Icons.flag_outlined),
                label: Text(goal == null ? '设置阶段目标' : '重新设定阶段目标'),
              ),
            if (group['performance'] is Map)
              PerformanceSummary(
                key: ValueKey(group['series_id']),
                group: group,
              ),
            Text(
              '范围内 ${group['sessions']} 次记录 · ${group['discomfort_sessions']} 次记录有不适',
            ),
            if (change != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  "${change['through']} 对比 ${change['from']}\n"
                  "工作组 ${signed(change['sets'])} · 次数 ${signed(change['reps'])} · 训练量 ${signed(change['volume'])} kg·次 · 最高 RPE ${signed(change['max_rpe'])}",
                ),
              )
            else
              const Text('暂无两个不同日期可比较的独立工作组。'),
            Wrap(
              spacing: 6,
              children: [
                for (final entry in labels.entries)
                  ChoiceChip(
                    label: Text(entry.value),
                    selected: metric == entry.key,
                    onSelected: (_) => setState(() => metric = entry.key),
                  ),
              ],
            ),
            const Text(
              '最近 12 次记录，仅统计非辅助工作组。训练量按所填重量乘次数求和。器械未标记时请自行核对，不能据此推断力量变化。',
            ),
            for (final p in points)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(
                  "${p['day']} · ${p['sets'] == 0 ? '无独立工作组' : "${p[metric]}${units[metric]}"}${p['discomfort'] == true ? ' · 有不适' : ''}",
                ),
                subtitle: p['sets'] == 0
                    ? null
                    : LinearProgressIndicator(
                        value: maximum > 0 ? p[metric] / maximum : 0.0,
                        semanticsLabel: "${p['day']} ${labels[metric]}",
                      ),
                children: [
                  Text(
                    "非辅助工作组 ${p['sets']} 组 · ${p['reps']} 次\n热身 ${p['warmups']} 组 · 辅助 ${p['assisted']} 组",
                  ),
                  if (p['sets'] > 0)
                    Text(
                      "最高组 ${p['top_weight']} kg × ${p['top_reps']} 次 · 最高 RPE ${p['max_rpe']}",
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class PerformanceSummary extends StatelessWidget {
  const PerformanceSummary({super.key, required this.group});
  final Map group;
  String delta(num value) => "${value > 0 ? '+' : ''}$value kg";
  @override
  Widget build(BuildContext context) {
    final p = group['performance'];
    final cycles = group['cycles'] as List? ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(p['hint'], style: Theme.of(context).textTheme.titleMedium),
        if (p['delta_kg'] != null)
          Text("最近两次 ${p['reps']} 次组 · 负重变化 ${delta(p['delta_kg'])}"),
        if (p['matches'].isNotEmpty || cycles.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('同次数记录与周期对比'),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (p['matches'].isNotEmpty)
                Text("每组 ${p['reps']} 次 · 各日最近一次训练的最高匹配重量"),
              for (final m in p['matches'])
                Text("${m['day']} · ${m['weight_kg']} kg · RPE ${m['rpe']}"),
              if (cycles.isNotEmpty) ...[
                const Divider(),
                const Text('所选范围内的关联周期 · 仅统计非辅助工作组'),
                for (final c in cycles.take(6))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text("${c['from']} 至 ${c['through']} · ${c['days']} 天"),
                        Text(
                          "${c['sets']} 组 · ${c['reps']} 次 · 不适记录 ${c['discomfort']} 次",
                        ),
                        if (c['top_weight'] != null)
                          Text(
                            "最高组 ${c['top_weight']} kg × ${c['top_reps']} 次",
                          ),
                        if (c['delta_kg'] != null)
                          Text(
                            "上一周期同次数最高 ${c['prior_weight']} kg · 变化 ${delta(c['delta_kg'])}",
                          ),
                      ],
                    ),
                  ),
                if (cycles.length > 6) const Text('仅展示最近 6 个周期。'),
              ],
            ],
          ),
      ],
    );
  }
}
