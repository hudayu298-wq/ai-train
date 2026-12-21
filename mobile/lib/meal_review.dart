import 'package:flutter/material.dart';

import 'meal_draft.dart';
import 'profile_setup.dart';
import 'ui_components.dart';

String foodState(dynamic value) => switch (value) {
  'raw' => '生重',
  'cooked' => '熟重',
  'prepared' => '制备后',
  _ => '请核对包装或食物状态',
};

class _Candidate {
  _Candidate(this.item, this.food)
    : grams = TextEditingController(
        text: food == null ? '' : item['estimated_grams']?.toString() ?? '',
      );
  final Map item;
  Map? food;
  final TextEditingController grams;
  bool checked = false;
  double? get amount {
    final value = double.tryParse(grams.text.trim());
    return value != null && value.isFinite && value > 0 && value <= 3000
        ? value
        : null;
  }
}

class MealReview extends StatefulWidget {
  const MealReview({
    super.key,
    required this.day,
    required this.foods,
    required this.candidates,
    required this.existing,
    required this.request,
  });
  final String day;
  final List foods, candidates;
  final List<MealPart> existing;
  final FitnessRequest request;
  @override
  State<MealReview> createState() => _MealReviewState();
}

class _MealReviewState extends State<MealReview> {
  late final rows = [
    for (final item in widget.candidates)
      _Candidate(
        item,
        widget.foods.where((f) => f['id'] == item['food_id']).firstOrNull,
      ),
  ];
  bool busy = false;
  String? error;
  Map? result;

  @override
  void dispose() {
    for (final row in rows) {
      row.grams.dispose();
    }
    super.dispose();
  }

  List<MealPart> get selected => [
    for (final r in rows)
      if (r.checked)
        MealPart(r.food!['id'], r.food!['name'], r.amount!, 'estimated'),
  ];

  void changed(_Candidate row, {bool checked = false}) {
    setState(() {
      row.checked = checked;
      result = null;
      error = null;
    });
  }

  Future<void> choose(_Candidate row) async {
    final food = await showDialog<Map>(
      context: context,
      builder: (_) => _FoodSearch(foods: widget.foods),
    );
    if (!mounted || food == null) return;
    if (row.food?['id'] != food['id']) row.grams.clear();
    row.food = food;
    changed(row);
  }

