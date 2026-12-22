import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../api_failure.dart';

// Web is served below /app/, while API and assets live at the origin root.
String resolveApiBase(String configured, Uri? webPage) {
  if (configured.isNotEmpty) return configured.replaceFirst(RegExp(r'/+$'), '');
  return webPage?.origin ?? 'http://127.0.0.1:8000';
}

final apiBase = resolveApiBase(
  const String.fromEnvironment('API_BASE'),
  kIsWeb ? Uri.base : null,
);
var authSession = AuthSession();

class AuthSession extends ChangeNotifier {
  AuthSession({http.Client? client, FlutterSecureStorage? storage})
    : client = client ?? http.Client(),
      storage = storage ?? const FlutterSecureStorage();
  final http.Client client;
  final FlutterSecureStorage storage;
  Map<String, dynamic>? user;
  String? _access, _refresh;
  DateTime _expiry = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void>? _refreshing;
  int _generation = 0;
  bool ready = false;
  String? restoreError;
  String? get mealKey =>
      kIsWeb || user?['id'] == null ? null : 'meal.v1.$apiBase.${user!['id']}';
  Future<void>? _mealQueue;
  Future<void> storeMeal(String key, String? data) {
    final task = (_mealQueue ?? Future<void>.value()).then((_) async {
      if (data == null) {
        await storage.delete(key: key);
      } else if (key == mealKey) {
        await storage.write(key: key, value: data);
      }
    });
    _mealQueue = task.catchError((Object _) {});
    return task;
  }

  String? get workoutKey =>
      user?['id'] == null ? _offlineKey : 'workout.v2.$apiBase.${user!['id']}';
  int get sessionGeneration => _generation;
  String? _webWorkout;
  Future<void>? _workoutWrites;

  Future<String?> readWorkout(String key, int generation) async {
    await _workoutWrites;
    if (key != workoutKey || generation != _generation) {
      throw Exception('登录状态已变化');
    }
    final raw = kIsWeb ? _webWorkout : await storage.read(key: key);
    if (key != workoutKey || generation != _generation) {
      throw Exception('登录状态已变化');
    }
    return raw;
  }

  Future<void> storeWorkout(String key, int generation, String? data) {
    final task = (_workoutWrites ?? Future<void>.value()).then((_) async {
      if (data != null && (key != workoutKey || generation != _generation)) {
        throw Exception('登录状态已变化');
      }
      if (kIsWeb) {
        _webWorkout = data;
      } else if (data == null) {
        await storage.delete(key: key);
      } else {
        await storage.write(key: key, value: data);
      }
    });
    _workoutWrites = task.catchError((Object _) {});
    return task;
  }

  String? _offlineKey;
  Map<String, Map<String, dynamic>>? offlineExercises;
  String get _index => 'offline.catalog.v1.$apiBase';
  String get _binding => sha256.convert(utf8.encode(_refresh!)).toString();

  Future<void>? _catalogWrites;
  Future<void> _serializeCatalog(Future<void> Function() operation) {
    final task = (_catalogWrites ?? Future<void>.value()).then(
      (_) => operation(),
    );
    _catalogWrites = task.catchError((Object _) {});
    return task;
  }

  Map<String, dynamic>? _training;
  Map<String, dynamic>? get offlineTraining {
    final data = _training;
    if (offlineExercises == null || data == null || !_valid(data)) return null;
    return data;
  }

  bool _valid(Map data) =>
      DateTime.now().millisecondsSinceEpoch <
      (data['saved'] as int) + const Duration(days: 7).inMilliseconds;

  Future<void> cacheExercises(
    Map<String, Map<String, dynamic>> exercises, {
    Map<String, dynamic>? snapshot,
    String? revision,
  }) async {
    if (kIsWeb ||
        workoutKey == null ||
        user == null ||
        _refresh == null ||
        exercises.isEmpty) {
      if (snapshot != null) throw Exception('请先登录并载入动作目录');
      return;
    }
    final generation = _generation, owner = workoutKey;
    await _serializeCatalog(() async {
      final raw = await storage.read(key: _index);
      if (generation != _generation ||
          owner != workoutKey ||
          _refresh == null) {
        throw Exception('登录状态已变化');
      }
      final old = raw == null ? null : jsonDecode(raw) as Map;
      final previous = old?['training'] as Map?;
      final keep =
          previous != null &&
          old?['owner'] == owner &&
          old?['binding'] == _binding &&
          _valid(previous);
      await storage.write(
        key: _index,
        value: jsonEncode({
          'binding': _binding,
          'owner': owner,
          'until': DateTime.now()
              .add(const Duration(days: 7))
              .millisecondsSinceEpoch,
          if (snapshot != null)
            'training': {...snapshot, 'revision': revision}
          else if (keep)
            'training': previous,
          'items': {
            for (final e in exercises.entries)
              e.key: {
                for (final field in [
                  'name',
                  'movement_pattern',
                  'weight_basis',
                ])
                  field: e.value[field],
              },
          },
        }),
      );
    });
  }

