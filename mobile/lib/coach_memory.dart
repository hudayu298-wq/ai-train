import 'dart:convert';

import 'package:flutter/material.dart';

class CoachMemoryPage extends StatefulWidget {
  const CoachMemoryPage({super.key, required this.request});

  final Future<dynamic> Function(String, String, Object?) request;

  @override
  State<CoachMemoryPage> createState() => _CoachMemoryPageState();
}

class _CoachMemoryPageState extends State<CoachMemoryPage> {
  final query = TextEditingController();
  final rows = <Map<String, dynamic>>[];
  String? layer;
  String? cursor;
  String? error;
  String submittedQuery = '';
  bool loading = true;
  bool historical = false;
  int requestNumber = 0;

  static const endpoint = '/coach/memories';
  static const domains = {
    'profile': '画像',
    'dialogue': '对话',
    'plan': '计划',
    'nutrition': '饮食',
    'training': '训练',
  };

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  Future<void> load({bool more = false}) async {
    final number = ++requestNumber;
    final currentLayer = layer;
    final currentCursor = cursor;
    final filters = {
      if (currentLayer != null) 'layer': currentLayer,
      if (more && currentCursor != null) 'cursor': currentCursor,
    };
    setState(() {
      loading = true;
      error = null;
      if (!more) {
        rows.clear();
        cursor = null;
      }
    });
    try {
      final response = submittedQuery.isEmpty
          ? await widget.request(
              Uri(path: endpoint, queryParameters: {
                ...filters,
                if (historical) 'historical': 'true',
              }).toString(),
              'GET',
              null,
            )
          : await widget.request('$endpoint/search', 'POST', {
              ...filters,
              'query': submittedQuery,
              'historical': historical,
            });
      if (!mounted || number != requestNumber) return;
      setState(() {
        rows.addAll(
          (response['items'] as List).map(
            (row) => Map<String, dynamic>.from(row as Map),
          ),
        );
        cursor = response['next_cursor'] as String?;
        loading = false;
      });
    } catch (exception) {
      if (!mounted || number != requestNumber) return;
      setState(() {
        error = exception.toString().replaceFirst('Exception: ', '');
        loading = false;
      });
    }
  }

  void search() {
    submittedQuery = query.text.trim();
    load();
  }

  String formatValue(Map<String, dynamic> row) {
    final value = row['type'] == 'fact'
        ? (row['value'] as Map)['value']
        : row['value'];
    if (value is String) return value;
    if (row['domain'] == 'nutrition' && value is Map) {
      final averages = value['average_per_recorded_day'] as Map?;
      return '有记录 ${value['recorded_days']}/${value['days_in_range']} 天'
          '${averages == null ? '' : '\n记录日平均 ${averages['kcal']} 千卡 · 蛋白质 ${averages['protein']} 克'}';
    }
    if (row['type'] == 'summary' && value is List) {
      return value
          .map((entry) => '${entry['topic']} · ${entry['quote']}')
          .join('\n');
    }
    if (row['type'] == 'session' && value is Map) {
      return (value['exercises'] as List).map((exercise) {
        final sets = (exercise['sets'] as List).map(
          (group) => '${group['weight_kg']} kg × ${group['reps']} 次',
        );
        return '${exercise['name']}\n${sets.join(' · ')}';
      }).join('\n');
    }
    if (row['domain'] == 'training' && value is Map) {
      final exercises = (value['exercises'] as List).map(
        (exercise) => '${exercise['name']} · ${exercise['sets']} 组',
      );
      return '${value['training_days']} 天 · ${value['sessions']} 次训练\n'
          '${exercises.join('\n')}';
    }
    if (row['type'] == 'version' && value is Map) {
      final days = (value['days'] as List).map((day) {
        final names = (day['exercises'] as List).map((exercise) => exercise['name']);
        return '${day['name']} · ${names.join('、')}';
      });
      return '第 ${value['version'] ?? 1} 版 · 第 ${value['cycle_week'] ?? 1} 周\n'
          '${days.join('\n')}';
    }
    if (row['type'] == 'change' && value is Map) {
      return value['summary'] as String? ?? '查看相关训练计划版本';
    }
    return const JsonEncoder.withIndent('  ').convert(value);
  }

