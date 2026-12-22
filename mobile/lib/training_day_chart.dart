import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Calendar-aligned chart. A missing day must never look like a zero-set session.
class TrainingDayChart extends StatefulWidget {
  const TrainingDayChart({super.key, required this.data});
  final Map data;

  @override
  State<TrainingDayChart> createState() => _TrainingDayChartState();
}

class _TrainingDayChartState extends State<TrainingDayChart> {
  String metric = 'sets';
  String? selection;

  @override
  Widget build(BuildContext context) {
    final first = DateTime.parse("${widget.data['from']}T00:00:00Z");
    final last = DateTime.parse("${widget.data['through']}T00:00:00Z");
    final rows = {
      for (final row in widget.data['days']) row['day'] as String: row as Map,
    };
    final dates = List.generate(
      last.difference(first).inDays + 1,
      (i) => first.add(Duration(days: i)).toIso8601String().substring(0, 10),
    );
    final peak = rows.values.fold<int>(
      1,
      (top, row) => math.max(top, row[metric] as int),
    );
    final picked =
        selection ??
        dates.lastWhere(rows.containsKey, orElse: () => dates.last);
    final selected = rows[picked];
    final colors = Theme.of(context).colorScheme;
    final unit = metric == 'sets' ? '组' : '次';
    final labels = ['一', '二', '三', '四', '五', '六', '日'];
    final inset = first.weekday - 1;

    Widget cell(String day) {
      final row = rows[day];
      final value = row?[metric] as int?;
      final active = picked == day;
      final caution = row != null && (row['pain'] as int) > 0;
      return Semantics(
        button: true,
        selected: active,
        onTap: () => setState(() => selection = day),
        label:
            "$day，${value == null ? '暂无记录' : '$value $unit'}${caution ? '，有不适记录' : ''}",
        child: ExcludeSemantics(
          child: Material(
            color: active
                ? colors.secondaryContainer
                : colors.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              side: active
                  ? BorderSide(color: colors.primary, width: 1.5)
                  : BorderSide.none,
              borderRadius: BorderRadius.circular(8),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => selection = day),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 3),
                child: Column(
                  children: [
                    FittedBox(
                      child: Text(
                        day.substring(8),
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ),
                    SizedBox(
                      height: 34,
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: value == 0
                            ? const Text('0')
                            : value == null
                            ? Text('—', style: TextStyle(color: colors.outline))
                            : Container(
                                height: math.max(1.0, 33 * value / peak),
                                width: 16,
                                decoration: BoxDecoration(
                                  color: caution
                                      ? colors.error
                                      : colors.primary,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'sets', label: Text('独立组数')),
            ButtonSegment(value: 'reps', label: Text('完成次数')),
          ],
          selected: {metric},
          onSelectionChanged: (v) => setState(() => metric = v.first),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            for (final label in labels)
              Expanded(child: Center(child: Text(label))),
          ],
        ),
        for (var start = 0; start < dates.length + inset; start += 7)
          Row(
            children: [
              for (var j = start; j < start + 7; j++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: j < inset || j >= dates.length + inset
                        ? const SizedBox.shrink()
                        : cell(dates[j - inset]),
                  ),
                ),
            ],
          ),
        Text(
          selected == null
              ? '$picked · 暂无记录'
              : "$picked · ${selected['sets']} 组 · ${selected['reps']} 次 · 高用力 ${selected['high_effort']} 组${selected['pain'] > 0 ? ' · 有不适记录' : ''}",
          style: Theme.of(context).textTheme.titleSmall,
        ),
        Text(
          '点选日期查看详情。短横线表示未记录，红色表示有不适记录。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}
