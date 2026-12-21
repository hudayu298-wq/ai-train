import 'package:flutter/material.dart';

/// Filter locally, without uploading search terms or mutating confirmed records.
class WorkoutHistory extends StatefulWidget {
  const WorkoutHistory({
    super.key,
    required this.records,
    required this.buildRow,
  });
  final List records;
  final Widget Function(Map) buildRow;
  @override
  State<WorkoutHistory> createState() => _WorkoutHistoryState();
}

class _WorkoutHistoryState extends State<WorkoutHistory> {
  final query = TextEditingController();
  String filter = '全部';

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  bool matches(Map row, String label) {
    final event = row['plan_progression'];
    switch (label) {
      case '待确认':
        return row['pending_progression'] == true;
      case '已调整':
        return event?['status'] == 'applied' && event?['undone_by'] == null;
      case '已撤销':
        return event?['undone_by'] != null;
      case '有不适':
        return (row['exercises'] as List).any(
          (e) =>
              (e['discomfort_area'] ?? '').toString().trim().isNotEmpty ||
              (e['sets'] as List).any((s) => s['pain'] == true),
        );
      default:
        return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final term = query.text.trim().toLowerCase();
    final found = widget.records
        .whereType<Map>()
        .where(
          (row) =>
              term.isEmpty ||
              [
                row['day'],
                row['plan_day'],
                for (final e in row['exercises']) e['name'],
              ].any(
                (field) =>
                    field != null &&
                    field.toString().toLowerCase().contains(term),
              ),
        )
        .toList();
    final visible = found.where((row) => matches(row, filter)).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: query,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: '搜索动作、日期或训练日',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: query.text.isEmpty
                ? null
                : IconButton(
                    tooltip: '清除搜索',
                    icon: const Icon(Icons.clear),
                    onPressed: () => setState(query.clear),
                  ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          children: [
            for (final label in ['全部', '待确认', '已调整', '已撤销', '有不适'])
              ChoiceChip(
                label: Text(
                  '$label ${found.where((row) => matches(row, label)).length}',
                ),
                selected: filter == label,
                onSelected: (_) => setState(() => filter = label),
              ),
          ],
        ),
        if (visible.isEmpty)
          TextButton(
            onPressed: () => setState(() {
              query.clear();
              filter = '全部';
            }),
            child: const Text('没有匹配的训练，清除筛选'),
          ),
        for (final row in visible)
          KeyedSubtree(key: ValueKey(row['id']), child: widget.buildRow(row)),
      ],
    );
  }
}
