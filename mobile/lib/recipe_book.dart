import 'package:flutter/material.dart';

import 'meal_draft.dart';
import 'profile_setup.dart';
import 'request_id.dart';
import 'ui_components.dart';

class LabelForm extends StatefulWidget {
  const LabelForm({super.key, required this.request});
  final FitnessRequest request;
  @override
  State<LabelForm> createState() => _LabelFormState();
}

class _LabelFormState extends State<LabelForm> {
  final values = <String, String>{};
  String unit = 'kJ';
  String? error;
  bool saving = false, confirmed = false;
  Future<void> submit() async {
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final data = <String, dynamic>{
        'name': values['name']?.trim(),
        'energy_unit': unit,
        'confirmed_per_100g': confirmed,
      };
      if ((data['name'] ?? '').isEmpty) throw Exception('请填写品牌和品名');
      for (final key in ['energy', 'protein', 'fat', 'carbs']) {
        final value = double.tryParse(values[key] ?? '');
        if (value == null || !value.isFinite || value < 0) {
          throw Exception('请逐项核对标签上的数字，缺失值不能当作零');
        }
        data[key] = value;
      }
      final result = await widget.request('/nutrition/labels', 'POST', data);
      if (mounted) Navigator.pop(context, result['id'] as String);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = '$e';
          saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('录入包装标签')),
    body: ListView(
      padding: readingInsets(context),
      children: [
        const Text('仅录入包装上明确标注的每 100 克数据。每份、每 100 毫升和冲调后数据不适用。'),
        Wrap(
          spacing: 8,
          children: [
            for (final u in ['kJ', 'kcal'])
              ChoiceChip(
                label: Text(u),
                selected: unit == u,
                onSelected: saving
                    ? null
                    : (_) => setState(() {
                        unit = u;
                        confirmed = false;
                      }),
              ),
          ],
        ),
        for (final field in {
          'name': '品牌与品名',
          'energy': '能量（$unit）',
          'protein': '蛋白质（克）',
          'fat': '脂肪（克）',
          'carbs': '碳水化合物（克）',
        }.entries)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: TextFormField(
              enabled: !saving,
              decoration: InputDecoration(labelText: field.value),
              keyboardType: field.key == 'name'
                  ? TextInputType.text
                  : const TextInputType.numberWithOptions(decimal: true),
              onChanged: (v) => setState(() {
                values[field.key] = v;
                confirmed = false;
              }),
            ),
          ),
        CheckboxListTile(
          value: confirmed,
          onChanged: saving
              ? null
              : (v) => setState(() => confirmed = v == true),
          title: const Text('已对照包装核实每 100 克的数值与能量单位'),
        ),
        if (error != null) Text(error!),
        FilledButton(
          onPressed: saving || !confirmed ? null : submit,
          child: const Text('保存到本人食物库'),
        ),
        const Text('不会自动记录饮食。'),
      ],
    ),
  );
}

class RecipeBook extends StatefulWidget {
  const RecipeBook({
    super.key,
    required this.request,
    required this.parts,
    required this.foods,
  });
  final FitnessRequest request;
  final List<MealPart> parts;
  final Map<String, String> foods;
  @override
  State<RecipeBook> createState() => _RecipeBookState();
}

class _RecipeBookState extends State<RecipeBook> {
  List recipes = [];
  final nameInput = TextEditingController();
  @override
  void dispose() {
    nameInput.dispose();
    super.dispose();
  }

