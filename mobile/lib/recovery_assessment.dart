import 'package:flutter/material.dart';

import 'profile_setup.dart';
import 'ui_components.dart';

const _labels = {
  'sleep_hours': '主要睡眠时长',
  'resting_hr_bpm': '静息心率',
  'hrv_rmssd_ms': 'HRV（RMSSD）',
  'weight_kg': '体重',
  'body_fat_percent': '体脂率',
  'waist_cm': '腰围',
  'fatigue': '自报疲劳',
};
const _sources = {
  'manual': '手动记录',
  'file_import': '文件导入',
  'health_connect': 'Health Connect',
  'honor_health': '荣耀健康',
  'huawei_health': '华为运动健康',
  'withings': 'Withings',
};
const _bodyMetrics = {'weight_kg', 'body_fat_percent', 'waist_cm'};

String _value(num value) =>
    double.parse(value.toStringAsFixed(2))
        .toString()
        .replaceFirst(RegExp(r'\.0$'), '');

class RecoveryAssessmentPage extends StatefulWidget {
  const RecoveryAssessmentPage({super.key, required this.request});
  final FitnessRequest request;

  @override
  State<RecoveryAssessmentPage> createState() => _RecoveryAssessmentPageState();
}

class _RecoveryAssessmentPageState extends State<RecoveryAssessmentPage> {
  Map? report;
  int days = 28;
  int displayedDays = 28;
  int revision = 0;
  bool loading = true;
  String? selected;
  bool failed = false;

  @override
  void initState() {
    super.initState();
    load(days);
  }

  Future<void> load(int period) async {
    final requested = ++revision;
    setState(() {
      days = period;
      loading = true;
      failed = false;
    });
    try {
      final data = await widget.request(
        '/health-data/assessment?days=$period',
        'GET',
        null,
      );
      if (!mounted || requested != revision) return;
      setState(() {
        report = data;
        displayedDays = period;
        loading = false;
      });
    } catch (_) {
      if (!mounted || requested != revision) return;
      setState(() {
        failed = true;
        loading = false;
        report = null;
      });
    }
  }

  String _reading(Map signal, Object? count) =>
      count is num ? '${_value(count)} ${signal['unit']}' : '无记录';

