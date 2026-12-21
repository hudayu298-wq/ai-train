import 'package:flutter/material.dart';

/// Same-source detail is available only after the server's separate consent checks.
class NutritionCoverage extends StatelessWidget {
  const NutritionCoverage({super.key, required this.assessment});
  final Map assessment;
  @override
  Widget build(BuildContext context) {
    final info = assessment['coverage'];
    final rows = info['days'] as List;
    final source = assessment['weight_source'];
    final uncertain = rows.where((d) => d['uncertain'] == true).length;
    final valid = rows
        .where((d) => d['complete'] == true && d['uncertain'] == false)
        .length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 24),
        Text('最近 14 个完整自然日', style: Theme.of(context).textTheme.titleMedium),
        Text('饮食完整且份量可靠 $valid / 14 天'),
        LinearProgressIndicator(value: valid / 14, semanticsLabel: '饮食可用天数'),
        if (uncertain > 0) Text('$uncertain 天含估算或未确认份量。后续优先记录实际称重或标签克重。'),
        if (source == null)
          const Text('没有可比体重。请核对设备导入权限及体重单位。')
        else ...[
          Text(
            "采用来源：${[source['provider'], source['source_app'], source['device'], source['conditions']].where((s) => s != null && s != '').join(' · ')}",
          ),
          if (info['other_source_days'] > 0)
            Text("有 ${info['other_source_days']} 天只有其他来源，未混入趋势。"),
        ],
        for (var i = 0; i < 2; i++)
          week(context, rows.skip(i * 7).take(7).toList(), i),
        const Text('同日重复称重取中位数。缺少记录不能视为零摄入，手表消耗不加到目标里。'),
      ],
    );
  }

  Widget week(BuildContext context, List rows, int i) {
    final count = rows.where((d) => d['weight_kg'] != null).length;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text("第 ${i + 1} 周 · 同源体重 $count / 7 天"),
      subtitle: Text(count < 5 ? '还缺 ${5 - count} 个有效日' : '达到本周体重记录要求'),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final d in rows)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "${d['day']} · ${d['weight_kg'] == null ? '缺同源体重' : '${d['weight_kg']} kg'}${d['samples'] > 1 ? '（${d['samples']} 次）' : ''}",
                ),
                Text(
                  "${d['complete'] ? '饮食已确认完整' : '缺完整饮食记录'}${d['uncertain'] ? ' · 份量待核实' : ''}",
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
      ],
    );
  }
}