  Future<void> preview() async {
    final added = selected;
    final parts = [...widget.existing, ...added];
    if (parts.length > 20) {
      setState(() => error = '合并后超过 20 项，请减少勾选。');
      return;
    }
    setState(() {
      busy = true;
      error = null;
      result = null;
    });
    try {
      final value = await widget.request('/nutrition/preview', 'POST', {
        'day': widget.day,
        'items': parts.map((p) => p.toJson()).toList(),
      }) as Map;
      if (!mounted) return;
      if (value['day'] != widget.day) throw Exception('日期已变化，请重新核对。');
      result = value;
    } catch (e) {
      error = e.toString().replaceFirst('Exception: ', '');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget candidate(_Candidate row) {
    final item = row.item, food = row.food;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              "${item['label']} · ${item['confidence'] == 'medium' ? '中等把握' : '把握较低'}",
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(item['uncertainty']),
            for (final warning in item['warnings'] ?? [])
              InfoStrip(warning, warning: true),
            OutlinedButton.icon(
              onPressed: busy ? null : () => choose(row),
              icon: const Icon(Icons.search),
              label: Text(
                food == null
                    ? '手动匹配食物'
                    : "${food['name']} · ${foodState(food['state'])} · 更换",
              ),
            ),
            if (food != null) ...[
              if (food['source_label'] != null) Text(food['source_label']),
              TextField(
                controller: row.grams,
                enabled: !busy,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: '可食重量 / g',
                  errorText: row.amount == null
                      ? '请输入大于 0 且不超过 3000 的克重'
                      : null,
                ),
                onChanged: (_) => changed(row),
              ),
              if ((food['portion_options'] as List? ?? []).isNotEmpty)
                Wrap(
                  spacing: 6,
                  children: [
                    for (final option in food['portion_options'])
                      ActionChip(
                        label: Text(
                          "${option['label']} · ${option['grams']} g",
                        ),
                        onPressed: busy
                            ? null
                            : () {
                                row.grams.text = option['grams'].toString();
                                changed(row);
                              },
                      ),
                  ],
                ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('已核对食物、生熟状态与份量'),
                value: row.checked,
                onChanged: busy || row.amount == null
                    ? null
                    : (v) => changed(row, checked: v == true),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String nutrients(Map m) =>
      "${m['kcal']} kcal · 蛋白质 ${m['protein']} g · 脂肪 ${m['fat']} g · 碳水 ${m['carbs']} g";

  @override
  Widget build(BuildContext context) {
    final number = rows.where((r) => r.checked).length;
    final canPreview = rows.isEmpty ? widget.existing.isNotEmpty : number > 0;
    return Scaffold(
      appBar: AppBar(title: Text(rows.isEmpty ? '清单营养预览' : '逐项核对餐照')),
      body: ListView(
        padding: readingInsets(context),
        children: [
          Text("${widget.day} · 原清单 ${widget.existing.length} 项"),
          if (rows.isNotEmpty)
            const Text('仅加入已勾选的食物。换食物后请重填重量。照片份量按估算处理，注意补录遗漏的油、酱料和配菜。'),
          for (final row in rows) candidate(row),
          if (error != null) InfoStrip(error!, warning: true),
          if (busy) const LinearProgressIndicator(),
          if (result == null)
            FilledButton(
              onPressed: busy || !canPreview ? null : preview,
              child: Text('预览整餐（${number + widget.existing.length} 项）'),
            ),
          if (result case final Map data) ...[
            const SectionHeading('整餐预览', icon: Icons.restaurant_outlined),
            for (final item in data['items'])
              Text(
                "${item['name']} · ${item['grams']} g · ${item['nutrients']['kcal']} kcal",
              ),
            const Divider(),
            Text(
              nutrients(data['totals']),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            const Text('如果保存，今日累计'),
            Text(nutrients(data['projected'])),
            if (data['target'] is Map)
              Text("今日参考目标：${nutrients(data['target'])}"),
            if (data['uncertain'] > 0)
              Text("${data['uncertain']} 项为估算或份量来源未明确，不能用于自动校准。"),
            const Text('尚未写入饮食日记。今日累计只包含已记录饮食和本清单。'),
            if (number > 0)
              FilledButton(
                onPressed: () => Navigator.pop(context, selected),
                child: Text('将 $number 项加入清单'),
              )
            else
              OutlinedButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('返回清单'),
              ),
          ],
        ],
      ),
    );
  }
}

class _FoodSearch extends StatefulWidget {
  const _FoodSearch({required this.foods});
  final List foods;
  @override
  State<_FoodSearch> createState() => _FoodSearchState();
}

class _FoodSearchState extends State<_FoodSearch> {
  String query = '';
  @override
  Widget build(BuildContext context) {
    final options = widget.foods
        .where(
          (f) => [
            f['name'],
            ...?f['aliases'],
          ].any((s) => s.toString().toLowerCase().contains(query)),
        )
        .toList();
    return AlertDialog(
      title: const Text('选择食物与状态'),
      content: SizedBox(
        width: 440,
        height: 350,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(labelText: '搜索食物名称或别名'),
              onChanged: (v) => setState(() => query = v.trim().toLowerCase()),
            ),
            if (options.isEmpty) const Text('没有匹配项，可返回手动录入。'),
            Expanded(
              child: ListView.builder(
                itemCount: options.length,
                itemBuilder: (_, i) {
                  final f = options[i];
                  return ListTile(
                    title: Text(f['name']),
                    subtitle: Text(foodState(f['state'])),
                    onTap: () => Navigator.pop(context, f),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ],
    );
  }
}
