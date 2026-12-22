import 'package:flutter/material.dart';

import 'knowledge_page.dart';
import 'profile_setup.dart';
import 'ui_components.dart';

class TrainingDecisions extends StatefulWidget {
  const TrainingDecisions({
    super.key,
    required this.request,
    required this.canAsk,
  });
  final FitnessRequest request;
  final bool canAsk;

  @override
  State<TrainingDecisions> createState() => _TrainingDecisionsState();
}

class _TrainingDecisionsState extends State<TrainingDecisions>
    with WidgetsBindingObserver {
  List<Map>? items;
  bool failed = false, hidden = false;
  int revision = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      setState(() {
        revision++;
        hidden = true;
        items = null;
      });
    } else if (hidden && state == AppLifecycleState.resumed) {
      hidden = false;
      load();
    }
  }

  Future<void> load() async {
    final seq = ++revision;
    setState(() {
      items = null;
      failed = false;
    });
    try {
      final data = await widget.request('/training/decisions', 'GET', null);
      if (!mounted || seq != revision) return;
      setState(() => items = List<Map>.from(data['items']));
    } catch (_) {
      if (mounted && seq == revision) setState(() => failed = true);
    }
  }

  Widget report(Map row) {
    final points = row['endpoints'] as List;
    final review = row['review'] as Map?;
    final goal = review?['goal'] as Map?;
    final guide = row['guide'] as Map?;
    final delta = row['delta_kg'] as num?;
    final basis = switch (row['load_basis']) {
      'per_hand' => '单手重量',
      'machine_display' => '器械显示重量',
      'total' => '总重量',
      _ => row['weight_basis'] ?? '',
    };
    return Card(
      child: ExpansionTile(
        title: Text(row['name']),
        initiallyExpanded: items!.length == 1,
        subtitle: Text(row['coaching_hint']),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        expandedAlignment: Alignment.centerLeft,
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (row['pain_day'] != null)
            InfoStrip("${row['pain_day']} 记录过不适（含其他器械）", warning: true),
          Text("最近训练 ${row['latest_day']} · $basis"),
          Text(
            "器械标识：${row['equipment_id'] == '' ? '未记录，请确认是否一致' : row['equipment_id']}",
          ),
          for (final point in points)
            Text(
              "${point['day']}  ${point['weight_kg']} kg × ${point['reps']} 次 · RPE ${point['rpe']}",
            ),
          if (delta != null)
            Text(
              "相隔 ${row['span_days']} 天 · 负重变化 ${delta > 0 ? '+' : ''}$delta kg",
            ),
          if (review != null) ...[
            const Divider(),
            Text('同器械与口径的训练习惯', style: Theme.of(context).textTheme.titleSmall),
            Text(
              "覆盖 ${review['weeks']} 个自然周 · ${review['days']} 天 · 独立工作组 ${review['sets']} 组",
            ),
            if (review['usual_gap'] != null)
              Text(
                "通常间隔 ${review['usual_gap']} 天，距上次独立工作组 ${review['days_since']} 天",
              ),
            if (goal != null) ...[
              Text(
                "阶段目标 · ${goal['weight_kg']} kg × ${goal['reps']} 次 × ${goal['sets']} 组",
              ),
              Text("单次最多达标 ${goal['best_sets']} 组 · 截止 ${goal['end']}"),
            ],
            const SizedBox(height: 8),
            InfoStrip(review['next_step']),
          ],
          const Divider(),
          if (guide != null) ...[
            Text(guide['title'], style: Theme.of(context).textTheme.titleSmall),
            for (final cue in guide['setup']) Text('• $cue'),
            for (final limit in guide['limitations']) Text(limit),
            Text(
              guide['citation_id'],
              style: Theme.of(context).textTheme.bodySmall,
            ),
            TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => KnowledgePage(
                    request: widget.request,
                    exerciseId: row['exercise_id'],
                    exerciseName: row['name'],
                  ),
                ),
              ),
              child: const Text('查看动作依据'),
            ),
          ] else
            const Text('暂无该动作的可用知识卡。'),
          if (widget.canAsk)
            OutlinedButton.icon(
              icon: const Icon(Icons.edit_outlined),
              label: const Text('起草训练追问'),
              onPressed: () => Navigator.pop(
                context,
                "近12周${row['name']}表现如何，下次训练怎么练？请结合记录说明依据和需要确认的地方。",
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('近 12 周动作复盘'),
      actions: [
        IconButton(
          onPressed: hidden || (items == null && !failed) ? null : load,
          tooltip: '刷新复盘',
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: ListView.builder(
      padding: readingInsets(context),
      itemCount: 1 + (items?.length ?? 0),
      itemBuilder: (_, index) {
        if (index > 0) return report(items![index - 1]);
        if (failed) {
          return TextButton(onPressed: load, child: const Text('读取失败，点击重试'));
        }
        if (items == null) return const LinearProgressIndicator();
        if (items!.isEmpty) {
          return const InfoStrip('近 12 周暂无可用记录。完成训练后，记下重量、次数和用力程度。');
        }
        return const InfoStrip(
          '以最近一次最重的独立工作组为准，对照同器械标识、同重量口径、同次数的最早记录。仅供复盘，不会修改计划或 RM。',
        );
      },
    ),
  );
}