  bool busy = false;
  String unit = '份', name = '', amount = '1', attempt = newRequestId();
  String? error;
  String cooked = '', consumed = '';
  double? get yieldGrams => double.tryParse(cooked.trim());
  bool get validYield =>
      cooked.trim().isEmpty ||
      (yieldGrams != null && yieldGrams! > 0 && yieldGrams! <= 60000);
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load([
    String method = 'GET',
    String suffix = '',
    Object? body,
  ]) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final data = await widget.request(
        '/nutrition/recipes$suffix',
        method,
        body,
      );
      if (!mounted) return;
      if (method == 'GET') {
        recipes = data as List;
      }
      if (method == 'POST') {
        recipes.removeWhere((r) => r['id'] == data['id']);
        recipes.insert(0, data);
        nameInput.clear();
        name = '';
        attempt = newRequestId();
      }
      if (method == 'DELETE') {
        recipes.removeWhere((r) => '/${r['id']}' == suffix);
      }
    } catch (e) {
      if (mounted) error = '$e';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  List<MealPart>? scaled(Map recipe) {
    final byWeight =
        recipe['cooked_grams'] != null && consumed.trim().isNotEmpty;
    final n = byWeight
        ? (double.tryParse(consumed) ?? double.nan) /
              (recipe['cooked_grams'] as num)
        : double.tryParse(amount);
    if (byWeight && n! > 1) return null;
    if (n == null || !n.isFinite || n <= 0) return null;
    final result = <MealPart>[];
    for (final item in recipe['items']) {
      final id = item['food_id'];
      final title = widget.foods[id];
      final grams = (item['grams'] as num).toDouble() * n;
      if (title == null || grams > 3000 || grams < 0.1) return null;
      result.add(MealPart(id, title, (grams * 10).round() / 10, 'estimated'));
    }
    return result;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('我的配方')),
    body: AppContent(
      maxWidth: 640,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('按你实际称过的重量定义一碗、一杯或一份。配方只保存食物和份量，不记录进食。'),
          if (widget.parts.isNotEmpty) ...[
            TextField(
              controller: nameInput,
              enabled: !busy,
              maxLength: 60,
              decoration: const InputDecoration(labelText: '配方名，如家常鸡蛋面'),
              onChanged: (v) => setState(() {
                name = v.trim();
                attempt = newRequestId();
              }),
            ),
            Wrap(
              spacing: 6,
              children: [
                for (final u in ['份', '碗', '杯', '勺', '个'])
                  ChoiceChip(
                    label: Text('一$u'),
                    selected: unit == u,
                    onSelected: busy
                        ? null
                        : (_) => setState(() {
                            unit = u;
                            attempt = newRequestId();
                          }),
                  ),
              ],
            ),
            Text(widget.parts.map((p) => '${p.name} ${p.grams}g').join(' · ')),
            TextFormField(
              enabled: !busy,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: '整份成品实称克重（可选）',
                errorText: validYield ? null : '请填写大于零且不超过 60000 克的重量',
              ),
              onChanged: (v) => setState(() {
                cooked = v;
                attempt = newRequestId();
              }),
            ),
            const Text('适合家常菜整锅分餐。称量不含容器的成品，按均匀混合估算。'),
            FilledButton(
              onPressed: busy || name.isEmpty || !validYield
                  ? null
                  : () => load('POST', '', {
                      'request_id': attempt,
                      'name': name,
                      'unit': unit,
                      if (yieldGrams != null) 'cooked_grams': yieldGrams,
                      'items': [
                        for (final p in widget.parts)
                          {...p.toJson(), 'portion_source': 'estimated'},
                      ],
                    }),
              child: Text('将上方清单保存为一$unit'),
            ),
          ] else
            const Text('在饮食页面加入食物后，可在这里保存为常用配方。'),
          const Divider(height: 32),
          BusyLine(active: busy),
          if (error != null)
            TextButton(
              onPressed: busy ? null : () => load(),
              child: Text('$error · 刷新列表'),
            ),
          if (recipes.isNotEmpty)
            TextFormField(
              initialValue: '1',
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(labelText: '本次用量倍数，如 0.5 或 2'),
              onChanged: (v) => setState(() => amount = v),
            ),
          if (recipes.any((r) => r['cooked_grams'] != null))
            TextFormField(
              decoration: const InputDecoration(
                labelText: '本次分餐克重（填后优先于倍数）',
                helperText: '仅用于有成品重量的配方，不超过整份重量',
              ),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (v) => setState(() => consumed = v),
            ),
          for (final r in recipes) tile(r),
        ],
      ),
    ),
  );

  Widget tile(Map r) {
    final items = scaled(r);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              r['cooked_grams'] != null && consumed.trim().isNotEmpty
                  ? "${r['name']} · $consumed / ${r['cooked_grams']} 克"
                  : "${r['name']} · $amount${r['unit']}",
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(
              items?.map((p) => '${p.name} ${p.grams}g').join(' · ') ??
                  '请检查用量范围或食物是否已下架',
            ),
            Wrap(
              children: [
                TextButton(
                  onPressed: busy || items == null
                      ? null
                      : () => Navigator.pop(context, items),
                  child: const Text('按估算份量加入草稿'),
                ),
                TextButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final ok = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: Text("删除配方「${r['name']}」？"),
                              content: const Text('已记录的餐食不受影响。'),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx, false),
                                  child: const Text('取消'),
                                ),
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx, true),
                                  child: const Text('删除'),
                                ),
                              ],
                            ),
                          );
                          if (mounted && ok == true) {
                            await load('DELETE', "/${r['id']}");
                          }
                        },
                  child: const Text('删除'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
