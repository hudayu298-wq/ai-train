import 'dart:convert';

import 'auth/session.dart';
import 'request_id.dart';

const portionLabels = {
  'unknown': '未注明',
  'weighed': '厨房秤称重',
  'estimated': '自行估算',
  'label': '包装标签',
};

class MealPart {
  const MealPart(this.id, this.name, this.grams, this.source);
  final String id, name, source;
  final double grams;

  Map<String, dynamic> toJson() => {
    'food_id': id,
    'grams': grams,
    'portion_source': source,
  };
}

/// No automatic submission, including on restore.
class MealDraft {
  final parts = <MealPart>[];
  String? day;
  Map<String, dynamic>? pending;

  final key = authSession.mealKey;
  bool restored = false;
  Future<void> persist(String type, String? revision) async {
    if (key == null || !restored || revision == null) return;
    final data = parts.isEmpty && pending == null
        ? null
        : jsonEncode({
            'revision': revision,
            'day': pending?['day'] ?? day,
            'type': type,
            'pending': pending,
            'parts': [
              for (final p in parts) {...p.toJson(), 'name': p.name},
            ],
          });
    await authSession.storeMeal(key!, data);
  }

  Future<String?> restore(String today, String? revision, List records) async {
    if (restored || key == null || revision == null) return null;
    final raw = await authSession.storage.read(key: key!);
    if (key != authSession.mealKey) return null;
    restored = true;
    if (raw == null) return null;
    final data = jsonDecode(raw) as Map;
    if (data['day'] != today || data['revision'] != revision) {
      await authSession.storeMeal(key!, null);
      return null;
    }
    final loaded = [
      for (final p in data['parts'])
        MealPart(
          p['food_id'],
          p['name'],
          (p['grams'] as num).toDouble(),
          p['portion_source'],
        ),
    ];
    pending = data['pending'] as Map<String, dynamic>?;
    if (savedIn(records)) {
      clear();
      await authSession.storeMeal(key!, null);
      return null;
    }
    day = today;
    parts.addAll(loaded);
    return data['type'];
  }

  void add(MealPart part, String today) {
    if (parts.length >= 20) throw Exception('一餐最多添加 20 项食物');
    if (parts.isEmpty) day = today;
    if (today != day) throw Exception('日期已变化，请清空后重新核对这一餐');
    parts.add(part);
  }

  void prepare(String today, String type, {MealPart? single}) {
    if (pending != null) return;
    if (single == null && (parts.isEmpty || day != today)) {
      throw Exception('请清空草稿后重新核对当天食物');
    }
    final id = newRequestId();
    pending = {
      'day': today,
      'meal_type': type,
      'request_id': id,
      if (single != null)
        ...single.toJson()
      else ...{
        'confirmed': true,
        'items': parts.map((p) => p.toJson()).toList(),
      },
    };
  }

  bool savedIn(List<dynamic> records) {
    final request = pending;
    if (request == null) return false;
    final id = request['request_id'];
    final ids = records.map((r) => r['request_id']).toSet();
    final items = request['items'] as List?;
    if (items == null) return ids.contains(id);
    return items.indexed.every((item) => ids.contains('mix-$id-${item.$1}'));
  }

  void clear() {
    pending = null;
    parts.clear();
    day = null;
  }
}
