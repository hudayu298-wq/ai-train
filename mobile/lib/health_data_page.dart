import 'dart:async';
import 'dart:convert';

import 'api_failure.dart';
import 'auth/session.dart';

import 'package:http/http.dart' as http;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'profile_setup.dart';
import 'recovery_assessment.dart';
import 'ui_components.dart';

Future<String> syncHealthBatch({
  required FitnessRequest request,
  required List<Map> records,
  required String revision,
  required Future<bool> Function() allowed,
}) async {
  // A lost response may mean a committed write. Reconcile before one retry.
  for (var attempt = 0; attempt < 2; attempt++) {
    if (!await allowed()) throw Exception('读取权限或页面状态已变化，请重新核对');
    try {
      final response = await request('/health-data/import', 'POST', {
        'records': records,
        'expected_revision': revision,
      });
      return response['revision'] as String;
    } catch (e) {
      final transient =
          e is TimeoutException ||
          e is http.ClientException ||
          (e is ApiFailure && [502, 503, 504].contains(e.status));
      if (attempt > 0 || !transient) rethrow;
      if (!await allowed()) throw Exception('权限变化，已停止重试');
      final state = await request('/health-data/import-state', 'GET', null);
      if (state['revision'] != revision) throw Exception('来源或授权已变化，请重新导入核对');
      final known = state['known'] as Map;
      final remaining = <Map>[];
      for (final row in records) {
        final saved = known[row['external_id']];
        if (saved == null ||
            DateTime.parse(saved)
                .isBefore(DateTime.parse(row['source_updated_at']))) {
          remaining.add(row);
        } else if (!DateTime.parse(saved)
            .isAtSameMomentAs(DateTime.parse(row['source_updated_at']))) {
          throw Exception('检测到更新版本，已停止重试');
        }
      }
      if (remaining.isEmpty) return revision;
      records = remaining;
    }
  }
  throw StateError('导入未完成');
}

const healthMetrics = {
  'weight_kg': ('体重', 'kg'),
  'body_fat_percent': ('体脂率（估算）', '%'),
  'waist_cm': ('腰围', 'cm'),
  'steps': ('区间步数', 'count'),
  'sleep_hours': ('区间睡眠时长', 'h'),
  'resting_hr_bpm': ('静息心率', 'bpm'),
  'hrv_rmssd_ms': ('HRV · RMSSD', 'ms'),
  'active_minutes': ('区间活动分钟', 'min'),
  'active_energy_kcal': ('区间活动热量（估算）', 'kcal'),
};

List<Map> newDeviceRows(
  List<Map> rows,
  Set<String> metrics,
  DateTime since,
  Map known,
) {
  final latest = <String, Map>{};
  for (final row in rows) {
    if (!metrics.contains(row['metric'])) continue;
    final id = row['external_id'] as String;
    final stamp = DateTime.parse(row['source_updated_at']);
    if (!stamp.isAfter(since) ||
        !DateTime.parse(row['observed_at']).isAfter(since)) {
      continue;
    }
    final saved = latest[id]?['source_updated_at'] ?? known[id];
    if (saved == null || stamp.isAfter(DateTime.parse(saved))) latest[id] = row;
  }
  return latest.values.toList();
}

class DeviceSync extends ValueNotifier<String> {
  DeviceSync() : super('每 15 分钟检查一次，离开本页后继续运行');
  static const _healthConnect = MethodChannel('lianban/health_connect');
  Timer? automatic;
  bool syncing = false, closed = false;
  final owner = authSession;
  final generation = authSession.sessionGeneration;
  bool get sameAccount =>
      !closed &&
      identical(owner, authSession) &&
      owner.user != null &&
      generation == owner.sessionGeneration;
  bool get active => automatic?.isActive == true;
  void stop() {
    automatic?.cancel();
    automatic = null;
    value = '已停止同步';
  }

  @override
  void dispose() {
    closed = true;
    automatic?.cancel();
    super.dispose();
  }

