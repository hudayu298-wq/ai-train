import 'package:flutter/material.dart';

import 'profile_setup.dart';
import 'reminders/reminder_settings.dart';
import 'ui_components.dart';

class TrainingCalendar extends StatefulWidget {
  const TrainingCalendar({super.key, required this.request});
  final FitnessRequest request;
  @override
  State<TrainingCalendar> createState() => _TrainingCalendarState();
}

class _TrainingCalendarState extends State<TrainingCalendar> {
  Map? data;
  bool busy = false;
  String? message;
  static const path = '/training/calendar';
  static const labels = {
    'done': '已达标',
    'recorded': '有记录，未达标',
    'unverified': '日期已过，待核对',
    'unscheduled': '待排期',
    'today': '今天安排',
    'upcoming': '待训练',
  };

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load([Map? change]) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      data = await widget.request(
        path,
        change == null ? 'GET' : 'PUT',
        change,
      ) as Map;
      if (change != null) message = '日历已更新。每周提醒保持原设置。';
    } catch (error) {
      message = '$error'.replaceFirst('Exception: ', '');
      data = null;
      if (change != null && mounted) {
        try {
          data = await widget.request(path, 'GET', null) as Map;
        } catch (_) {
          message = '未能核实保存结果，请刷新后确认。';
        }
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
        if (change != null && message != null) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(message!)));
        }
      }
    }
  }

  String describe(String? day) => day == null
      ? '未指定日期'
      : '$day · ${weekdayLabels[DateTime.parse(day).weekday - 1]}';

  Future<void> pick(Map row) async {
    final first = DateTime.parse(data!['earliest']),
        last = DateTime.parse(data!['latest']);
    final selected = await showDatePicker(
      context: context,
      firstDate: first,
      lastDate: last,
      currentDate: DateTime.parse(data!['today']),
      helpText: '选择训练日期',
      cancelText: '取消',
      confirmText: '下一步',
      selectableDayPredicate: (day) {
        final key = day.toIso8601String().substring(0, 10);
        return !data!['occupied'].contains(key) &&
            !(data!['days'] as List).any(
              (r) => r['day'] == key && r['records'].isEmpty,
            );
      },
    );
    if (selected != null && mounted) {
      await confirm(row, selected.toIso8601String().substring(0, 10));
    }
  }

  Future<void> confirm(Map row, String? day) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(day == null ? '恢复原安排？' : '确认训练日期？'),
        content: Text(
          "${row['name']}\n当前：${describe(row['day'])}\n调整后：${describe(day ?? row['original'])}\n仅调整本轮日历，不改训练目标和每周提醒。",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认调整'),
          ),
        ],
      ),
    );
    if (accepted == true && mounted) {
      await load({
        'name': row['name'],
        'day': day,
        'revision': data!['revision'],
      });
    }
  }

  Widget entry(Map row) {
    final status = row['status'];
    final editable =
        row['editable'] == true &&
        data!['earliest'].compareTo(data!['latest']) <= 0;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              "${describe(row['day'])} ${row['time'] ?? ''}",
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text("${row['name']} · ${labels[status]}"),
            if (row['day'] != row['original'])
              Text("原安排：${describe(row['original'])}"),
            if (row['records'].isNotEmpty)
              Text("实际记录：${row['records'].join('、')}"),
            if (status == 'unverified')
              const Text('先检查离线记录或补录情况。如确实未练，可另选一天，不集中补组。'),
            if (status == 'recorded')
              const Text('请在训练历史核对实际组次与当时目标，不必为达标重复训练。'),
            if (editable) ...[
              if (status == 'today')
                FilledButton.icon(
                  onPressed: busy
                      ? null
                      : () => Navigator.pop(context, {
                          'name': row['name'],
                          'plan_id': data!['plan_id'],
                          'revision': data!['revision'],
                        }),
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('打开今日训练草稿'),
                ),
              if (row['suggestion'] != null)
                OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => confirm(row, row['suggestion']),
                  child: Text("建议日期 · ${describe(row['suggestion'])}"),
                ),
              Wrap(
                children: [
                  TextButton.icon(
                    onPressed: busy ? null : () => pick(row),
                    icon: const Icon(Icons.event),
                    label: Text(row['day'] == null ? '选择日期' : '调整日期'),
                  ),
                  if (row['day'] != row['original'])
                    TextButton(
                      onPressed: busy ? null : () => confirm(row, null),
                      child: const Text('恢复原安排'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> content(Map view) {
    final rows = List<Map>.from(view['days'])
      ..sort((a, b) => (a['day'] ?? '9999').compareTo(b['day'] ?? '9999'));
    final rate = view['recorded'] / view['total'];
    return [
      SectionHeading(
        "${view['plan']} · 第 ${view['week']} 周",
        icon: Icons.calendar_month,
      ),
      Text("第 ${view['attempt']} 轮 · ${view['start']} 起 · 今天 ${view['today']}"),
      const SizedBox(height: 14),
      LinearProgressIndicator(value: rate, semanticsLabel: '本轮执行率'),
      Text(
        "执行率 ${(rate * 100).round()}% · 已记录 ${view['recorded']}/${view['total']} 天 · 达标 ${view['done']}/${view['total']} 天",
      ),
      const Text('执行率按当前训练周有记录的计划日计算，含尚未到期的计划日。达标另按当时的计划目标核对。'),
      _WeekStrip(key: ValueKey(view['revision']), view: view),
      if (view['closed'])
        const InfoStrip('周期已结束，安排只读。')
      else if (view['review'])
        const InfoStrip('请先核对恢复和不适情况，必要时暂停相关动作或评估减量。暂不推荐补练日期。', warning: true)
      else
        const Text('建议日期与已有训练或安排至少间隔一天。手动调期请自行核对恢复。'),
      for (final row in rows) entry(row),
      const SizedBox(height: 12),
      OutlinedButton.icon(
        onPressed: busy
            ? null
            : () => Navigator.pop(context, {'reminders': true}),
        icon: const Icon(Icons.notifications_outlined),
        label: const Text('设置每周训练提醒'),
      ),
      const Text('在提醒页导入日期对应的星期，再核对时间并保存。一次调期不会自动改变循环提醒。'),
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('训练日历'),
      actions: [
        IconButton(
          tooltip: '刷新日历',
          onPressed: busy ? null : () => load(),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: ListView(
      padding: readingInsets(context),
      children: [
        if (busy) const LinearProgressIndicator(),
        if (message != null) Text(message!),
        if (data != null && data!.isEmpty) const Text('还没有生效的训练计划。'),
        if (data != null && data!.isNotEmpty) ...content(data!),
      ],
    ),
  );
}

class _WeekStrip extends StatefulWidget {
  const _WeekStrip({super.key, required this.view});
  final Map view;
  @override
  State<_WeekStrip> createState() => _WeekStripState();
}

class _WeekStripState extends State<_WeekStrip> {
  late DateTime selected = DateTime.parse("${widget.view['today']}T00:00:00Z");
  String iso(DateTime day) => day.toIso8601String().substring(0, 10);
  @override
  Widget build(BuildContext context) {
    final monday = selected.subtract(Duration(days: selected.weekday - 1));
    final rows = widget.view['days'] as List;
    final dates = [for (int i = 0; i < 7; i++) monday.add(Duration(days: i))];
    final scheduled = <String>{
      for (final r in rows)
        if (r['day'] != null) r['day'],
    };
    final actual = rows.expand((r) => r['records'] as List).toSet();
    final labels = <String>[
      for (final r in rows) ...[
        if (r['day'] == iso(selected)) "安排：${r['name']}",
        if (r['records'].contains(iso(selected))) "记录：${r['name']}",
      ],
    ];
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: '上一周',
                onPressed: iso(monday).compareTo(widget.view['start']) <= 0
                    ? null
                    : () => setState(
                        () =>
                            selected = monday.subtract(const Duration(days: 7)),
                      ),
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(child: Text(iso(selected), textAlign: TextAlign.center)),
              IconButton(
                tooltip: '下一周',
                onPressed: iso(dates.last).compareTo(widget.view['latest']) >= 0
                    ? null
                    : () => setState(
                        () => selected = monday.add(const Duration(days: 7)),
                      ),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
          Row(
            children: [
              for (final day in dates)
                Expanded(
                  child: Semantics(
                    button: true,
                    selected: day == selected,
                    label: iso(day),
                    child: InkWell(
                      onTap: () => setState(() => selected = day),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        decoration: BoxDecoration(
                          color: day == selected
                              ? colors.primaryContainer
                              : null,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Column(
                          children: [
                            Text(weekdayLabels[day.weekday - 1].substring(1)),
                            Text('${day.day}'),
                            Icon(
                              actual.contains(iso(day))
                                  ? Icons.check_circle
                                  : Icons.circle_outlined,
                              size: 14,
                              color:
                                  actual.contains(iso(day)) ||
                                      scheduled.contains(iso(day))
                                  ? colors.primary
                                  : Colors.transparent,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(labels.isEmpty ? '当天无本轮安排或关联记录' : labels.join(' · ')),
        ],
      ),
    );
  }
}
