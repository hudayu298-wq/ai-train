import 'package:flutter/material.dart';

import 'adaptive_week.dart';
import 'api_failure.dart';
import 'coach_resources.dart';
import 'profile_setup.dart';
import 'personal_guidance.dart';
import 'request_id.dart';
import 'training_decisions.dart';
import 'training_calendar.dart';
import 'training_reports.dart';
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
  bool failed = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      if (failed) setState(() => failed = false);
      final data = await widget.request('$_path?compact=true', 'GET', null);
      if (mounted) {
        setState(() => view = data as Map);
      }
    } catch (_) {
      // Optional prompt: a failed request must never block ordinary chat.
      if (mounted) {
        setState(() {
          view = null;
          failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = view;
    if (failed) {
      return TextButton.icon(
        onPressed: load,
        icon: const Icon(Icons.refresh, size: 18),
        label: const Text('今日建议加载失败，点击重试'),
      );
    }
    if (data == null || data['title'] == null || data['muted'] == true) {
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
              if (data['total'] is int &&
                  data['total'] > 0 &&
                  data['completed'] is int)
                Semantics(
                  label: "本轮达标 ${data['completed']} / ${data['total']} 个训练日",
                  excludeSemantics: true,
                  child: SizedBox(
                    width: 60,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          "${data['completed']}/${data['total']}",
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                        LinearProgressIndicator(
                          value: (data['completed'] / data['total'])
                              .clamp(0.0, 1.0)
                              .toDouble(),
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ],
                    ),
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
  bool adaptive = false;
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
      adaptive = false;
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
    'advance_week' when adaptive => "采用调整并进入第 ${v['next_week']} 周",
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
                if (adaptive) 'adaptive': true,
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

  Future<void> personalize(Map personal, String action) async {
    if (busy || hidden || include) return;
    final seq = epoch;
    if (action == 'tighten' || action == 'clear') {
      final tighten = action == 'tighten';
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(tighten ? '提高进阶门槛？' : '清空全部建议反馈？'),
          content: Text(
            tighten
                ? '从至少 2 个达标训练日改为 3 个，影响后续进阶建议和下周调整。当前计划不变，可在训练设置中修改。'
                : '所有日期的采纳反馈都将删除，已确认的进阶设置和表达偏好保持不变。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(tighten ? '确认调整' : '确认清空'),
            ),
          ],
        ),
      );
      if (!mounted || ok != true || hidden || seq != epoch) return;
    }
    setState(() => busy = true);
    String? message;
    try {
      await widget.request('$_path/personal', 'POST', {
        'revision': personal['revision'],
        'action': action,
      });
      message = action == 'tighten' ? '进阶门槛已调整为 3 个达标训练日。' : '已更新个人建议设置与反馈。';
    } on ApiFailure catch (e) {
      message = e.message;
    } catch (_) {
      message = '未能确认结果，请核对最新状态。';
    }
    if (!mounted || hidden || seq != epoch) return;
    await load(notice: message);
  }

  String draft(Map v) {
    final suffix = switch (v['personal']?['style']) {
      'brief' => '请简明列出下一步和安全注意事项。',
      'explain' => '请说明判断依据、不确定之处和可选步骤。',
      _ => '',
    };
    return question(v) + suffix;
  }

  String question(Map v) => switch (v['kind']) {
    'followup' => switch (v['followups'][0]['topic']) {
      'after' => '练后和第二天应如何核对疲劳、余力和恢复情况？',
      'gap' || 'unverified' => '如果训练间隔变长，如何核对记录并安全恢复训练？',
      'today' => '今天训练前，如何根据恢复情况选择正常训练或减少组数？',
      'week' || 'month' => '请帮我复盘上一期训练，先核对记录范围和训练量变化。',
      _ => '阶段目标到期或达标后，怎样判断下一步目标是否合理？',
    },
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

  Future<void> openFollowup(String destination) async {
    if (destination == 'history' || destination == 'trends') {
      Navigator.pop(
        context,
        GuidanceResult(
          area: destination == 'history'
              ? GuidanceArea.history
              : GuidanceArea.trends,
        ),
      );
      return;
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => destination == 'calendar'
            ? TrainingCalendar(request: widget.request)
            : TrainingReports(
                request: widget.request,
                initialPeriod: destination,
                previous: true,
              ),
      ),
    );
    if (mounted && !hidden) await load();
  }

  Widget followup(Map card, Map v) {
    final target = card['destination'] as String;
    final label = switch (target) {
      'history' => '查看记录',
      'calendar' => '核对日历',
      'trends' => '查看目标',
      'week' => '打开上周周报',
      _ => '打开上月月报',
    };
    if (v['kind'] == 'followup' &&
        v['title'] == card['title'] &&
        v['advice'] == card['detail']) {
      return Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          onPressed: busy ? null : () => openFollowup(target),
          child: Text(label),
        ),
      );
    }
    return Card(
      child: ListTile(
        title: Text(card['title']),
        subtitle: Text("${card['detail']}\n$label"),
        trailing: const Icon(Icons.chevron_right),
        onTap: busy ? null : () => openFollowup(target),
      ),
    );
  }

  List<Widget> evidence(Map v) => [
    const SectionHeading('判断依据', icon: Icons.fact_check_outlined),
    Text("本轮达标 ${v['completed']}/${v['total']} 天 · 近 7 天独立工作组 ${v['sets']} 组"),
    if (v['change'] != null)
      Text(
        "较前 7 天变化 ${v['change']['working_sets']} 组、${v['change']['reps']} 次",
      ),
    for (final reason in v['reasons']) Text('• $reason'),
  ];

  List<Widget> content(Map v) => [
    Text(v['title'], style: Theme.of(context).textTheme.headlineSmall),
    Text("${v['day']} · 第 ${v['week']} 周 · 第 ${v['attempt']} 轮"),
    const SizedBox(height: 12),
    InfoStrip(v['advice'], warning: v['kind'] == 'pause'),
    for (final card in v['followups'] ?? const []) followup(card, v),
    const SizedBox(height: 16),
    if (v['personal']?['style'] == 'brief' &&
        ['continue', 'followup', 'steady'].contains(v['kind']))
      ExpansionTile(
        title: const Text('查看判断依据'),
        tilePadding: EdgeInsets.zero,
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: evidence(v),
      )
    else
      ...evidence(v),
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
        if (v['adaptive'] != null)
          AdaptiveWeek(
            data: v['adaptive'],
            selected: adaptive,
            onChanged: busy
                ? null
                : (value) => setState(() {
                    adaptive = value;
                    requestId = newRequestId();
                  }),
          ),
        targets('确认后目标', adaptive ? v['adaptive']['after'] : v['after']),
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
    if ((v['outcomes'] as List?)?.isNotEmpty ?? false)
      AdaptiveOutcomes(entries: v['outcomes']),
    if (!include && v['personal'] is Map)
      PersonalGuidance(
        data: v['personal'],
        onChoice: busy ? null : (action) => personalize(v['personal'], action),
      ),
    if (widget.canAsk)
      OutlinedButton.icon(
        onPressed: busy
            ? null
            : () => Navigator.pop(context, GuidanceResult(question: draft(v))),
        icon: const Icon(Icons.edit_outlined),
        label: const Text('起草给私教的问题'),
      ),
    if (!include && v['kind'] != 'pause' && v['muted'] != true)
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
        if (!hidden)
          OutlinedButton.icon(
            icon: const Icon(Icons.timeline),
            label: const Text('近 12 周动作复盘'),
            onPressed: busy
                ? null
                : () async {
                    final draft = await Navigator.push<String>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => TrainingDecisions(
                          request: widget.request,
                          canAsk: widget.canAsk,
                        ),
                      ),
                    );
                    if (context.mounted && draft != null) {
                      Navigator.pop(context, GuidanceResult(question: draft));
                    }
                  },
          ),
        if (!hidden)
          OutlinedButton.icon(
            icon: const Icon(Icons.restaurant_outlined),
            label: const Text('训练日饮食'),
            onPressed: busy
                ? null
                : () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CoachResources(
                        load: (_) =>
                            widget.request('/training/fuel', 'GET', null),
                      ),
                    ),
                  ),
          ),
        if (view != null && view!.isNotEmpty) ...content(view!),
      ],
    ),
  );
}