  void start(FitnessRequest request, Set<String> metrics, String revision) {
    stop();
    final since = DateTime.now().toUtc();
    automatic = Timer.periodic(const Duration(minutes: 15), (timer) async {
      if (!sameAccount) {
        timer.cancel();
        return;
      }
      if (syncing) return;
      syncing = true;
      Future<bool> allowed() async =>
          sameAccount &&
          timer.isActive &&
          await _healthConnect.invokeMethod<bool>('backgroundAllowed') ==
              true &&
          await _healthConnect.invokeMethod<bool>(
                'canRead',
                metrics.toList(),
              ) ==
              true &&
          sameAccount &&
          timer.isActive;
      try {
        if (!await allowed()) throw StateError('permission');
        final state = await request('/health-data/import-state', 'GET', null);
        if (state['revision'] != revision || !await allowed()) {
          throw StateError('revision');
        }
        final rows =
            await _healthConnect.invokeListMethod<Map>(
              'readGranted',
              metrics.toList(),
            ) ??
            [];
        final changes = newDeviceRows(rows, metrics, since, state['known']);
        for (int i = 0; i < changes.length; i += 100) {
          revision = await syncHealthBatch(
            request: request,
            records: changes.skip(i).take(100).toList(),
            revision: revision,
            allowed: allowed,
          );
        }
        if (sameAccount && timer.isActive) {
          value = '最近同步了 ${changes.length} 条设备记录，可刷新查看。';
        }
      } catch (_) {
        timer.cancel();
        if (sameAccount && identical(automatic, timer)) {
          value = '自动同步已暂停，请核对权限、网络和数据版本。';
        }
      } finally {
        syncing = false;
      }
    });
    value =
        "正在同步 ${metrics.map((m) => healthMetrics[m]!.$1).join('、')}，每 15 分钟检查一次";
  }
}

class HealthDataPage extends StatefulWidget {
  const HealthDataPage({super.key, required this.request, this.deviceSync});
  final DeviceSync? deviceSync;
  final FitnessRequest request;
  @override
  State<HealthDataPage> createState() => _HealthDataPageState();
}

class _HealthDataPageState extends State<HealthDataPage> {
  static const _healthConnect = MethodChannel('lianban/health_connect');
  final owner = authSession;
  final generation = authSession.sessionGeneration;
  bool get sameAccount =>
      mounted &&
      identical(owner, authSession) &&
      owner.user != null &&
      generation == owner.sessionGeneration;

