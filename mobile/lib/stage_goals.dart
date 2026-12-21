import 'package:flutter/material.dart';

import 'ui_components.dart';

String setupLabel(Map group) {
  final basis = switch (group['load_basis']) {
    'total' => '总重量',
    'per_hand' => '单手重量',
    'machine_display' => '器械显示重量',
    _ =>
      (group['weight_basis'] ?? '').toString().isEmpty
          ? '目录口径'
          : group['weight_basis'],
  };
  final id = group['equipment_id'];
  return '${group['name']} · ${id == null || id == "" ? "未标记器械" : id} · $basis';
}

class StageGoals extends StatelessWidget {
  const StageGoals({
    super.key,
    required this.goals,
    required this.edit,
    required this.remove,
    required this.busy,
  });
  final List goals;
  final ValueChanged<Map> edit, remove;
  final bool busy;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SectionHeading('阶段目标', icon: Icons.flag_outlined),
          if (goals.isEmpty) const Text('在下方“动作表现”中选择已有记录的动作与器械，设置一次训练内的目标。'),
          for (final g in goals) ...[
            const Divider(),
            Text(setupLabel(g), style: Theme.of(context).textTheme.titleMedium),
            Text(
              "${g['start']} 至 ${g['end']} · ${switch (g['status']) {
                'met' => '已达成',
                'expired' => '已到期',
                _ => '进行中',
              }}",
            ),
            Text(
              "每组至少 ${g['weight_kg']} kg × ${g['reps']} 次 · 目标 ${g['sets']} 组",
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: (g['best_sets'] / g['sets']).clamp(0.0, 1.0),
              semanticsLabel: '阶段目标完成进度',
            ),
            Text(
              "单次最多完成 ${g['best_sets']} 个达标组${g['best_day'] == null ? '' : ' · ${g['best_day']}'}",
            ),
            if (g['attempts'] != null)
              Text("有独立工作组且无不适的匹配训练 ${g['attempts']} 次"),
            if (g['reminder'] != null) InfoStrip(g['reminder']),
            if (g['excluded'] > 0) Text("已排除 ${g['excluded']} 次该动作有不适的记录。"),
            Wrap(
              children: [
                TextButton(
                  onPressed: busy ? null : () => edit(g),
                  child: const Text('重新设定'),
                ),
                TextButton(
                  onPressed: busy ? null : () => remove(g),
                  child: const Text('移除目标'),
                ),
              ],
            ),
          ],
        ],
      ),
    ),
  );
}

class GoalEditor extends StatefulWidget {
  const GoalEditor({super.key, required this.group});
  final Map group;
  @override
  State<GoalEditor> createState() => _GoalEditorState();
}

class _GoalEditorState extends State<GoalEditor> {
  final key = GlobalKey<FormState>();
  final values = <String, num>{};
  Widget field(String name, String label, int limit, {bool decimal = false}) =>
      TextFormField(
        initialValue:
            widget.group[name]?.toString() ?? (name == 'days' ? '28' : ''),
        decoration: InputDecoration(labelText: label),
        keyboardType: TextInputType.numberWithOptions(decimal: decimal),
        validator: (input) {
          final text = input?.trim() ?? '';
          final v = decimal ? double.tryParse(text) : int.tryParse(text);
          if (v == null || !v.isFinite || v <= 0 || v > limit) {
            return decimal ? '请输入大于 0 且不超过 $limit 的重量' : '请输入 1 至 $limit 的整数';
          }
          values[name] = v;
          return null;
        },
      );
  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('设置阶段目标'),
    content: Form(
      key: key,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(setupLabel(widget.group)),
          const Text('从今天起计算，含今天已有记录。仅统计单次训练的非辅助工作组，排除该动作有不适的训练。不会修改计划或 RM。'),
          if (widget.group['revision'] != null) const Text('确认后替换原目标，从今天重新开始。'),
          field('weight_kg', '最低重量 / kg', 500, decimal: true),
          field('reps', '每组至少完成次数', 100),
          field('sets', '单次达标组数', 20),
          field('days', '目标期限 / 天', 365),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () {
          if (key.currentState!.validate()) {
            Navigator.pop(context, {
              'series_id': widget.group['series_id'],
              'revision': widget.group['revision'],
              ...values,
            });
          }
        },
        child: const Text('确认保存目标'),
      ),
    ],
  );
}