  Future<void> openDetail(Map<String, dynamic> row) async {
    final path = '$endpoint/${Uri.encodeComponent(row['id'] as String)}';
    try {
      final detail = Map<String, dynamic>.from(
        await widget.request(path, 'GET', null) as Map,
      );
      if (!mounted) return;
      final action = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(detail['title'] as String),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SelectableText(formatValue(detail)),
                const SizedBox(height: 12),
                Text('来源记录 ${detail['source_count']} 条'),
                for (final source in (detail['sources'] as List).take(5))
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      [
                        source['date'],
                        source['excerpt'] ?? source['id'],
                      ].whereType<String>().join(' · '),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, 'forget'),
              child: const Text('忘记'),
            ),
            if (detail['type'] == 'fact' && detail['status'] == 'current')
              TextButton(
                onPressed: () => Navigator.pop(context, 'edit'),
                child: const Text('更正'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (action == 'edit') {
        final edit = await editValue(detail);
        if (edit == null || !mounted) return;
        await widget.request(path, 'PATCH', {
          'expected_version': detail['version'],
          ...edit,
        });
      } else if (action == 'forget') {
        final confirm = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('忘记这条记忆？'),
            content: const Text('教练将停止从记忆中引用这条内容，原始聊天或业务记录仍可查看。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('忘记'),
              ),
            ],
          ),
        );
        if (confirm != true) return;
        await widget.request(path, 'DELETE', null);
      } else {
        return;
      }
      if (!mounted) return;
      await load();
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(exception.toString().replaceFirst('Exception: ', ''))),
        );
      }
    }
  }

  Future<Map<String, dynamic>?> editValue(Map<String, dynamic> detail) {
    final original = (detail['value'] as Map)['value'];
    var input = original is String ? original : jsonEncode(original);
    String? validation;
    var retract = false;
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('更正${detail['title']}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: input,
                onChanged: (value) => input = value,
                decoration: InputDecoration(
                  errorText: validation,
                  labelText: '新值',
                  hintText: original is List ? '例如 [1, 3, 5]' : null,
                ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: retract,
                title: const Text('撤回误记的旧值'),
                onChanged: (value) => setDialogState(() => retract = value ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                try {
                  if (input.trim().isEmpty) throw const FormatException();
                  final value = original is String ? input.trim() : jsonDecode(input);
                  if (value == null) throw const FormatException();
                  Navigator.pop(context, {'value': value, 'retract_previous': retract});
                } on FormatException {
                  setDialogState(() => validation = '请按原值的格式输入');
                }
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('教练记忆')),
    body: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: TextField(
            controller: query,
            maxLength: 500,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => search(),
            decoration: InputDecoration(
              labelText: '搜索记忆',
              counterText: '',
              suffixIcon: IconButton(
                onPressed: search,
                icon: const Icon(Icons.search),
                tooltip: '搜索',
              ),
            ),
          ),
        ),
        Wrap(
          spacing: 8,
          children: [
            for (final option in {null: '全部', 'short': '短期', 'long': '长期'}.entries)
              ChoiceChip(
                label: Text(option.value),
                selected: layer == option.key,
                onSelected: (_) {
                  layer = option.key;
                  load();
                },
              ),
            FilterChip(
              label: const Text('含历史版本'),
              selected: historical,
              onSelected: (value) {
                historical = value;
                load();
              },
            ),
          ],
        ),
        if (loading) const LinearProgressIndicator(),
        if (error != null)
          TextButton(onPressed: () => load(), child: Text('$error · 重试')),
        Expanded(
          child: rows.isEmpty && !loading && error == null
              ? const Center(child: Text('暂无符合条件的记忆'))
              : ListView(
                  children: [
                    for (final row in rows)
                      ListTile(
                        title: Text(row['title'] as String),
                        subtitle: Text(
                          [domains[row['domain']], row['valid_from'], formatValue(row)]
                              .whereType<String>()
                              .join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => openDetail(row),
                      ),
                    if (cursor != null && !loading)
                      TextButton(
                        onPressed: () => load(more: true),
                        child: const Text('加载更多'),
                      ),
                  ],
                ),
        ),
      ],
    ),
  );
}
