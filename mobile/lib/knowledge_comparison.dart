import 'package:flutter/material.dart';

import 'profile_setup.dart';
import 'ui_components.dart';

String evidenceLabel(Object? status) =>
    const {
      'source_checked': '已核对来源，未经独立专业验证',
      'admin_reviewed': '已完成管理员审核，未经临床验证',
      'product_default': '练伴产品策略 · 精确参数不等于研究统一处方',
      'not_graded': '尚未评定证据状态',
    }[status] ??
    '证据状态待核对';

/// Reload each item, including any withdrawals since the search.
class KnowledgeComparison extends StatefulWidget {
  const KnowledgeComparison({
    super.key,
    required this.request,
    required this.ids,
    required this.fingerprint,
  });
  final FitnessRequest request;
  final List<String> ids;
  final String fingerprint;
  @override
  State<KnowledgeComparison> createState() => _KnowledgeComparisonState();
}

class _KnowledgeComparisonState extends State<KnowledgeComparison> {
  late final Future<List<Map>> data = Future.wait(
    widget.ids.map((id) async {
      final detail = await widget.request(
        '/knowledge/items/${Uri.encodeComponent(id)}',
        'GET',
        null,
      ) as Map;
      final item = (detail['items'] as List).single;
      if (detail['fingerprint'] != widget.fingerprint || item['id'] != id) {
        throw StateError('知识已更新');
      }
      return detail;
    }),
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('知识对照')),
    body: FutureBuilder<List<Map>>(
      future: data,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(child: Text('资料已变化或暂时无法核实，请返回刷新后重新选择。'));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final details = snapshot.requireData;
        final items = [for (final d in details) d['items'].single as Map];
        return ListView(
          padding: readingInsets(context),
          children: [
            Text("基础知识 · ${details.first['version']}"),
            for (final field in const {
              'summary': '要点',
              'population': '适用人群',
              'limitations': '适用限制',
              'evidence_status': '证据状态',
            }.entries) ...[
              const Divider(height: 28),
              Text(field.value, style: Theme.of(context).textTheme.titleMedium),
              for (final item in items)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(item['title']),
                  subtitle: Text(
                    field.key == 'evidence_status'
                        ? evidenceLabel(item[field.key])
                        : describe(item[field.key]),
                  ),
                ),
            ],
            for (final d in details)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text("来源 · ${d['items'].single['title']}"),
                children: [
                  for (final c in d['citations'])
                    for (final s in c['sources'])
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(s['title']),
                        subtitle: SelectableText(
                          "${s['locator']}\n${s['url']}",
                        ),
                      ),
                ],
              ),
          ],
        );
      },
    ),
  );

  String describe(dynamic value) {
    final text = value is List ? value.join('；') : value?.toString();
    return text == null || text.isEmpty ? '未说明' : text;
  }
}
