import 'package:flutter/material.dart';

import 'ui_components.dart';

class LoadOverview extends StatefulWidget {
  const LoadOverview({super.key, required this.load});
  final Map load;
  @override
  State<LoadOverview> createState() => _LoadOverviewState();
}

class _LoadOverviewState extends State<LoadOverview> {
  static const labels = {
    'working_sets': '工作组',
    'reps': '总次数',
    'high_effort': '高用力组',
    'training_days': '训练天数',
  };
  String metric = 'working_sets';

  @override
  Widget build(BuildContext context) {
    final weeks = widget.load['weeks'] as List;
    final maximum = weeks.fold<int>(1, (n, w) => w[metric] > n ? w[metric] : n);
    final delta = widget.load['change']?[metric];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SectionHeading('近期训练负荷', icon: Icons.date_range),
            const Text('固定显示截至今天的四个 7 天时段。只统计正式训练的非辅助工作组，高用力指 RPE 达到 9 或以上。'),
            Wrap(
              spacing: 6,
              children: [
                for (final e in labels.entries)
                  ChoiceChip(
                    label: Text(e.value),
                    selected: metric == e.key,
                    onSelected: (_) => setState(() => metric = e.key),
                  ),
              ],
            ),
            if (delta != null)
              Text(
                '近 7 天比前 7 天 · ${labels[metric]} ${delta > 0 ? "+" : ""}$delta',
              )
            else if (metric != 'training_days')
              const Text('最近两个时段缺少可比较的工作组。'),
            for (final w in weeks)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text("${w['from']} 至 ${w['through']}"),
                subtitle: w['sessions'] == 0
                    ? const Text('无训练记录')
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${labels[metric]} ${w[metric]}'),
                          LinearProgressIndicator(
                            value: w[metric] / maximum,
                            semanticsLabel: labels[metric],
                          ),
                        ],
                      ),
                children: [
                  Text(
                    "训练 ${w['training_days']} 天 · ${w['sessions']} 次 · 辅助工作组 ${w['assisted']} 组\n有不适 ${w['discomfort_sessions']} 次 · 恢复不足或因疲劳结束 ${w['poor_sessions']} 次",
                  ),
                ],
              ),
            const Text('无记录不表示未训练。不同动作和负重下的组数不能直接说明疲劳程度。'),
          ],
        ),
      ),
    );
  }
}

/// Short-lived dialog. No check-in or generated guidance goes into a draft.
class PreparationDialog extends StatefulWidget {
  const PreparationDialog({
    super.key,
    required this.fetch,
    required this.canTrim,
    required this.day,
  });
  final Future<Map> Function(bool) fetch;
  final bool Function(List) canTrim;
  final String day;

  @override
  State<PreparationDialog> createState() => _PreparationDialogState();
}

class _PreparationDialogState extends State<PreparationDialog> {
  Map? report;
  String? error;
  bool checkin = false;
  int sequence = 0;

  @override
  void initState() {
    super.initState();
    load(false);
  }

  Future<void> load(bool value) async {
    final token = ++sequence;
    setState(() {
      checkin = value;
      report = null;
      error = null;
    });
    try {
      final response = await widget.fetch(value);
      if (!mounted || token != sequence) return;
      if (response['day'] != widget.day) throw Exception('仅可为今天的训练调整目标');
      setState(() => report = response);
    } catch (e) {
      if (mounted && token == sequence) {
        setState(() => error = '无法读取自查信息，请稍后重试。$e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = report;
    final recent = data?['load']['weeks'][0];
    int total(String key) =>
        (data!['targets'] as List).fold<int>(0, (v, t) => v + (t[key] as int));
    final canApply =
        data != null &&
        data['can_reduce'] == true &&
        widget.canTrim(data['targets']);
    return AlertDialog(
      scrollable: true,
      title: const Text('开练前自查'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: checkin,
            onChanged: load,
            title: const Text('本次参考今日恢复反馈'),
            subtitle: const Text('可选，仅供此次自查，不把健康反馈写入训练草稿或发送给 AI。'),
          ),
          if (error != null) ...[
            Text(error!),
            TextButton(
              onPressed: () => load(checkin),
              child: const Text('重试自查'),
            ),
          ] else if (data == null)
            const LinearProgressIndicator()
          else ...[
            if (checkin && data['checkin_used'] != true)
              const Text('没有可用的今日恢复反馈，仅参考训练记录和本次自评。'),
            Text(
              recent['sessions'] == 0
                  ? '近 7 天没有同动作训练记录。'
                  : "近 7 天 · 本训练日所含动作累计 ${recent['working_sets']} 个非辅助工作组，其中 ${recent['high_effort']} 组 RPE ≥ 9。",
            ),
            const SizedBox(height: 12),
            for (final reason in data['reasons']) Text('• $reason'),
            Text(switch (data['advice']) {
              'review' => '先检查不适情况，暂不提供减量快捷方案。',
              'reduce' => '可考虑减少本次工作组，或先休息再决定。',
              'check' => '请先检查恢复情况，再决定是否训练。',
              _ => '请根据热身和当下感受决定是否继续。',
            }),
            if (data['can_reduce'] == true) ...[
              const Divider(),
              Text(
                '可选方案 · 仅本次减量',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              Text("本次计划工作组 ${total('before')} → ${total('after')} 组"),
              if (recent['working_sets'] is int)
                Text(
                  "若全部独立完成，近 7 天同动作工作组合计预计为 ${recent['working_sets'] + total('after')} 组。",
                ),
              for (final t in data['targets'])
                Text(
                  "${t['name']} · ${t['before']} → ${t['after']} 组 · ${t['reps']} 次"
                  "${t['weight_kg'] == null ? '' : ' · ${t['weight_kg']} kg'}",
                ),
              const Text('每个动作少 1 组，至少保留 1 组。重量、次数和休息目标不变。不推进原周期，不修改长期计划。'),
              if (!canApply) const Text('草稿与原目标不同或包含实际数据，已保留草稿。请手动核对组次。'),
            ] else if (data['advice'] != 'review')
              const Text('每个动作已仅有 1 组。'),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('返回核对'),
        ),
        if (canApply)
          FilledButton(
            onPressed: () => Navigator.pop(context, {
              'reduction_revision': data['revision'],
              'use_checkin': checkin,
            }),
            child: const Text('确认本次减量并开练'),
          ),
      ],
    );
  }
}