  Future<void> clearTraining({String? unlessRevision}) {
    if (kIsWeb) return Future.value();
    final owner = workoutKey;
    _training = null;
    return _serializeCatalog(() async {
      final raw = await storage.read(key: _index);
      if (raw == null) return;
      final data = jsonDecode(raw) as Map;
      if (data['owner'] != owner || data['training'] == null) return;
      if (unlessRevision != null &&
          data['training']['revision'] == unlessRevision) {
        return;
      }
      data.remove('training');
      await storage.write(key: _index, value: jsonEncode(data));
    });
  }

  Future<void> _offline() async {
    final raw = await storage.read(key: _index);
    if (raw == null || _refresh == null || user != null) return;
    final data = jsonDecode(raw) as Map;
    if (data['binding'] != _binding ||
        data['until'] <= DateTime.now().millisecondsSinceEpoch) {
      return;
    }
    offlineExercises = Map<String, Map<String, dynamic>>.from(data['items']);
    _offlineKey = data['owner'] as String;
    _training = data['training'] as Map<String, dynamic>?;
  }

  int editors = 0;
  Future<void>? _sync;
  Future<void> syncWorkouts() =>
      _sync ??= _drain().whenComplete(() => _sync = null);
  Future<void> _drain() async {
    final key = workoutKey, generation = _generation;
    if (key == null || user == null || editors > 0) return;
    for (var i = 0; i < 10; i++) {
      final raw = await readWorkout(key, generation);
      if (raw == null || editors > 0) return;
      final draft = jsonDecode(raw) as Map;
      final queue = draft['queue'] as List?;
      if (queue == null || queue.isEmpty) return;
      final item = queue.first as Map;
      final id = item['request_id'];
      if (id is! String || id.isEmpty) return;
      if ((draft['conflicts'] as List? ?? []).contains(id)) return;
      final dynamic response;
      try {
        response = await request(
          '/workouts',
          method: 'POST',
          body: item,
        ).timeout(const Duration(seconds: 40));
      } on ApiFailure catch (e) {
        if (e.status != 409) rethrow;
        if (await readWorkout(key, generation) != raw || editors > 0) return;
        draft['conflicts'] = [...?draft['conflicts'] as List?, id];
        await storeWorkout(key, generation, jsonEncode(draft));
        return;
      }
      if (response is! Map || response['id'] != 'workout-$id') return;
      if (await readWorkout(key, generation) != raw || editors > 0) return;
      queue.removeAt(0);
      await storeWorkout(key, generation, jsonEncode(draft));
    }
  }

  String get _key => 'liftlab.refresh.v1.$apiBase';

  Future<Map<String, dynamic>> publicPost(
    String path,
    Map<String, dynamic> body,
  ) async {
    final response = await client
        .post(
          Uri.parse('$apiBase/api$path'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 40));
    return decode(response);
  }

  Map<String, dynamic> decode(http.Response response) {
    final dynamic data;
    try {
      data = jsonDecode(utf8.decode(response.bodyBytes));
    } catch (_) {
      throw Exception('服务响应异常，请稍后重试');
    }
    if (response.statusCode >= 400) {
      throw Exception(
        data is Map && data['detail'] is String ? data['detail'] : '请求失败，请检查输入',
      );
    }
    return Map<String, dynamic>.from(data as Map);
  }

  Future<void> restore() async {
    _training = null;
    _offlineKey = null;
    offlineExercises = null;
    try {
      // Browser preview deliberately keeps refresh credentials in memory only.
      _refresh = kIsWeb ? null : await storage.read(key: _key);
      if (_refresh != null) {
        try {
          await _rotate();
        } on http.ClientException {
          await _offline();
        } on TimeoutException {
          await _offline();
        }
      }
    } catch (_) {
      restoreError = '自动登录暂不可用，请重新登录';
    } finally {
      ready = true;
      notifyListeners();
    }
  }