  Future<void> configureAutomatic() async {
    final metrics = <String>{};
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('本次自动同步'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '每 15 分钟检查一次，只保存开启后新测量的指标。离开本页后继续，系统可能暂停后台运行。退出登录、结束进程或关闭此开关即停止，不改变 AI 授权。',
                ),
                for (final m in [
                  'sleep_hours',
                  'resting_hr_bpm',
                  'hrv_rmssd_ms',
                ])
                  CheckboxListTile(
                    title: Text(healthMetrics[m]!.$1),
                    value: metrics.contains(m),
                    onChanged: (v) => update(() {
                      if (v == true) {
                        metrics.add(m);
                      } else {
                        metrics.remove(m);
                      }
                    }),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: metrics.isEmpty
                  ? null
                  : () => Navigator.pop(ctx, true),
              child: const Text('允许同步'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !sameAccount) return;
    if (await _healthConnect.invokeMethod<bool>('canRead', metrics.toList()) !=
        true) {
      throw Exception('请先手动导入并授权所选指标');
    }
    if (!sameAccount ||
        await _healthConnect.invokeMethod<bool>('enableBackground') != true) {
      throw Exception('未获得后台读取权限，请继续手动导入');
    }
    if (!sameAccount) return;
    final initial = await widget.request(
      '/health-data/import-state',
      'GET',
      null,
    );
    if (!sameAccount) return;
    widget.deviceSync!.start(widget.request, metrics, initial['revision']);
  }

  Map settings = {}, summary = {};
  List records = [];
  bool busy = true;
  String? message;
  String metric = 'weight_kg', method = 'self_report';
  String sleep = 'unknown', energy = 'unknown', trend = 'none';
  final value = TextEditingController(),
      device = TextEditingController(),
      conditions = TextEditingController();
  final start = TextEditingController(
    text: DateTime.now().toUtc().toIso8601String(),
  );
  final end = TextEditingController();
  final fatigue = TextEditingController(),
      discomfort = TextEditingController(),
      constraints = TextEditingController();
  @override
  void initState() {
    super.initState();
    run(() async {}, notifySaved: false);
  }

  @override
  void dispose() {
    for (final c in [
      value,
      device,
      conditions,
      start,
      end,
      fatigue,
      discomfort,
      constraints,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> load() async {
    final results = await Future.wait([
      widget.request('/health-data/settings', 'GET', null),
      widget.request('/health-data/summary', 'GET', null),
      widget.request('/health-data/measurements', 'GET', null),
    ]);
    if (mounted) {
      setState(() {
        settings = results[0];
        summary = results[1];
        records = results[2]['items'];
        busy = false;
      });
    }
  }

  Future<void> run(
    Future<void> Function() task, {
    bool notifySaved = true,
  }) async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await task();
      await load();
      if (mounted && notifySaved) {
        setState(() => message = '已保存');
      }
    } catch (e) {
      if (mounted) {
        setState(() => message = '$e');
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
  }

  Future<void> consent({bool? storage, bool? ai}) async {
    widget.deviceSync?.stop();
    final enabled = storage ?? settings['storage_enabled'] == true;
    await widget.request('/health-data/settings', 'PUT', {
      'storage_enabled': enabled,
      'ai_context_enabled':
          enabled && (ai ?? settings['ai_context_enabled'] == true),
    });
  }

  Widget input(String label, TextEditingController c, {bool number = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: TextField(
          controller: c,
          enabled: !busy,
          keyboardType: number
              ? const TextInputType.numberWithOptions(decimal: true)
              : TextInputType.text,
          decoration: InputDecoration(labelText: label),
        ),
      );
  Widget choice(
    String label,
    String selected,
    Map<String, String> choices,
    ValueChanged<String> change,
  ) => DropdownButtonFormField<String>(
    key: ValueKey('$label:$selected'),
    initialValue: selected,
    decoration: InputDecoration(labelText: label),
    isExpanded: true,
    items: [
      for (final e in choices.entries)
        DropdownMenuItem(value: e.key, child: Text(e.value)),
    ],
    onChanged: busy ? null : (v) => setState(() => change(v!)),
  );
  Widget section(String title, List<Widget> children) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    ),
  );
  Future<void> importFile() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
      withData: true,
    );
    if (picked == null) {
      return;
    }
    final bytes = picked.files.single.bytes;
    if (bytes == null || bytes.length > 1024 * 1024) {
      throw Exception('请选择1MB以内的JSON文件');
    }
    final data = jsonDecode(utf8.decode(bytes));
    await widget.request(
      '/health-data/import',
      'POST',
      data is List ? {'records': data} : data,
    );
  }

  Future<void> reconcileDevice() async {
    final state =
        await widget.request('/health-data/import-state', 'GET', null) as Map;
    if (!mounted) return;
    final saved =
        (await widget.request(
              '/health-data/measurements',
              'GET',
              null,
            ))['items']
            as List;
    if (!mounted) return;
    final device = await _healthConnect.invokeListMethod<Object?>('read') ?? [];
    if (!mounted) return;
    final ids = device.cast<Map>().map((e) => e['external_id']).toSet();
    final metrics = device
        .cast<Map>()
        .map((e) => e['metric'] as String)
        .toSet();
    final known = state['known'] as Map;
    final missing = saved.cast<Map>().where((r) {
      if (r['provider'] != 'health_connect' ||
          !metrics.contains(r['metric']) ||
          ids.contains(r['external_id'])) {
        return false;
      }
      final observed = DateTime.tryParse('${r['observed_at']}');
      final updated = DateTime.tryParse('${r['source_updated_at']}');
      final stamp = DateTime.tryParse('${known[r['external_id']]}');
      return observed != null &&
          observed.isAfter(DateTime.now().subtract(const Duration(days: 27))) &&
          stamp != null &&
          updated != null &&
          stamp.isAtSameMomentAs(updated);
    }).toList();
    if (missing.isEmpty) {
      setState(
        () => message = metrics.isEmpty
            ? '未读到设备记录，无法比较。'
            : '在本次可比的指标中没有发现缺少来源的副本。',
      );
      return;
    }
    final selected = <String, String>{};
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, change) => AlertDialog(
          title: const Text('核对设备来源'),
          content: SizedBox(
            width: 420,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: missing.length + 1,
              itemBuilder: (_, i) {
                if (i == 0) {
                  return const Text(
                    '近 27 天本机未找到下列记录。换机、同步延迟或权限变化也可能造成缺失。请只选择确认要从练伴删除的副本，最多 100 条。删除会清除依赖这些记录的建议及相关聊天。',
                  );
                }
                final row = missing[i - 1];
                final key = row['id'] as String;
                return CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    "${healthMetrics[row['metric']]?.$1} · ${row['value']} ${row['unit']}",
                  ),
                  subtitle: Text(
                    "${row['observed_at']} · ${row['source_app']}",
                  ),
                  value: selected.containsKey(key),
                  onChanged:
                      selected.length >= 100 && !selected.containsKey(key)
                      ? null
                      : (v) => change(() {
                          if (v == true) {
                            selected[key] = known[row['external_id']];
                          } else {
                            selected.remove(key);
                          }
                        }),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('保留全部'),
            ),
            FilledButton(
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(ctx, true),
              child: Text('确认删除 ${selected.length} 条'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || ok != true) return;
    if (await _healthConnect.invokeMethod<bool>('canRead', metrics.toList()) !=
        true) {
      throw Exception('设备权限已变化，未删除');
    }
    if (!mounted) return;
    await widget.request('/health-data/reconcile', 'POST', {
      'expected_revision': state['revision'],
      'confirmed': true,
      'records': selected,
    });
    if (mounted) {
      setState(() => message = '已删除 ${selected.length} 条练伴副本，设备原记录未改动。');
    }
  }

  Future<void> importHealthConnect({bool weightOnly = false}) async {
    final state =
        await widget.request('/health-data/import-state', 'GET', null) as Map;
    if (!mounted) return;
    var revision = state['revision'] as String;
    final known = state['known'] as Map;
    final List<Object?> records;
    try {
      if (await _healthConnect.invokeMethod<bool>('available') != true) {
        throw Exception('需要支持 Health Connect 的 Android 14 或更新版本。');
      }
      records =
          await _healthConnect.invokeListMethod<Object?>(
            weightOnly ? 'readWeight' : 'read',
          ) ??
          [];
      if (records.cast<Map>().any(
        (r) => (r['metric'] == 'weight_kg') != weightOnly,
      )) {
        throw Exception('读取的指标与本次选择不一致，请重新导入。');
      }
    } on PlatformException catch (error) {
      throw Exception(switch (error.code) {
        'permission_denied' => '未取得读取权限，可在系统设置里检查健康数据授权。',
        'too_many_records' => '设备记录超出单次导入上限，请改用文件导入。',
        _ => '无法读取 Health Connect，请确认设备已同步后重试。',
      });
    }
    if (!mounted) return;
    if (records.isEmpty) {
      if (weightOnly) throw Exception('近 28 天没有可导入的体重，请检查体重秤是否已同步。');
      throw Exception('近 28 天没有可导入的记录。请检查来源应用是否已同步，以及睡眠记录是否包含实际睡着的阶段。');
    }
    final latest = <String, Map>{};
    for (final record in records.cast<Map>()) {
      final id = record['external_id'] as String;
      final stamp = DateTime.parse(record['source_updated_at'] as String);
      final previous = latest[id];
      if (previous == null ||
          stamp.isAfter(DateTime.parse(previous['source_updated_at']))) {
        latest[id] = record;
      }
    }
    final changes = latest.values.where((record) {
      final saved = known[record['external_id']];
      return saved == null ||
          DateTime.parse(record['source_updated_at'])
              .isAfter(DateTime.parse(saved));
    }).toList();
    if (changes.isEmpty) {
      setState(() => message = '近 28 天没有新增或更正的设备记录。');
      return;
    }
    final selected = changes
        .map((record) => record['metric'] as String)
        .toSet();
    final metrics = selected.toList();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, change) => AlertDialog(
          title: const Text('保存设备记录？'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('近 28 天 · 已跳过 ${latest.length - changes.length} 条无更新记录'),
                if (weightOnly)
                  const Text('体重仅本次读取，不加入自动同步。营养校准需要另行授权，仅采用符合条件的同源秤重或手填记录。'),
                if (weightOnly)
                  ExpansionTile(
                    title: const Text('核对体重与来源'),
                    children: [
                      for (final row in changes)
                        ListTile(
                          title: Text(
                            "${row['value']} kg · ${switch (row['method']) {
                              'scale' => '体重秤',
                              'self_report' => '手填',
                              _ => '来源待核实',
                            }}",
                          ),
                          subtitle: Text(
                            "${DateTime.parse(row['observed_at']).toLocal()}\n${row['source_app']} ${row['device'] ?? ''}",
                          ),
                        ),
                    ],
                  ),
                for (final metric in metrics)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: selected.contains(metric),
                    title: Text(healthMetrics[metric]?.$1 ?? metric),
                    subtitle: Text(
                      [
                        '新增 ${changes.where((r) => r['metric'] == metric && !known.containsKey(r['external_id'])).length} 条',
                        '更正 ${changes.where((r) => r['metric'] == metric && known.containsKey(r['external_id'])).length} 条',
                      ].join(' · '),
                    ),
                    onChanged: (value) => change(() {
                      if (value == true) {
                        selected.add(metric);
                      } else {
                        selected.remove(metric);
                      }
                    }),
                  ),
                Text(
                  state['ai_context_enabled'] == true
                      ? '已允许私教读取健康摘要。'
                      : '私教读取健康摘要已关闭。',
                ),
                const Text('练伴中已删除、设备上仍有的记录可能重新导入。仅勾选愿意保存的指标。'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(context, true),
              child: const Text('确认保存'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    final pending = changes
        .where((r) => selected.contains(r['metric']))
        .toList();
    for (var start = 0; start < pending.length; start += 100) {
      if (!mounted) return;
      final batch = pending.skip(start).take(100).toList();
      try {
        revision = await syncHealthBatch(
          request: widget.request,
          records: batch,
          revision: revision,
          allowed: () async {
            if (!mounted ||
                WidgetsBinding.instance.lifecycleState !=
                    AppLifecycleState.resumed) {
              return false;
            }
            final permitted = await _healthConnect.invokeMethod<bool>(
              'canRead',
              selected.toList(),
            );
            return mounted &&
                permitted == true &&
                WidgetsBinding.instance.lifecycleState ==
                    AppLifecycleState.resumed;
          },
        );
      } catch (error) {
        throw Exception('已确认保存 $start 条，本批结果请重新导入核对。$error');
      }
    }
    if (mounted) {
      setState(() => message = '已处理 ${pending.length} 条新增或更正记录。');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('健康与恢复'),
      actions: [
        IconButton(
          onPressed: busy ? null : () => run(() async {}, notifySaved: false),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: AppContent(
      maxWidth: 800,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BusyLine(active: busy),
          if (message != null)
            Padding(padding: const EdgeInsets.all(8), child: Text(message!)),
          Card(
            child: ListTile(
              leading: const Icon(Icons.monitor_heart_outlined),
              title: const Text('身体状态评估'),
              subtitle: const Text('今日恢复 · 个人基线 · 7 / 28 / 90 天趋势'),
              trailing: const Icon(Icons.chevron_right),
              onTap: busy
                  ? null
                  : () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            RecoveryAssessmentPage(request: widget.request),
                      ),
                    ),
            ),
          ),
          ModuleSections(
            enabled: !busy,
            sections: [
              ModuleSection(
                title: '授权与隐私',
                icon: Icons.lock_outline,
                description:
                    settings['storage_enabled'] is bool &&
                        settings['ai_context_enabled'] is bool
                    ? '记录保存${settings['storage_enabled'] ? '已开启' : '已关闭'} · AI 读取${settings['ai_context_enabled'] ? '已开启' : '已关闭'}'
                    : '分别管理保存与AI使用授权',
                child: section('由你决定如何使用', [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('保存测量与恢复反馈'),
                    value: settings['storage_enabled'] == true,
                    onChanged: busy
                        ? null
                        : (v) => run(() => consent(storage: v)),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('允许私教读取健康摘要'),
                    subtitle: const Text('摘要可能发送给已配置的AI服务，可随时关闭'),
                    value: settings['ai_context_enabled'] == true,
                    onChanged: busy || settings['storage_enabled'] != true
                        ? null
                        : (v) => run(() => consent(ai: v)),
                  ),
                  const Text('体脂、睡眠、HRV和活动热量只作辅助。缺失不当作0，不用一次测量改写RM或饮食目标。'),
                ]),
              ),
              ModuleSection(
                title: '近期趋势',
                icon: Icons.insights,
                description: '查看测量摘要和近期恢复情况',
                child: section('近期趋势', [
                  if ((summary['metrics'] as Map? ?? {}).isEmpty)
                    const Text('还没有可用测量。'),
                  for (final e in (summary['metrics'] as Map? ?? {}).entries)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '${healthMetrics[e.key]?.$1 ?? e.key} · ${e.value['latest']} ${e.value['unit']}',
                      ),
                      subtitle: Text(
                        '近7天 ${e.value['days_last_7']}天 · 均值 ${e.value['mean_last_7'] ?? '暂无'}\n${e.value['comparison_available'] == true ? '较前7天变化 ${e.value['change']}' : '样本不足，暂不比较'} · ${e.value['provider']} ${e.value['device']}',
                      ),
                    ),
                  for (final c in summary['recent_checkins'] ?? [])
                    Text(
                      '${c['day']} · 疲劳 ${c['fatigue'] ?? '未填'}/10 · ${c['temporary_constraints']}',
                    ),
                ]),
              ),
              if (settings['storage_enabled'] == true) ...[
                ModuleSection(
                  title: '添加测量',
                  icon: Icons.add_chart,
                  description: '手动记录或导入已有来源数据',
                  child: section('添加测量', [
                    if (!kIsWeb &&
                        defaultTargetPlatform == TargetPlatform.android)
                      if (widget.deviceSync != null)
                        ValueListenableBuilder<String>(
                          valueListenable: widget.deviceSync!,
                          builder: (ctx, status, _) => SwitchListTile(
                            title: const Text('本次登录后台同步'),
                            subtitle: Text(status),
                            value: widget.deviceSync!.active,
                            onChanged: busy
                                ? null
                                : (v) {
                                    if (v) {
                                      run(
                                        configureAutomatic,
                                        notifySaved: false,
                                      );
                                    } else {
                                      widget.deviceSync!.stop();
                                    }
                                  },
                          ),
                        ),
                    if (!kIsWeb &&
                        defaultTargetPlatform == TargetPlatform.android)
                      OutlinedButton.icon(
                        onPressed: busy
                            ? null
                            : () =>
                                  run(importHealthConnect, notifySaved: false),
                        icon: const Icon(Icons.watch_outlined),
                        label: const Text('从 Health Connect 导入恢复指标'),
                      ),
                    if (!kIsWeb &&
                        defaultTargetPlatform == TargetPlatform.android)
                      OutlinedButton.icon(
                        onPressed: busy
                            ? null
                            : () => run(
                                () => importHealthConnect(weightOnly: true),
                                notifySaved: false,
                              ),
                        icon: const Icon(Icons.monitor_weight_outlined),
                        label: const Text('从 Health Connect 导入体重'),
                      ),
                    if (!kIsWeb &&
                        defaultTargetPlatform == TargetPlatform.android)
                      TextButton.icon(
                        onPressed: busy
                            ? null
                            : () => run(reconcileDevice, notifySaved: false),
                        icon: const Icon(Icons.compare_arrows),
                        label: const Text('核对本机缺少的记录'),
                      ),
                    choice('指标', metric, {
                      for (final e in healthMetrics.entries)
                        e.key: '${e.value.$1} / ${e.value.$2}',
                    }, (v) => metric = v),
                    input('数值', value, number: true),
                    choice('测量方式', method, {
                      'self_report': '自述',
                      'scale': '体重秤',
                      'bia': '体脂秤/BIA',
                      'wearable': '运动手表',
                      'tape': '软尺',
                      'unknown': '未知',
                    }, (v) => method = v),
                    input('设备名称（可选）', device),
                    input('测量条件（如起床后、空腹）', conditions),
                    input('测量/区间开始时间（ISO 8601，含时区）', start),
                    input('区间结束时间（步数/睡眠/活动必填）', end),
                    const Text('例如 2026-10-19T07:00:00+08:00。区间最长24小时。'),
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () => run(() async {
                              final n = double.tryParse(value.text);
                              if (n == null || !n.isFinite) {
                                throw Exception('请填写有效数值');
                              }
                              await widget.request(
                                '/health-data/measurements',
                                'POST',
                                {
                                  'metric': metric,
                                  'value': n,
                                  'unit': healthMetrics[metric]!.$2,
                                  'observed_at': start.text,
                                  if (end.text.trim().isNotEmpty)
                                    'end_at': end.text.trim(),
                                  'provider': 'manual',
                                  'external_id':
                                      'manual-${DateTime.now().microsecondsSinceEpoch}',
                                  'device': device.text,
                                  'method': method,
                                  'conditions': conditions.text,
                                },
                              );
                            }),
                      child: const Text('保存测量'),
                    ),
                    OutlinedButton.icon(
                      onPressed: busy ? null : () => run(importFile),
                      icon: const Icon(Icons.file_upload_outlined),
                      label: const Text('导入来源记录 · JSON'),
                    ),
                    ExpansionTile(
                      title: const Text('导入格式示例'),
                      children: [
                        SelectableText(
                          jsonEncode({
                            'records': [
                              {
                                'metric': 'weight_kg',
                                'value': 70,
                                'unit': 'kg',
                                'observed_at': '2026-10-19T07:00:00+08:00',
                                'provider': 'file_import',
                                'external_id': 'scale-20261019',
                                'device': '我的体重秤',
                                'method': 'scale',
                              },
                            ],
                          }),
                        ),
                      ],
                    ),
                    const Text(
                      'Android 14 及以上可从 Health Connect 手动导入。若设备应用未同步到 Health Connect，可使用 JSON 文件。来源标签用于区分记录。',
                    ),
                  ]),
                ),
                ModuleSection(
                  title: '恢复反馈',
                  icon: Icons.favorite_border,
                  description: '今天的睡眠感受、疲劳与临时限制',
                  child: section('今天的恢复反馈', [
                    choice('睡眠感受', sleep, {
                      'unknown': '未填',
                      'good': '好',
                      'normal': '一般',
                      'poor': '差',
                    }, (v) => sleep = v),
                    choice('精神状态', energy, {
                      'unknown': '未填',
                      'good': '好',
                      'normal': '一般',
                      'poor': '差',
                    }, (v) => energy = v),
                    input('疲劳程度 / 0–10（可选）', fatigue, number: true),
                    input('不适部位（可选）', discomfort),
                    choice('不适变化', trend, {
                      'none': '无不适',
                      'better': '好转',
                      'same': '相同',
                      'worse': '加重',
                      'unknown': '不确定',
                    }, (v) => trend = v),
                    input('临时限制（如本周出差，只能练两天）', constraints),
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () => run(() async {
                              final f = fatigue.text.trim().isEmpty
                                  ? null
                                  : int.tryParse(fatigue.text);
                              if (fatigue.text.trim().isNotEmpty && f == null) {
                                throw Exception('疲劳请填0–10整数');
                              }
                              await widget.request(
                                '/health-data/checkin',
                                'PUT',
                                {
                                  'sleep_quality': sleep,
                                  'energy': energy,
                                  'fatigue': f,
                                  'discomfort_area': discomfort.text,
                                  'discomfort_trend': trend,
                                  'temporary_constraints': constraints.text,
                                },
                              );
                            }),
                      child: const Text('保存今天的反馈'),
                    ),
                  ]),
                ),
              ],
              ModuleSection(
                title: '记录管理',
                icon: Icons.history,
                description: '查看或删除最近28天的测量记录',
                child: section('测量记录 · 最近28天', [
                  for (final r in records)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '${healthMetrics[r['metric']]?.$1} · ${r['value']} ${r['unit']}',
                      ),
                      subtitle: Text(
                        '${r['observed_at']}\n${r['provider']} · ${r['device']}',
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline),
                        onPressed: busy
                            ? null
                            : () => run(() async {
                                await widget.request(
                                  '/health-data/measurements/${r['id']}',
                                  'DELETE',
                                  null,
                                );
                              }),
                      ),
                    ),
                  TextButton(
                    onPressed: busy
                        ? null
                        : () async {
                            final yes = await showDialog<bool>(
                              context: context,
                              builder: (c) => AlertDialog(
                                title: const Text('清空测量与恢复反馈？'),
                                content: const Text(
                                  '将删除所有测量和恢复反馈。历史对话与训练记录可通过账号与安全管理。',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(c, false),
                                    child: const Text('取消'),
                                  ),
                                  TextButton(
                                    onPressed: () => Navigator.pop(c, true),
                                    child: const Text('清空'),
                                  ),
                                ],
                              ),
                            );
                            if (yes == true) {
                              await run(() async {
                                await widget.request(
                                  '/health-data/measurements',
                                  'DELETE',
                                  null,
                                );
                              });
                            }
                          },
                    child: const Text('清空全部测量与恢复反馈'),
                  ),
                ]),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
