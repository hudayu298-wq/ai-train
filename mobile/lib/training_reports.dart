import 'package:flutter/material.dart';

import 'profile_setup.dart';
import 'training_day_chart.dart';
import 'ui_components.dart';

class TrainingReports extends StatefulWidget {
  const TrainingReports({
    super.key,
    required this.request,
    this.initialPeriod = 'week',
    this.previous = false,
  });
  final String initialPeriod;
  final bool previous;
  final FitnessRequest request;
  @override
  State<TrainingReports> createState() => _TrainingReportsState();
}

class _TrainingReportsState extends State<TrainingReports>
    with WidgetsBindingObserver {
  int sequence = 0;
  bool hidden = false;
  late String period = widget.initialPeriod;
  late int back = widget.previous ? 1 : 0;
  Map? report;
  bool failed = false;
  bool get loading => report == null && !failed;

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
      hidden = true;
      sequence++;
      setState(() {
        report = null;
        failed = false;
      });
    } else if (hidden && state == AppLifecycleState.resumed) {
      hidden = false;
      load();
    }
  }

  Future<void> load() async {
    if (hidden) return;
    final token = ++sequence;
    setState(() {
      failed = false;
      report = null;
    });
    try {
      final value = await widget.request(
        '/training-trends/report?period=$period&back=$back',
        'GET',
        null,
      ) as Map;
      if (mounted && sequence == token) {
        setState(() => report = value);
      }
    } catch (_) {
      if (mounted && sequence == token) {
        setState(() => failed = true);
      }
    }
  }

  void select(String kind, int offset) {
    period = kind;
    back = offset;
    load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('训练报告'),
      actions: [
        IconButton(
          onPressed: loading ? null : load,
          tooltip: '刷新报告',
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: ListView(
      padding: readingInsets(context),
      children: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'week', label: Text('周报')),
            ButtonSegment(value: 'month', label: Text('月报')),
          ],
          selected: {period},
          onSelectionChanged: loading ? null : (v) => select(v.first, 0),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            IconButton(
              tooltip: '上一期',
              onPressed: loading || back >= 120
                  ? null
                  : () => select(period, back + 1),
              icon: const Icon(Icons.chevron_left),
            ),
            TextButton(
              onPressed: loading || back == 0 ? null : () => select(period, 0),
              child: Text(back == 0 ? '本期' : '回到本期'),
            ),
            IconButton(
              tooltip: '下一期',
              onPressed: loading || back == 0
                  ? null
                  : () => select(period, back - 1),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        if (loading) const LinearProgressIndicator(),
        if (failed) ...[
          const Text('暂时无法加载报告，请检查网络及服务版本。'),
          OutlinedButton(onPressed: load, child: const Text('重试')),
        ],
        if (report != null)
          _ReportBody(
            key: ValueKey('$period-$back'),
            data: report!,
            historical: back > 0,
          ),
      ],
    ),
  );
}

class _ReportBody extends StatelessWidget {
  const _ReportBody({super.key, required this.data, required this.historical});
  final Map data;
  final bool historical;
  String signed(num n) => n > 0 ? '+$n' : '$n';
  String range(Map d) => "${d['from']} 至 ${d['through']}";
  String counts(Map d) => "${d['days']} 天 · ${d['sets']} 组 · ${d['reps']} 次";
  @override
  Widget build(BuildContext context) {
    final s = data['stats'],
        a = data['archive'],
        c = data['comparison'],
        delta = c['delta'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(range(data), style: Theme.of(context).textTheme.titleLarge),
        if (s['sessions'] > 0) ...[
          Text("${s['sessions']} 条训练记录 · ${counts(s)}"),
          Text("辅助工作组 ${s['assisted']} 组 · 高用力工作组 ${s['high_effort']} 组"),
          Text("不适记录 ${s['pain']} 条 · 疲劳或准备不足 ${s['fatigue']} 条"),
          if (s['planned'] > 0)
            Text("计划组有对应记录 ${s['recorded']} / ${s['planned']}，仅表示有记录。"),
        ],
        const SizedBox(height: 12),
        InfoStrip("${historical ? '当期回顾' : '下次训练参考'} · ${data['advice']}"),
        if (data['days'].isNotEmpty) TrainingDayChart(data: data),
        const SizedBox(height: 18),
        const SectionHeading('同期对照', icon: Icons.compare_arrows),
        for (final sample in [c['current'], c['previous']])
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Text(
              "${range(sample)}\n${sample['sessions'] == 0 ? '暂无记录' : counts(sample)}",
            ),
          ),
        if (delta != null)
          Text(
            "变化  ${signed(delta['days'])} 天 · ${signed(delta['sets'])} 组 · ${signed(delta['reps'])} 次",
          )
        else
          const Text('缺少一侧记录，暂不计算变化。'),
        const Text('从各期首日取相同天数。组数与次数仅统计非辅助工作组。高用力指 RPE ≥ 9，含辅助工作组。缺少记录不代表未训练。'),
        if ((data['movements'] as List?)?.isNotEmpty ?? false)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('同次数动作对照'),
            children: [
              const Text('比较两期同器械标识、同口径的独立工作组，最多展示五个动作。器械未记录时请核对。'),
              for (final m in data['movements'])
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    "${m['name']} · ${m['reps']} 次 · ${signed(m['delta_kg'])} kg",
                  ),
                  subtitle: Text(
                    [
                      "${m['previous_day']}  ${m['previous_kg']} kg · RPE ${m['previous_rpe']}",
                      "${m['day']}  ${m['weight_kg']} kg · RPE ${m['rpe']}",
                      if (m['equipment_id'] != '')
                        "器械标识 ${m['equipment_id']}"
                      else
                        '器械未记录',
                      if (m['pain'] == true) '记录中有不适，先核对症状，不据此加重。',
                    ].join('\n'),
                  ),
                ),
            ],
          ),
        if (data['days'].isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('按日查看'),
            children: [
              for (final day in data['days'])
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text("${day['day']} · ${day['sessions']} 条记录"),
                  subtitle: Text(
                    "${day['sets']} 组 · ${day['reps']} 次 · 高用力 ${day['high_effort']} 组 · 不适 ${day['pain']} 条",
                  ),
                ),
            ],
          ),
        const Divider(height: 32),
        const SectionHeading('累计训练档案', icon: Icons.history),
        if (a['first'] == null)
          const Text('还没有已确认的训练记录。')
        else ...[
          Text("${a['first']} 至 ${a['last']}"),
          Text(
            "累计 ${a['sessions']} 条记录，覆盖 ${a['days']} 天、${a['months']} 个自然月。",
          ),
        ],
        const Text('档案统计截至今天的全部已确认记录，不随所选报告切换。'),
      ],
    );
  }
}