  Future<void> accept(
    Map<String, dynamic> result, {
    bool refreshed = false,
  }) async {
    final previousBinding = refreshed && _refresh != null ? _binding : null;
    _training = null;
    _offlineKey = null;
    offlineExercises = null;
    if (!refreshed) _generation++;
    _access = result['access_token'] as String;
    _refresh = result['refresh_token'] as String;
    _expiry = DateTime.now().add(
      Duration(seconds: result['expires_in'] as int),
    );
    user = Map<String, dynamic>.from(result['user']);
    ready = true;
    if (!kIsWeb) {
      try {
        await storage.write(key: _key, value: _refresh);
      } catch (_) {
        await clear();
        throw Exception('无法安全保存登录状态，请检查设备安全存储');
      }
    }
    if (!kIsWeb && previousBinding != null) {
      try {
        await _serializeCatalog(() async {
          final raw = await storage.read(key: _index);
          if (raw != null && _refresh != null) {
            final data = jsonDecode(raw) as Map;
            if (data['owner'] == workoutKey &&
                data['binding'] == previousBinding) {
              data['binding'] = _binding;
              await storage.write(key: _index, value: jsonEncode(data));
            }
          }
        });
      } catch (_) {
        /* A stale cache is rejected at offline startup. */
      }
    }
    notifyListeners();
  }

  Future<void> _rotate() async {
    final generation = _generation;
    final token = _refresh;
    if (token == null) throw Exception('请先登录');
    try {
      final response = await client
          .post(
            Uri.parse('$apiBase/api/auth/refresh'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'refresh_token': token}),
          )
          .timeout(const Duration(seconds: 20));
      if (generation != _generation) throw Exception('登录状态已变化');
      if (response.statusCode == 401) {
        await clear();
        throw Exception('登录已失效，请重新登录');
      }
      final result = decode(response);
      await accept(result, refreshed: true);
    } catch (_) {
      rethrow;
    }
  }

  Future<void> ensureAccess() async {
    if (_access != null &&
        _expiry.isAfter(DateTime.now().add(const Duration(seconds: 60)))) {
      return;
    }
    if (_refreshing != null) return _refreshing!;
    final pending = _rotate();
    _refreshing = pending;
    try {
      await pending;
    } finally {
      if (identical(_refreshing, pending)) _refreshing = null;
    }
  }

  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final generation = _generation;
    await ensureAccess();
    if (generation != _generation) throw Exception('登录状态已变化，请重新操作');
    request.headers['Authorization'] = 'Bearer $_access';
    final response = await client.send(request);
    if (generation != _generation) throw Exception('登录状态已变化，请重新操作');
    if (response.statusCode == 401) {
      await clear();
      throw Exception('登录已失效，请重新登录');
    }
    // Mutating and billable requests are never automatically replayed.
    return response;
  }

  Future<dynamic> request(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    final request = http.Request(method, Uri.parse('$apiBase/api$path'));
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final response = await http.Response.fromStream(await send(request))
        .timeout(const Duration(seconds: 30));
    final data = jsonDecode(utf8.decode(response.bodyBytes));
    if (response.statusCode >= 400) {
      throw ApiFailure(
        response.statusCode,
        data['detail'] is String ? data['detail'] : '请求失败',
      );
    }
    return data;
  }

  Future<void> logout({bool all = false}) async {
    // If revocation fails, retain the session so the user can retry; don't imply server logout succeeded.
    await request(all ? '/auth/logout-all' : '/auth/logout', method: 'POST');
    await clear();
  }

  Future<void> clear() async {
    final draft = mealKey;
    final workout = workoutKey;
    _generation++;
    _training = null;
    _offlineKey = null;
    offlineExercises = null;
    _access = _refresh = null;
    user = null;
    try {
      await Future.wait([
        if (!kIsWeb) storage.delete(key: _key),
        if (!kIsWeb) _serializeCatalog(() => storage.delete(key: _index)),
        if (draft != null) storeMeal(draft, null),
        if (workout != null) storeWorkout(workout, _generation, null),
      ]);
    } finally {
      notifyListeners();
    }
  }
}
