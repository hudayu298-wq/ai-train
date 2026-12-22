import 'package:flutter/material.dart';

import 'ui_components.dart';

class CoachResources extends StatefulWidget {
  const CoachResources({super.key, required this.load, this.available});
  final Future<dynamic> Function(bool differentEquipment) load;
  final Set<String>? available;

  @override
  State<CoachResources> createState() => _CoachResourcesState();
}

class _CoachResourcesState extends State<CoachResources>
    with WidgetsBindingObserver {
  Map? data;
  bool hidden = false, failed = false, different = false;
  int epoch = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh();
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
        epoch++;
        hidden = true;
        data = null;
      });
    } else if (hidden && state == AppLifecycleState.resumed) {
      hidden = false;
      refresh();
    }
  }

  Future<void> refresh() async {
    final token = ++epoch;
    setState(() {
      failed = false;
      data = null;
    });
    try {
      final result = await widget.load(different) as Map;
      if (mounted && token == epoch) setState(() => data = result);
    } catch (_) {
      if (mounted && token == epoch) setState(() => failed = true);
    }
  }

  List<Widget> alternatives(Map view) {
    final options = (view['items'] as List)
        .where((e) => widget.available!.contains(e['id']))
        .toList();
    return [
      Text(
        "${view['name']} · ${view['pattern'] ?? '未分类'}",
        style: Theme.of(context).textTheme.titleLarge,
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('只看不同主器械'),
        value: different,
        onChanged: (value) {
          different = value;
          refresh();
        },
      ),
      InfoStrip(view['note'], warning: options.isEmpty),
      if (options.isEmpty && (view['items'] as List).isNotEmpty)
        const Text('候选动作不在当前可用目录，请刷新动作库。'),
      for (final e in options)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(e['name'], style: Theme.of(context).textTheme.titleMedium),
                Text(
                  "${e['equipment']}${e['familiar'] == true ? ' · 近 12 周练过' : ''}",
                ),
                Text("共同主练 · ${(e['shared_muscles'] as List).join('、')}"),
                if ((e['shared_actions'] as List).isNotEmpty)
                  Text("共同关节动作 · ${(e['shared_actions'] as List).join('、')}"),
                Text(e['weight_basis']),
                if (e['guide'] case final Map guide)
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text(guide['title']),
                    expandedCrossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final cue in guide['setup']) Text('• $cue'),
                      for (final limit in guide['limitations']) Text(limit),
                      Text(guide['citation_id']),
                    ],
                  ),
                OutlinedButton(
                  onPressed: () => Navigator.pop(context, e['id'] as String),
                  child: const Text('选入编辑区并清空重量'),
                ),
              ],
            ),
          ),
        ),
    ];
  }

  List<Widget> fuel(Map view) => [
    Text(
      "${view['day']} · ${view['trained'] ? '已有训练记录' : '暂无训练记录'}",
      style: Theme.of(context).textTheme.titleMedium,
    ),
    const SizedBox(height: 12),
    InfoStrip(view['advice']),
    if (view['macros'] case final Map macros) ...[
      const SizedBox(height: 14),
      const SectionHeading('已记录量与全天目标', icon: Icons.restaurant_outlined),
      for (final key in ['protein', 'carbs'])
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(key == 'protein' ? '蛋白质' : '碳水化合物'),
          subtitle: Text(
            "${macros[key]['consumed']} g / ${macros[key]['target']} g · 距目标 ${macros[key]['remaining']} g",
          ),
        ),
    ],
    const SizedBox(height: 12),
    Text(view['note']),
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.available == null ? '训练日饮食' : '可替代动作'),
      actions: [
        IconButton(
          tooltip: '重新核对',
          onPressed: hidden ? null : refresh,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: ListView(
      padding: readingInsets(context),
      children: [
        if (failed && !hidden)
          TextButton(onPressed: refresh, child: const Text('暂时无法读取，点击重试'))
        else if (data == null)
          const LinearProgressIndicator()
        else ...[
          if (widget.available == null)
            ...fuel(data!)
          else
            ...alternatives(data!),
          const Divider(height: 28),
          if ((data!['principles'] as List? ?? []).isEmpty)
            const Text('暂无可用的相关知识依据。')
          else
            const SectionHeading('相关知识依据', icon: Icons.menu_book_outlined),
          for (final p in data!['principles'] ?? [])
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text(p['title']),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(p['summary']),
                Text("来源 · ${(p['sources'] as List).join('、')}"),
                Text(p['limitations']),
                Text(p['id']),
              ],
            ),
        ],
      ],
    ),
  );
}