  Widget _signal(BuildContext context, Map signal) {
    final theme = Theme.of(context);
    final metric = signal['metric'];
    final source = signal['source'] as Map;
    final latest = signal['latest'] as Map;
    final baseline = signal['baseline'] as Map;
    final diff = signal['difference'] as num?;
    final label = _labels[metric]!;
    final origin = [
      _sources[source['provider']] ?? source['provider'],
      if (source['device'] != '') source['device'],
      if (source['source_app'] != '') source['source_app'],
    ].join(' · ');
    final today = signal['today'];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(label, style: theme.textTheme.titleSmall),
              Text(
                today == null ? '今天无记录' : _reading(signal, today),
                style: today == null
                    ? theme.textTheme.bodySmall
                    : theme.textTheme.titleLarge,
              ),
            ],
          ),
          const SizedBox(height: 4),
          if (today == null)
            Text('最近 ${latest['day']} · ${_reading(signal, latest['value'])}'),
          Text(
            baseline['value'] == null
                ? '基线样本 ${baseline['days']}/${baseline['window']} 天 · 至少需 ${baseline['minimum_days']} 天'
                : '个人基线 ${_reading(signal, baseline['value'])} · 前 ${baseline['window']} 天中的 ${baseline['days']} 天',
          ),
          if (baseline['value'] == null &&
              (baseline['minimum_days'] as num? ?? 0) > 0 &&
              baseline['days'] is num) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(
              semanticsLabel: "同源记录 ${baseline['days']} 天",
              value:
                  ((baseline['days'] as num) /
                          (baseline['minimum_days'] as num))
                      .clamp(0.0, 1.0),
            ),
          ],
          if (diff != null)
            Text('比个人基线 ${diff > 0 ? '+' : ''}${_reading(signal, diff)}'),
          Text(
            '${signal['estimated'] == true ? '估算 · ' : ''}$origin',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  Widget _feedback(Map? checkin) {
    const descriptions = {
      'good': '好',
      'normal': '一般',
      'poor': '差',
      'unknown': '未填',
    };
    const discomfort = {
      'none': '无不适',
      'better': '好转',
      'same': '相同',
      'worse': '加重',
      'unknown': '不确定',
    };
    if (checkin == null) return const Text('今天还没有恢复反馈，可返回填写睡眠感受、疲劳与不适。');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          checkin['fatigue'] == null ? '疲劳未填' : '自报疲劳 ${checkin['fatigue']}/10',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 6),
        Text(
          '睡眠感受 ${descriptions[checkin['sleep_quality']] ?? '未填'}'
          ' · 精神 ${descriptions[checkin['energy']] ?? '未填'}'
          '\n不适变化 ${discomfort[checkin['discomfort_trend']] ?? '未填'}',
        ),
      ],
    );
  }

  Widget _trend(Map<String, Map> series) {
    if (series.isEmpty) return const Text('这段时间没有记录。');
    final active = series.containsKey(selected) ? selected! : series.keys.first;
    final current = series[active]!;
    final points = (current['points'] as List).cast<Map>();
    final values = points.map((point) => point['value'] as num?).toList();
    final unit = current['unit'] as String;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: ValueKey(active),
          initialValue: active,
          decoration: const InputDecoration(labelText: '趋势指标'),
          isExpanded: true,
          items: [
            for (final key in series.keys)
              DropdownMenuItem(value: key, child: Text(_labels[key]!)),
          ],
          onChanged: (value) => setState(() => selected = value),
        ),
        const SizedBox(height: 12),
        Text(
          '有记录 ${current['days']}/$displayedDays 天 · ${displayedDays == 90 ? '按 7 天区间取中位数' : '按日显示'}',
        ),
        if (values.any((value) => value != null)) ...[
          const SizedBox(height: 16),
          _TrendChart(values: values, unit: unit),
          const SizedBox(height: 4),
          Text(
            '${points.first['from']}  →  ${points.last['to']}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('查看有记录的日期和值'),
            children: [
              for (final point in points.reversed)
                if (point['value'] != null)
                  ListTile(
                    dense: true,
                    title: Text(
                      point['from'] == point['to']
                          ? point['from']
                          : '${point['from']} 至 ${point['to']}',
                    ),
                    subtitle: Text(
                      '${_value(point['value'])} $unit · ${point['days']} 天有记录',
                    ),
                  ),
            ],
          ),
        ] else
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text('这段时间没有记录。'),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final signals = ((report?['signals'] as List?) ?? []).cast<Map>();
    final recovery = signals.where(
      (signal) => !_bodyMetrics.contains(signal['metric']),
    );
    final body = signals.where(
      (signal) => _bodyMetrics.contains(signal['metric']),
    );
    final series = <String, Map>{
      for (final signal in signals) signal['metric'] as String: signal,
      if (report?['fatigue'] case final Map fatigue)
        'fatigue': {...fatigue, 'unit': '/10'},
    };
    return Scaffold(
      appBar: AppBar(
        title: const Text('身体状态'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: loading ? null : () => load(days),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: AppContent(
        maxWidth: 720,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            BusyLine(active: loading),
            if (failed)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text('身体状态加载失败，请刷新重试。'),
              ),
            if (report?['storage_enabled'] == false)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text('请返回「授权与隐私」，开启健康记录保存后查看身体状态。'),
              ),
            if (report?['storage_enabled'] == true) ...[
              Text(
                '今日恢复 · ${report!['day']}',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              _feedback(report!['checkin'] as Map?),
              const SizedBox(height: 8),
              if (recovery.isEmpty) const Text('暂无恢复测量。可以返回导入设备记录或手动添加。'),
              for (final signal in recovery) ...[
                const Divider(height: 1),
                _signal(context, signal),
              ],
              const Divider(),
              const SizedBox(height: 14),
              const SectionHeading('长期趋势', icon: Icons.show_chart),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 8,
                  children: [
                    for (final period in [7, 28, 90])
                      ChoiceChip(
                        label: Text('近 $period 天'),
                        selected: days == period,
                        onSelected: (_) {
                          if (period != days) load(period);
                        },
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              _trend(series),
              if (report?['training'] case final Map training) ...[
                const Divider(),
                Text('同期确认训练', style: Theme.of(context).textTheme.titleMedium),
                Text(
                  '近 $displayedDays 天记录了 ${training['sessions']} 次训练'
                  ' · ${training['training_days']} 天 · ${training['working_sets']} 个工作组',
                ),
                Text(
                  '有 ${training['sessions_reporting_discomfort']} 次训练报告工作组不适。',
                ),
              ],
              if (body.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text('身体测量', style: Theme.of(context).textTheme.titleLarge),
                for (final signal in body) ...[
                  const Divider(height: 1),
                  _signal(context, signal),
                ],
              ],
              const SizedBox(height: 8),
              const Text('只比较同一来源与测量口径。指标变化用于观察个人恢复，不能诊断身体问题或判断是否可安全训练。'),
            ],
          ],
        ),
      ),
    );
  }
}

class _TrendChart extends StatelessWidget {
  const _TrendChart({required this.values, required this.unit});
  final List<num?> values;
  final String unit;

  @override
  Widget build(BuildContext context) {
    final domain = values.whereType<num>().toList()..sort();
    final lo = domain.first.toDouble(), hi = domain.last.toDouble();
    final palette = Theme.of(context).colorScheme;
    return Semantics(
      label: '趋势图，最低 ${_value(lo)} $unit，最高 ${_value(hi)} $unit',
      image: true,
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${_value(hi)} $unit'),
            SizedBox(
              height: 96,
              width: double.infinity,
              child: CustomPaint(
                painter: _TrendPainter(
                  values,
                  lo,
                  hi,
                  palette.primary,
                  palette.outlineVariant,
                ),
              ),
            ),
            if (hi != lo) Text('${_value(lo)} $unit'),
          ],
        ),
      ),
    );
  }
}

class _TrendPainter extends CustomPainter {
  const _TrendPainter(this.values, this.lo, this.hi, this.ink, this.rule);
  final List<num?> values;
  final double lo, hi;
  final Color ink, rule;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()..color = rule;
    const inset = 3.0;
    final h = size.height - 2 * inset;
    for (var i = 0; i < 3; i++) {
      final y = inset + h * i / 2;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    final line = Paint()
      ..color = ink
      ..strokeWidth = 2;
    final dot = Paint()..color = ink;
    Offset? previous;
    for (var i = 0; i < values.length; i++) {
      final value = values[i];
      if (value == null) {
        previous = null;
        continue;
      }
      final x = inset + (size.width - 2 * inset) * i / (values.length - 1);
      final y = inset + (hi == lo ? .5 : (hi - value) / (hi - lo)) * h;
      final point = Offset(x, y);
      if (previous != null) canvas.drawLine(previous, point, line);
      canvas.drawCircle(point, 2.5, dot);
      previous = point;
    }
  }

  @override
  bool shouldRepaint(_TrendPainter oldDelegate) =>
      oldDelegate.values != values ||
      oldDelegate.ink != ink ||
      oldDelegate.rule != rule;
}
