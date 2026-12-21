import 'package:flutter/material.dart';

import 'api_failure.dart';
import 'profile_setup.dart';
import 'request_id.dart';
import 'ui_components.dart';

const _path = '/training/guidance';

enum GuidanceArea { history, trends, plan }

class GuidanceResult {
  const GuidanceResult({this.question, this.summary, this.area});
  final String? question, summary;
  final GuidanceArea? area;
}

Future<GuidanceResult?> openGuidance(
  BuildContext context,
  FitnessRequest request, {
  bool canAsk = false,
}) => Navigator.push<GuidanceResult>(
  context,
  MaterialPageRoute(
    builder: (_) => GuidancePage(request: request, canAsk: canAsk),
  ),
);

class GuidancePrompt extends StatefulWidget {
  const GuidancePrompt({
    super.key,
    required this.request,
    required this.onResult,
  });
  final FitnessRequest request;
  final ValueChanged<GuidanceResult> onResult;
  @override
  State<GuidancePrompt> createState() => _GuidancePromptState();
}

class _GuidancePromptState extends State<GuidancePrompt> {
  Map? view;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final data = await widget.request(_path, 'GET', null);
      if (mounted) {
        setState(() => view = data as Map);
      }
    } catch (_) {
      // Optional prompt: a failed request must never block ordinary chat.
      if (mounted) {
        setState(() => view = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = view;
    if (data == null ||
        data['title'] == null ||
        data['muted'] == true ||
        data['kind'] == 'continue') {
      return const SizedBox.shrink();
    }
    return Material(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: InkWell(
        onTap: () async {
          final result = await openGuidance(
            context,
            widget.request,
            canAsk: true,
          );
          if (!mounted) return;
          if (result != null) widget.onResult(result);
          await load();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Icon(
                data['kind'] == 'pause'
                    ? Icons.health_and_safety_outlined
                    : Icons.tips_and_updates_outlined,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  "今日训练 · ${data['title']}",
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }
}

class GuidancePage extends StatefulWidget {
  const GuidancePage({super.key, required this.request, this.canAsk = false});
  final FitnessRequest request;
  final bool canAsk;
  @override
  State<GuidancePage> createState() => _GuidancePageState();
}

class _GuidancePageState extends State<GuidancePage>
    with WidgetsBindingObserver {
  Map? view;
  bool busy = false, include = false, hidden = false;
  String? error;
  String requestId = newRequestId();
  int epoch = 0;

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
        hidden = true;
        epoch++;
        view = null;
        error = null;
        include = false;
      });
    } else if (hidden && state == AppLifecycleState.resumed) {
      hidden = false;
      load();
    }
  }

  Future<void> load({String? notice}) async {
    final seq = ++epoch;
    setState(() {
      busy = true;
      error = notice;
      view = null;
    });
    try {
      final result = await widget.request(
        include ? '$_path?include_checkin=true' : _path,
        'GET',
        null,
      ) as Map;
      if (!mounted || seq != epoch) return;
      view = result;
      requestId = newRequestId();
    } catch (_) {
      if (mounted && seq == epoch) error = '暂时无法读取训练建议，请刷新后重试。';
    } finally {
      if (mounted && seq == epoch) setState(() => busy = false);
    }
  }

  String actionLabel(Map v) => switch (v['action']) {
    'repeat_week' => '保留目标，重新开始本周',
    'deload_week' => '减少组数，重新开始本周',
    _ => v['closes'] == true ? '结束本周期' : "进入第 ${v['next_week']} 周",
  };

  Future<void> submit(Map v, {bool snooze = false}) async {
    if (busy || hidden) return;
    final seq = epoch;
    if (!snooze) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(actionLabel(v)),
          content: Text(
            v['closes'] == true
                ? '确认完成当前周期？不会自动生成下一周期。'
                : '将启用预览中的目标并开始新一轮。原轮次的日历调期不继承，历史训练记录会保留。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认应用'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted || seq != epoch) return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await widget.request(
        snooze ? '$_path/snooze' : '/plans/cycle/actions',
        'POST',
        snooze
            ? {'revision': v['revision']}
            : {
                'request_id': requestId,
                'base_plan_id': v['plan_id'],
                'action': v['action'],
                'guidance_revision': v['revision'],
                'include_checkin': include,
              },
      );
      if (!mounted || seq != epoch) return;
      Navigator.pop(
        context,
        GuidanceResult(summary: snooze ? '今天已收起这条建议' : result['summary']),
      );
    } on ApiFailure catch (e) {
      if (!mounted || seq != epoch) return;
      if (e.status == 409 || e.status == 422) {
        await load(notice: e.message);
      } else {
        setState(() {
          busy = false;
          error = e.message;
        });
      }
    } catch (_) {
      if (!mounted || seq != epoch) return;
      setState(() {
        busy = false;
        error = '未能核实结果，请刷新或重试同一操作。';
      });
    }
  }

  String question(Map v) => switch (v['kind']) {
    'pause' => '训练中如果出现不适，我应该如何判断是否需要暂停或寻求专业评估？',
    'repeat' => '如果这周有训练还没完成，如何在继续本周和重新开始之间选择？',
    'goal' => '请帮我复核阶段目标是否合适，先问我目前的目标和完成情况。',
    'advance' || 'complete' => '进入下一阶段前，需要核对哪些训练表现和恢复指标？',
    'steady' => '如果同次数的负重连续持平，如何结合动作幅度、休息和余力判断是否需要调整？',
    'pending' => '如何判断训练后的调整建议是否适合我？',
    _ => '请结合我允许使用的资料，帮我判断下一次训练是否需要减少组数。',
  };

  Widget targets(String label, List days) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Divider(height: 24),
      Text(label, style: Theme.of(context).textTheme.titleMedium),
      for (final day in days) ...[
        Text(day['name'], style: const TextStyle(fontWeight: FontWeight.bold)),
        for (final e in day['exercises'])
          Text(
            "${e['name'] ?? e['exercise_id']} · ${e['sets']} 组 × ${e['reps']} 次 · ${e['weight_kg'] == null ? '重量待定' : '${e['weight_kg']} kg'} · 休息 ${e['rest_seconds']} 秒${e['target_rir'] == null ? '' : ' · RIR ${e['target_rir']}'}",
          ),
      ],
    ],
  );

  List<Widget> content(Map v) => [
    Text(v['title'], style: Theme.of(context).textTheme.headlineSmall),
    Text("${v['day']} · 第 ${v['week']} 周 · 第 ${v['attempt']} 轮"),
    const SizedBox(height: 12),
    InfoStrip(v['advice'], warning: v['kind'] == 'pause'),
    const SizedBox(height: 16),
    const SectionHeading('判断依据', icon: Icons.fact_check_outlined),
    Text("本轮达标 ${v['completed']}/${v['total']} 天 · 近 7 天独立工作组 ${v['sets']} 组"),
    if (v['change'] != null)
      Text(
        "较前 7 天变化 ${v['change']['working_sets']} 组、${v['change']['reps']} 次",
      ),
    for (final reason in v['reasons']) Text('• $reason'),
    SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('本次参考今日恢复反馈'),
      subtitle: Text(
        include
            ? (v['checkin_used'] == true ? '已参考今天的反馈，未发送给模型。' : '没有可用的今日反馈。')
            : '仅用于本页判断，不改变健康数据授权。',
      ),
      value: include,
      onChanged: busy
          ? null
          : (value) {
              include = value;
              load();
            },
    ),
    if (v['action'] != null) ...[
      if (v['closes'] != true) ...[
        targets('当前目标', v['before']),
        targets('确认后目标', v['after']),
      ],
      const SizedBox(height: 12),
      FilledButton(
        onPressed: busy ? null : () => submit(v),
        child: Text(actionLabel(v)),
      ),
    ],
    if ([
      'pending',
      'goal',
      'steady',
      'complete',
      'repeat',
      'pause',
    ].contains(v['kind']))
      OutlinedButton(
        onPressed: busy
            ? null
            : () => Navigator.pop(
                context,
                GuidanceResult(
                  area: switch (v['kind']) {
                    'pending' || 'pause' => GuidanceArea.history,
                    'goal' || 'steady' => GuidanceArea.trends,
                    _ => GuidanceArea.plan,
                  },
                ),
              ),
        child: Text(switch (v['kind']) {
          'pending' || 'pause' => '查看训练记录与复盘',
          'goal' || 'steady' => '查看动作表现与阶段目标',
          _ => '查看训练计划',
        }),
      ),
    if (widget.canAsk)
      OutlinedButton.icon(
        onPressed: busy
            ? null
            : () =>
                  Navigator.pop(context, GuidanceResult(question: question(v))),
        icon: const Icon(Icons.edit_outlined),
        label: const Text('起草给私教的问题'),
      ),
    if (!include &&
        v['kind'] != 'pause' &&
        v['kind'] != 'continue' &&
        v['muted'] != true)
      TextButton(
        onPressed: busy ? null : () => submit(v, snooze: true),
        child: const Text('今天收起这条建议'),
      ),
    const Text('按已确认记录与周期规则生成。建议不会自动更改计划。缺少记录不代表未训练。'),
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('今日训练建议'),
      actions: [
        IconButton(
          onPressed: busy || hidden ? null : () => load(),
          tooltip: '刷新建议',
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: ListView(
      padding: readingInsets(context),
      children: [
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!),
        if (view != null && view!.isEmpty) const Text('请先启用训练计划。'),
        if (view != null && view!.isNotEmpty) ...content(view!),
      ],
    ),
  );
}
