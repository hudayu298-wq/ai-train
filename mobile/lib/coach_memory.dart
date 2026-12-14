import 'dart:convert';

import 'package:flutter/material.dart';

import 'ui_components.dart';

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
  bool semantic = false;
  String? semanticStatus;
  final related = <Map<String, dynamic>>[];
  int requestNumber = 0;
  late final AppLifecycleListener lifecycle;
  bool hidden = false;
  Route<dynamic>? detailRoute;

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
    lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.resumed && hidden) {
          hidden = false;
          load();
        } else if (!hidden &&
            (state == AppLifecycleState.hidden ||
                state == AppLifecycleState.paused)) {
          hidden = true;
          requestNumber++;
          final route = detailRoute;
          if (route != null && route.isCurrent) route.navigator?.pop();
          setState(() {
            rows.clear();
            related.clear();
            cursor = semanticStatus = error = null;
            loading = true;
          });
        }
      },
    );
    load();
  }

  @override
  void dispose() {
    lifecycle.dispose();
    query.dispose();
    super.dispose();
  }

  Future<void> load({bool more = false}) async {
    if (hidden) return;
    final number = ++requestNumber;
    final currentLayer = layer;
    final currentCursor = cursor;
    final filters = {
      'layer': ?currentLayer,
      if (more && currentCursor != null) 'cursor': currentCursor,
    };
    setState(() {
      loading = true;
      error = null;
      if (!more) {
        rows.clear();
        related.clear();
        semanticStatus = null;
        cursor = null;
      }
    });
    try {
      final response = submittedQuery.isEmpty
          ? await widget.request(
              Uri(
                path: endpoint,
                queryParameters: {
                  ...filters,
                  if (historical) 'historical': 'true',
                },
              ).toString(),
              'GET',
              null,
            )
          : await widget.request('$endpoint/search', 'POST', {
              ...filters,
              'query': submittedQuery,
              'historical': historical,
              if (semantic && !more) 'semantic': true,
            });
      if (!mounted || number != requestNumber) return;
      setState(() {
        if (semantic && !more && submittedQuery.isNotEmpty) {
          final extra = response['semantic'] as Map?;
          semanticStatus = extra?['status'] ?? 'unavailable';
          for (final row in extra?['items'] as List? ?? []) {
            related.add(Map<String, dynamic>.from(row as Map));
          }
        }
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
        rows.clear();
        related.clear();
        cursor = null;
        semanticStatus = null;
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
      return (value['exercises'] as List)
          .map((exercise) {
            final sets = (exercise['sets'] as List).map(
              (group) => '${group['weight_kg']} kg × ${group['reps']} 次',
            );
            return '${exercise['name']}\n${sets.join(' · ')}';
          })
          .join('\n');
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
        final names = (day['exercises'] as List).map(
          (exercise) => exercise['name'],
        );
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
    final number = requestNumber;
    final path = '$endpoint/${Uri.encodeComponent(row['id'] as String)}';
    try {
      final detail = Map<String, dynamic>.from(
        await widget.request(path, 'GET', null) as Map,
      );
      if (!mounted || number != requestNumber) return;
      final action = await showDialog<String>(
        context: context,
        builder: (context) {
          detailRoute = ModalRoute.of(context);
          return AlertDialog(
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
          );
        },
      );
      detailRoute = null;
      if (!mounted || number != requestNumber) return;
      if (action == 'edit') {
        final edit = await editValue(detail);
        detailRoute = null;
        if (edit == null || !mounted || number != requestNumber) return;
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
        if (confirm != true || !mounted || number != requestNumber) return;
        await widget.request(path, 'DELETE', null);
      } else {
        return;
      }
      if (!mounted) return;
      await load();
    } catch (exception) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(exception.toString().replaceFirst('Exception: ', '')),
          ),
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
        builder: (context, setDialogState) {
          detailRoute = ModalRoute.of(context);
          return AlertDialog(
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
                  onChanged: (value) =>
                      setDialogState(() => retract = value ?? false),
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
                    final value = original is String
                        ? input.trim()
                        : jsonDecode(input);
                    if (value == null) throw const FormatException();
                    Navigator.pop(context, {
                      'value': value,
                      'retract_previous': retract,
                    });
                  } on FormatException {
                    setDialogState(() => validation = '请按原值的格式输入');
                  }
                },
                child: const Text('保存'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> configureIndex() async {
    try {
      final state = await widget.request(
        '$endpoint/index-settings',
        'GET',
        null,
      );
      if (!mounted || hidden) return;
      final enabled = state['enabled'] == true;
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(enabled ? '关闭并清除搜索索引？' : '允许保存训练和计划的搜索索引？'),
          content: Text(
            enabled ? '立即清除账号内保存的向量。关键词和临时语义搜索仍可使用。' : '开启后，使用语义联想会在服务器当前账号下保存最近一批训练和计划的向量，最多 24 条。向量可能包含个人信息。不会保存搜索词向量或对话向量，也不用于自动决策。可以随时关闭并清除。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(enabled ? '关闭并清除' : '允许保存'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted || hidden) return;
      await widget.request('$endpoint/index-settings', 'PUT', {
        'enabled': !enabled,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(enabled ? '索引已清除' : '已允许保存检索索引')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('索引设置未确认，请重新查看。$e')));
      }
    }
  }

  Widget memoryTile(Map<String, dynamic> row) => ListTile(
    title: Text(row['title'] as String),
    subtitle: Text(
      [
        domains[row['domain']],
        row['valid_from'],
        if (row['status'] != 'current') '历史版本',
        formatValue(row),
      ].whereType<String>().join(' · '),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    ),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => openDetail(row),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('教练记忆'),
      actions: [
        IconButton(
          onPressed: loading ? null : configureIndex,
          tooltip: '搜索索引与隐私',
          icon: const Icon(Icons.manage_search),
        ),
      ],
    ),
    body: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: AppSearchField(
            controller: query,
            label: '搜索记忆',
            maxLength: 500,
            onSearch: loading ? null : search,
          ),
        ),
        Wrap(
          spacing: 8,
          children: [
            for (final option in {
              null: '全部',
              'short': '短期',
              'long': '长期',
            }.entries)
              ChoiceChip(
                label: Text(option.value),
                selected: layer == option.key,
                onSelected: (_) {
                  layer = option.key;
                  load();
                },
              ),
            FilterChip(
              label: const Text('语义联想'),
              tooltip: '由服务端本地模型比对记忆，默认不保存向量。可通过右上角设置索引。',
              selected: semantic,
              onSelected: loading
                  ? null
                  : (value) {
                      setState(() => semantic = value);
                      search();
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
        BusyLine(active: loading),
        if (error != null)
          TextButton(onPressed: () => load(), child: Text('$error · 重试')),
        Expanded(
          child:
              rows.isEmpty &&
                  !loading &&
                  error == null &&
                  semanticStatus == null
              ? const Center(child: Text('暂无符合条件的记忆'))
              : ListView(
                  children: [
                    if (semanticStatus != null) ...[
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(switch (semanticStatus) {
                          'local' when related.isNotEmpty =>
                            '可能相关 · 仅供查找，请核对原始记录',
                          'local' || 'empty' => '暂无额外的相关记忆',
                          'busy' => '语义搜索繁忙，已保留关键词结果',
                          _ => '本地语义模型不可用，已保留关键词结果',
                        }),
                      ),
                      for (final row in related) memoryTile(row),
                      const Divider(),
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          rows.isEmpty
                              ? '暂无关键词结果'
                              : semanticStatus == 'local'
                              ? '关键词结果 · 首屏结合语义排序'
                              : '关键词结果',
                        ),
                      ),
                    ],
                    for (final row in rows) memoryTile(row),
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
