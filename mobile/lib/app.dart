import 'dart:convert';
import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:file_picker/file_picker.dart';
import 'package:http_parser/http_parser.dart';

import 'live/live_session.dart';
import 'live/coaching_engine.dart' show LiveHistory;
import 'live/bar_path_page.dart';
import 'live/motion_replay_page.dart';
import 'user_plan_editor.dart';
import 'training_plan_overview.dart';
import 'training_calendar.dart';
import 'profile_setup.dart';
import 'regional_strength_profile.dart';
import 'fitness_onboarding.dart';
import 'training_tools_page.dart';
import 'library_page.dart';
import 'coach_chat.dart';
import 'coach_guidance.dart';
import 'coach_memory.dart';
import 'coach_avatar.dart';
import 'reminders/coach_reminders.dart';
import 'reminders/reminder_page.dart';
import 'reminders/reminder_settings.dart';
import 'coaches/coach_picker.dart';
import 'coaches/coach_persona.dart';
import 'ui_theme.dart';
import 'ui_components.dart';
import 'offline_training.dart';
import 'workout_log.dart';
import 'workout_history.dart';
import 'progression_panel.dart';
import 'auth/session.dart';
import 'auth/auth_gate.dart';
import 'auth/account_page.dart';
import 'health_data_page.dart';
import 'online_coaching_page.dart';
import 'research_page.dart';
import 'knowledge_page.dart';
import 'nutrition_guidance_page.dart';
import 'meal_draft.dart';
import 'meal_review.dart';
import 'recipe_book.dart';
import 'api_failure.dart';
import 'mobility_page.dart';

class LiftLab extends StatelessWidget {
  const LiftLab({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '练伴',
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(reduceMotion: MediaQuery.disableAnimationsOf(context)),
    home: const AuthGate(),
  );
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  final shellKey = GlobalKey<ScaffoldState>();
  final strengthKey = GlobalKey<RegionalStrengthProfileState>();
  int tab = 0;
  bool busy = false;
  String? error;
  Map<String, dynamic>? catalog;
  List<dynamic> plans = [], training = [], meals = [], media = [];
  List<dynamic> rmRecords = [];
  List<dynamic> workouts = [];
  Map<String, dynamic>? nutrition;
  Map<String, dynamic>? coachProfile;
  bool onboardingChecked = false;
  int chatRefreshToken = 0;
  int privateViewEpoch = 0;
  int petReminderRevision = 0;
  String? petReminderText;
  Timer? nutritionTimer, messageTimer;
  final deviceSync = DeviceSync();
  final alerts = ValueNotifier(false);
  int alertEpoch = 0;
  Future<void> configureAlerts() async {
    final epoch = ++alertEpoch;
    messageTimer?.cancel();
    bool active() =>
        mounted &&
        epoch == alertEpoch &&
        alerts.value &&
        authSession.user?['id'] == coachReminders.ownerId;
    if (!active()) {
      await coachReminders.notifications
          .cancel(id: 1988)
          .catchError((Object _) {});
      return;
    }
    var permitted = false;
    try {
      permitted = await coachReminders.requestPermission();
    } catch (_) {
      permitted = false;
    }
    if (!permitted) {
      if (active()) {
        alerts.value = false;
        notify('未取得通知权限');
      }
      return;
    }
    if (!active()) return;
    var previous = <String, int>{};
    bool fetching = false;
    Future<void> check() async {
      if (!active() || fetching) return;
      fetching = true;
      try {
        final orders = await request('/online-coaching/orders') as List;
        if (!active()) return;
        final next = {
          for (final o in orders)
            if (o['status'] == 'active')
              o['id'] as String: (o['unread'] ?? 0) as int,
        };
        if (next.entries.any((e) => e.value > (previous[e.key] ?? 0))) {
          await coachReminders.notifications.show(
            id: 1988,
            title: '练伴',
            body: '线上私教有未读消息',
            notificationDetails: CoachReminders.details,
            payload: 'online',
          );
        } else if (!next.values.any((v) => v > 0)) {
          await coachReminders.notifications.cancel(id: 1988);
        }
        previous = next;
      } catch (_) {
        /* Retry on the next interval without exposing private content. */
      } finally {
        fetching = false;
      }
    }

    messageTimer = Timer.periodic(const Duration(minutes: 1), (_) => check());
    await check();
  }

  void onlinePage() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => OnlineCoachingPage(
        request: (p, m, b) => request(p, method: m, body: b),
        admin: authSession.user?['role'] == 'admin',
        alerts: coachReminders.native ? alerts : null,
      ),
    ),
  );
  int nutritionSequence = 0;
  int refreshSequence = 0;
  int appliedRefresh = 0;
  int appliedProfile = 0;
  bool hidden = false;
  bool rechecking = false;
  String? privacyRevision;
  late final coachReminders = CoachReminders(ownerId: authSession.user?['id']);
  final mealDraft = MealDraft();
  String mealType = 'breakfast';
  String? mealPhotoMessage;
  String portionSource = 'unknown';
  static const mealTypes = {
    'breakfast': '早餐',
    'lunch': '午餐',
    'dinner': '晚餐',
    'snack': '加餐',
  };
  final age = TextEditingController();
  final height = TextEditingController();
  final weight = TextEditingController();
  final restrictions = TextEditingController();
  final dietaryPreferences = TextEditingController();
  final equipment = TextEditingController();
  final trainingPreferences = TextEditingController();
  final schedule = TextEditingController();
  final load = TextEditingController(text: '20');
  final sets = TextEditingController(text: '3');
  final reps = TextEditingController(text: '5');
  final rpe = TextEditingController(text: '7');
  final grams = TextEditingController(text: '150');
  String sex = '', goal = '', experience = '';
  int days = 0;
  String exercise = 'bench', food = 'rice', liveExercise = 'bench';
  bool pain = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    alerts.addListener(configureAlerts);
    coachReminders.addListener(remindersChanged);
    coachReminders.onOpen = openReminderDestination;
    coachReminders.onForegroundReminder = (event) {
      if (!mounted) return;
      setState(() {
        petReminderRevision++;
        petReminderText = event.body;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 12),
          content: Row(
            children: [
              CoachAvatar(size: 40, coachId: coachReminders.settings.coachId),
              const SizedBox(width: 12),
              Expanded(child: Text('${event.title}\n${event.body}')),
            ],
          ),
          action: SnackBarAction(
            label: '查看',
            onPressed: () => openReminderDestination(event.destination),
          ),
        ),
      );
    };
    unawaited(coachReminders.initialize());
    nutritionTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!hidden && !busy && catalog != null) unawaited(refreshNutrition());
    });
    initialize();
  }

  @override
  void dispose() {
    nutritionTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    coachReminders.removeListener(remindersChanged);
    messageTimer?.cancel();
    deviceSync.dispose();
    alerts.dispose();
    coachReminders.dispose();
    for (final c in [
      age,
      height,
      weight,
      restrictions,
      dietaryPreferences,
      equipment,
      trainingPreferences,
      schedule,
      load,
      sets,
      reps,
      rpe,
      grams,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    coachReminders.foregroundActive = state == AppLifecycleState.resumed;
    if (state == AppLifecycleState.resumed) {
      unawaited(
        coachReminders.resume().catchError((Object e) {
          if (mounted) setState(() => error = '提醒状态刷新失败：$e');
        }),
      );
    }
    if (!hidden &&
        (state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused)) {
      hidden = true;
      if (catalog != null) {
        setState(() {
          rechecking = true;
          privateViewEpoch++;
          nutritionSequence++;
        });
      }
    } else if (state == AppLifecycleState.resumed && hidden) {
      hidden = false;
      if (catalog != null) {
        unawaited(
          refresh().catchError((Object e) {
            if (mounted && !hidden && rechecking) {
              setState(() => error = '恢复连接后请刷新资料。$e');
            }
          }),
        );
      }
    }
  }

  void clearDerivedViews() {
    privateViewEpoch++;
    nutritionSequence++;
    plans = [];
    training = [];
    workouts = [];
    meals = [];
    nutrition = null;
    media = [];
    rmRecords = [];
    if (coachProfile != null) {
      coachProfile = {
        ...coachProfile!,
        'training_memory': <String, dynamic>{},
        'health_context': <String, dynamic>{},
        'strength_records': [],
      };
    }
  }

  Future<void> persistMeal() async {
    try {
      await mealDraft.persist(mealType, privacyRevision);
    } catch (_) {
      if (mounted) notify('设备安全存储不可用，草稿仅在本次打开期间保留');
    }
  }

  void changeMeal(VoidCallback update) {
    setState(update);
    unawaited(persistMeal());
  }

  void applyNutrition(Map<String, dynamic> result) {
    nutrition = result;
    meals = result['records'];
    if (mealDraft.savedIn(meals)) {
      mealDraft.clear();
      grams.clear();
      portionSource = 'unknown';
      error = null;
      unawaited(persistMeal());
      notify('已在日记中核对到上次保存的饮食');
    }
  }

  Future<void> refreshNutrition() async {
    final sequence = ++nutritionSequence;
    final epoch = privateViewEpoch;
    try {
      final result = Map<String, dynamic>.from(
        await request('/nutrition/today'),
      );
      if (mounted &&
          !hidden &&
          epoch == privateViewEpoch &&
          sequence == nutritionSequence) {
        setState(() {
          applyNutrition(result);
        });
      }
    } catch (e) {
      if (mounted &&
          !hidden &&
          epoch == privateViewEpoch &&
          sequence == nutritionSequence) {
        setState(() => error = '当天饮食刷新失败：$e');
      }
    }
  }

  void remindersChanged() {
    if (mounted) setState(() {});
  }

  void openReminderDestination(String destination) {
    if (mounted && destination == 'online') {
      onlinePage();
      return;
    }
    if (mounted) {
      setState(
        () => tab = switch (destination) {
          'nutrition' => 3,
          'training' => 2,
          _ => 0,
        },
      );
    }
  }

  Future<void> syncReminderSettings(ReminderSettings settings) async {
    await request('/coach/reminders', method: 'PUT', body: settings.toJson());
    await loadCoachProfile();
    await refresh();
  }

  Future<dynamic> request(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    final req = http.Request(method, Uri.parse('$apiBase/api$path'));
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final response =
        await http.Response.fromStream(
          await authSession
              .send(req)
              .timeout(
                Duration(
                  seconds:
                      path.startsWith('/plans/generate') ||
                          path.startsWith('/agent/runs') ||
                          path == '/movement/analyze' ||
                          path == '/nutrition/meal-photo/analyze' ||
                          path == '/coach/messages' ||
                          path.endsWith('/review') ||
                          path.endsWith('/progression/preview')
                      ? 110
                      : 20,
                ),
              ),
        ).timeout(
          Duration(
            seconds:
                path.startsWith('/plans/generate') ||
                    path.startsWith('/agent/runs') ||
                    path == '/movement/analyze' ||
                    path == '/nutrition/meal-photo/analyze' ||
                    path == '/coach/messages' ||
                    path.endsWith('/review') ||
                    path.endsWith('/progression/preview')
                ? 110
                : 20,
          ),
        );
    final dynamic result;
    try {
      result = jsonDecode(response.body);
    } on FormatException {
      throw ApiFailure(response.statusCode, '服务响应异常，请稍后重试');
    }
    if (response.statusCode >= 400) {
      throw ApiFailure(
        response.statusCode,
        result is Map && result['detail'] is String
            ? result['detail']
            : '请求失败，请检查输入或稍后重试',
      );
    }
    final privateMutation =
        (['PATCH', 'DELETE'].contains(method) &&
            path.startsWith('/coach/memories/')) ||
        (method == 'DELETE' &&
            RegExp(r'^/(health-data|mobility|workouts|training|meals)(/|$)')
                .hasMatch(path)) ||
        ((method == 'PUT' || method == 'POST') &&
            (path.startsWith('/health-data/') ||
                path.startsWith('/mobility/') ||
                path == '/nutrition-guidance/settings'));
    if (privateMutation) invalidateOfflineTraining();
    if (mounted && privateMutation) {
      setState(() {
        clearDerivedViews();
        chatRefreshToken++;
      });
      unawaited(
        refresh().catchError((Object e) {
          if (mounted) setState(() => error = '资料已更新，页面刷新失败：$e');
        }),
      );
    }
    return result;
  }

  Future<void> perform(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> initialize() => perform(() async {
    await coachReminders.initialize();
    final reminderSettings = Map<String, dynamic>.from(
      await request('/coach/reminders'),
    );
    await coachReminders.save(
      ReminderSettings.fromJson(reminderSettings),
      askPermission: false,
    );
    catalog = Map<String, dynamic>.from(
      await request('/catalog?extended=true'),
    );
    normalizeSelections();
    await loadCoachProfile();
    chatRefreshToken++;
    await refresh();
    if (mounted && nutrition != null && !mealDraft.restored) {
      try {
        final previous = privacyRevision;
        final type = await mealDraft.restore(mealDay, previous, meals);
        if (previous != privacyRevision ||
            mealDraft.day != null && mealDraft.day != nutrition?['day']) {
          mealDraft.clear();
          await persistMeal();
        } else if (mounted && type != null) {
          setState(() => mealType = type);
          notify('已恢复当天饮食草稿，请在饮食页核对。');
        }
      } catch (_) {
        if (mounted) notify('未能恢复饮食草稿，请先核对当日日记');
      }
    }
    if (!onboardingChecked) {
      final setup = await request('/onboarding');
      onboardingChecked = true;
      if (setup is Map && setup['required'] == true && mounted) {
        await openOnboarding();
      }
    }
  });

  Future<void> openOnboarding() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FitnessOnboarding(
          request: (path, method, body) =>
              request(path, method: method, body: body),
          exercises: exercises,
          details: workoutExercises,
          onFinished: () async {
            await loadCoachProfile();
            await refresh();
          },
        ),
      ),
    );
    if (mounted) {
      await loadCoachProfile();
      await refresh();
    }
  }

  void syncPrivacyRevision(String? next) {
    final changed =
        privacyRevision != null && next != null && privacyRevision != next;
    privacyRevision = next;
    if (next != null) invalidateOfflineTraining(unlessRevision: next);
    if (changed) {
      mealDraft.clear();
      mealPhotoMessage = null;
      unawaited(persistMeal());
      chatRefreshToken++;
    }
  }

  Future<void> loadCoachProfile() async {
    final version = ++refreshSequence;
    final epoch = privateViewEpoch;
    final result = Map<String, dynamic>.from(await request('/coach/profile'));
    if (!mounted || epoch != privateViewEpoch || version < appliedProfile) {
      return;
    }
    appliedProfile = version;
    final p = result['facts'] as Map;
    setState(() {
      coachProfile = result;
      syncPrivacyRevision(result['privacy_revision'] as String?);
      for (final e in {
        'age': age,
        'height_cm': height,
        'weight_kg': weight,
        'restrictions': restrictions,
        'dietary_preferences': dietaryPreferences,
        'equipment': equipment,
        'training_preferences': trainingPreferences,
        'schedule': schedule,
      }.entries) {
        e.value.text = '${p[e.key] ?? ''}';
      }
      sex = p['sex'] ?? '';
      goal = p['goal'] ?? '';
      experience = p['experience'] ?? '';
      days = p['days'] ?? 0;
    });
    await coachReminders.updateGoal(p['goal'] ?? '');
  }

  Future<void> profileFromChat() async {
    await loadCoachProfile();
    await refresh();
  }

  Future<void> refresh() async {
    final version = ++refreshSequence;
    final sequence = ++nutritionSequence;
    final epoch = privateViewEpoch;
    final result = await Future.wait([
      request('/plans'),
      request('/training'),
      request('/nutrition/today'),
      request('/media'),
      request('/rm'),
      request('/workouts'),
      request('/coach/profile'),
    ]);
    if (!mounted ||
        hidden ||
        epoch != privateViewEpoch ||
        version < appliedRefresh) {
      return;
    }
    appliedRefresh = version;
    setState(() {
      rechecking = false;
      plans = result[0];
      training = result[1];
      if (sequence == nutritionSequence) {
        applyNutrition(Map<String, dynamic>.from(result[2]));
      }
      media = result[3];
      rmRecords = result[4];
      workouts = result[5] is Map ? (result[5]['items'] as List? ?? []) : [];
      if (version >= appliedProfile) {
        appliedProfile = version;
        syncPrivacyRevision(result[6]['privacy_revision'] as String?);
        coachProfile = Map<String, dynamic>.from(result[6]);
      }
    });
  }

  void normalizeSelections() {
    authSession.cacheExercises(workoutExercises).catchError((Object _) {
      if (mounted) notify('本机动作资料缓存失败，离线启动暂不可用');
    });
    if (!exercises.containsKey(exercise)) {
      exercise = exercises.keys.firstOrNull ?? '';
    }
    final foods = catalog!['foods'] as List;
    if (!foods.any((e) => e['id'] == food)) {
      food = foods.isEmpty ? '' : foods.first['id'];
    }
    final live = (catalog!['exercises'] as List).where(
      (e) => e['realtime_supported'] == true,
    );
    if (!live.any((e) => e['id'] == liveExercise)) {
      liveExercise = live.firstOrNull?['id'] ?? '';
    }
  }

  Future<void> refreshCatalog() async {
    final result = Map<String, dynamic>.from(
      await request('/catalog?extended=true'),
    );
    if (!mounted) return;
    setState(() {
      catalog = result;
      normalizeSelections();
    });
    await refresh();
  }

  void openLibrary({required String kind}) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => LibraryPage(
        canManage: authSession.user?['role'] == 'admin',
        assetBase: apiBase,
        kind: kind,
        request: (path, method, body) =>
            request(path, method: method, body: body),
        onChanged: refreshCatalog,
        onSelect: (kind, entry) => setState(() {
          if (kind == 'foods') {
            food = entry['id'];
            portionSource = 'unknown';
            tab = 3;
          } else {
            exercise = entry['id'];
            tab = 2;
          }
        }),
      ),
    ),
  );

  void notify(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  double number(TextEditingController c) {
    final value = double.tryParse(c.text);
    if (value == null || !value.isFinite) throw Exception('请输入有效数字');
    return value;
  }

  int integer(TextEditingController c) {
    final value = int.tryParse(c.text);
    if (value == null) throw Exception('年龄、组数和次数须为整数');
    return value;
  }

  Widget field(String title, TextEditingController c, {bool numeric = true}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: TextField(
          controller: c,
          keyboardType: numeric
              ? const TextInputType.numberWithOptions(decimal: true)
              : TextInputType.text,
          decoration: InputDecoration(
            labelText: title,
            border: const OutlineInputBorder(),
          ),
        ),
      );
  Widget select(
    String title,
    String value,
    Map<String, String> items,
    ValueChanged<String> change,
  ) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: DropdownButtonFormField<String>(
      key: ValueKey('$title-$value-${items.keys.join(',')}'),
      initialValue: items.containsKey(value) ? value : null,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: title,
        border: const OutlineInputBorder(),
      ),
      items: items.entries
          .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
          .toList(),
      onChanged: busy || items.isEmpty
          ? null
          : (v) {
              if (v != null) setState(() => change(v));
            },
    ),
  );
  Widget panel(String title, List<Widget> children) => Card(
    margin: const EdgeInsets.only(bottom: 16),
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionHeading(title),
          const SizedBox(height: 16),
          ...children,
        ],
      ),
    ),
  );
  Widget action(String title, Future<void> Function() work) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: FilledButton(
      onPressed: busy ? null : () => perform(work),
      child: Text(title),
    ),
  );
  Map<String, String> get exercises => {
    for (final e in catalog?['exercises'] ?? [])
      if (e['type'] == 'weighted') '${e['id']}': '${e['name']}',
  };
  Widget exerciseSelect() =>
      select('动作变式', exercise, exercises, (v) => exercise = v);

  void openGuidanceArea(GuidanceArea area) {
    if (!mounted || hidden) return;
    if (area == GuidanceArea.trends) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => TrainingToolsPage(
            request: (p, m, b) => request(p, method: m, body: b),
            admin: authSession.user?['role'] == 'admin',
          ),
        ),
      );
    } else {
      setState(() => tab = area == GuidanceArea.history ? 6 : 2);
    }
  }

  Widget planPanel() {
    if (plans.isEmpty) {
      return panel('我的训练计划', [
        const Text('还没有启用的训练计划。'),
        const SizedBox(height: 8),
        const Text(
          '补齐画像后生成 AI 草稿，核对训练日与负荷，确认后才会启用。',
          style: TextStyle(color: AppColors.muted),
        ),
      ]);
    }
    final p = plans.first;
    return panel('我的计划 · ${p['name']}', [
      Text(
        '第 ${p['cycle_week'] ?? 1} / ${p['cycle_weeks'] ?? 4} 周 · 每周 ${(p['days'] as List).length} 次 · 版本 ${p['version'] ?? 1}',
        style: const TextStyle(color: AppColors.muted),
      ),
      OutlinedButton.icon(
        onPressed: () async {
          final choice = await Navigator.push<Map>(
            context,
            MaterialPageRoute(
              builder: (_) => TrainingCalendar(
                request: (path, method, body) =>
                    request(path, method: method, body: body),
              ),
            ),
          );
          if (!mounted || choice == null) return;
          if (choice['reminders'] == true) {
            setState(() => tab = 5);
            return;
          }
          await perform(() async {
            final latest = await request('/training/calendar');
            if (!mounted || hidden) return;
            if (latest['revision'] != choice['revision'] ||
                plans.isEmpty || plans.first['id'] != choice['plan_id']) {
              await refresh();
              if (mounted) notify('训练安排已变化，请重新打开日历核对');
              return;
            }
            await openWorkoutLog(initialPlanDay: choice['name']);
          });
        },
        icon: const Icon(Icons.calendar_month_outlined),
        label: const Text('训练日历与执行率'),
      ),
      OutlinedButton.icon(
        onPressed: busy ? null : () async {
          final result = await openGuidance(
            context,
            (path, method, body) => request(path, method: method, body: body),
          );
          if (!mounted || result == null) return;
          if (result.area != null) {
            openGuidanceArea(result.area!);
            return;
          }
          if (result.summary == null) return;
          notify(result.summary!);
          await perform(refresh);
        },
        icon: const Icon(Icons.tips_and_updates_outlined),
        label: const Text('今日训练建议'),
      ),
      if (p['cycle_week'] is int &&
          p['cycle_weeks'] is int &&
          p['cycle_week'] > 0 &&
          p['cycle_week'] <= p['cycle_weeks'] &&
          p['cycle_weeks'] <= 24 &&
          p['cycle_complete'] != true) ...[
        const SizedBox(height: 10),
        StepPosition(
          step: p['cycle_week'],
          total: p['cycle_weeks'],
          label: '当前第 ${p['cycle_week']} 周',
        ),
      ],
      if (p['cycle_complete'] == true)
        const Padding(
          padding: EdgeInsets.only(top: 12),
          child: Text('本周期已完成，可根据最新画像生成下一周期。'),
        ),
      for (final w in workouts)
        if (w['pending_progression'] == true && w['plan_id'] == p['id'])
          ExpansionTile(
            key: ValueKey('pending-${w['id']}'),
            title: const Text('有待确认的训练调整'),
            subtitle: Text("${w['day']} · ${w['plan_day']}"),
            children: [progressionFor(w)],
          ),
      if (p['latest_change'] != null)
        PlanChangeCard(
          event: Map<String, dynamic>.from(p['latest_change']),
          onUndo: () => perform(() async {
            await request(
              '/plans/changes/${p['latest_change']['id']}/undo',
              method: 'POST',
              body: {},
            );
            await refresh();
          }),
        ),
      for (final warning in p['risk_warnings'] ?? [])
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: InfoStrip(
            '风险提示：$warning',
            warning: true,
            icon: Icons.warning_amber,
          ),
        ),
      const SizedBox(height: 16),
      TrainingPlanOverview(
        plan: Map<String, dynamic>.from(p),
        exercises: exercises,
        showHeader: false,
      ),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('制定依据与训练建议'),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (p['note'] != null) Text('${p['note']}'),
                for (final week in p['weeks'] ?? []) Text('$week'),
                if (p['rationale'] != null) ...[
                  Text('制定理由：${p['rationale']}'),
                  Text('热身：${p['warmup']}'),
                  Text('恢复：${p['recovery']}'),
                  Text('调整建议：${p['progression']}'),
                ],
                for (final item in p['assessment']?['items'] ?? [])
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      '${item['day']} · ${exercises[item['exercise_id']] ?? item['exercise_id']}：${item['load_percent'] == null ? '暂无RM评估' : '${item['load_percent']}% 1RM参考'}\n${item['message']}${item['risk_warning'] == null ? '' : '\n风险提示：${item['risk_warning']}'}',
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    ]);
  }

  Widget profilePage() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      panel('我的用户画像', [
        Wrap(
          spacing: 12,
          children: [
            TextButton.icon(
              icon: const Icon(Icons.history),
              label: const Text('查看教练记忆'),
              onPressed: () async {
                await Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => CoachMemoryPage(
                      request: (path, method, body) =>
                          request(path, method: method, body: body),
                    ),
                  ),
                );
                if (mounted) {
                  await loadCoachProfile();
                  await refresh();
                }
              },
            ),
            TextButton.icon(
              onPressed: openOnboarding,
              icon: const Icon(Icons.auto_awesome),
              label: const Text('重新配置画像并生成计划'),
            ),
          ],
        ),
        const Divider(),
        if (coachProfile != null)
          ProfileSetup(
            key: ValueKey(jsonEncode(coachProfile!['facts'])),
            facts: Map<String, dynamic>.from(coachProfile!['facts']),
            strength: RegionalStrengthProfile(
              key: strengthKey,
              request: (p, m, b) => request(p, method: m, body: b),
            ),
            beforeSave: () async {
              final form = strengthKey.currentState;
              if (form == null) throw Exception('请等待力量评估表单加载完成');
              await form.saveRequired();
            },
            request: (path, method, body) =>
                request(path, method: method, body: body),
            onSaved: () async {
              await loadCoachProfile();
              await refresh();
              notify('画像已保存');
            },
          ),
      ]),
      ExpansionTile(
        title: const Text('已有RM（可选）'),
        maintainState: true,
        children: [
          StrengthProfile(
            request: (path, method, body) =>
                request(path, method: method, body: body),
            exercises: exercises,
            records: rmRecords,
            onSaved: () async {
              await loadCoachProfile();
              await refresh();
            },
          ),
        ],
      ),
      ExpansionTile(
        title: const Text('已确认的训练档案'),
        maintainState: true,
        children: [trainingMemoryPanel()],
      ),
    ],
  );
  Map<String, Map<String, dynamic>> get workoutExercises => {
    for (final e in catalog?['exercises'] ?? [])
      if (e['type'] == 'weighted') '${e['id']}': Map<String, dynamic>.from(e),
  };

  Future<bool> openWorkoutLog({
    String? initialPlanDay,
    String? liveId,
    List<int> detected = const [],
    int? minutes,
    String? captureId,
  }) async {
    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => WorkoutLogPage(
          request: (path, method, body) =>
              request(path, method: method, body: body),
          exercises: workoutExercises,
          coachId: coachReminders.settings.coachId,
          currentPlan: plans.isEmpty
              ? null
              : Map<String, dynamic>.from(plans.first),
          initialPlanDay: initialPlanDay,
          liveExerciseId: liveId,
          detectedSets: detected,
          liveDurationMinutes: minutes,
          liveCaptureId: captureId,
          initialExerciseId: exercise,
          onSaved: () async {
            final previousPlan = plans.isEmpty ? null : plans.first['id'];
            await loadCoachProfile();
            await refresh();
            if (plans.isNotEmpty &&
                plans.first['id'] != previousPlan &&
                plans.first['source'] == 'progression') {
              notify('下次训练计划已更新，训练计划页可查看差异或撤销');
            }
          },
        ),
      ),
    );
    return result == true;
  }

  Widget trainingMemoryPanel() {
    final memory = coachProfile?['training_memory'] as Map?;
    final count = memory?['session_count'] ?? 0;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('训练档案', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              count == 0
                  ? '确认完成训练后，表现和复盘会持续沉淀到这里。'
                  : '累计 $count 条训练记录 · 近28天训练 ${memory?['training_days_last_28']} 天',
            ),
            if (count > 0) ...[
              if (memory?['last_28_days'] is Map) ...[
                Text(
                  '近28天：${memory!['last_28_days']['sessions']}次记录 · ${memory['last_28_days']['working_sets']}个工作组',
                ),
                for (final e in (memory['last_28_days']['by_exercise'] as List))
                  Text(
                    '${e['name']} · ${e['working_sets']}组 / ${e['reps']}次 · ${e['volume_kg']} kg·次'
                    ' · ${e['weight_basis']} · 器械${e['equipment_id'] == '' ? '未注明' : e['equipment_id']}',
                  ),
                Text(memory['last_28_days']['note']),
              ],
              Text(
                '最近训练：${memory?['last_training_day']} · 累计 ${memory?['total_sets']} 组',
              ),
              for (final e
                  in (memory?['exercise_progress'] as List? ?? []).take(5))
                Text(
                  '${e['name']} · ${e['last_day']} · ${e['sets']}组 · 平均 RPE ${e['average_rpe']}',
                ),
              if ((memory?['recent_discomfort'] as List? ?? []).isNotEmpty)
                const Text('近期有训练不适记录；下次先确认当前状态，暂停引起不适的动作。'),
            ],
            TextButton(
              onPressed: () => setState(() => tab = 6),
              child: const Text('查看记录与复盘'),
            ),
          ],
        ),
      ),
    );
  }

  Widget trainingPage() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PageIntro(
        title: '把计划变成每一次训练',
        description: '先确认计划，再记录实际完成的组次。每次调整都有依据，也可以撤销。',
        action: plans.isEmpty
            ? null
            : FilledButton.icon(
                onPressed: () => openWorkoutLog(),
                icon: const Icon(Icons.play_arrow_outlined),
                label: const Text('记录本次训练'),
              ),
      ),
      planPanel(),
      UserPlanEditor(
        key: ValueKey(
          'current-plan-${plans.isEmpty ? 'none' : plans.first['id']}-$privacyRevision',
        ),
        compact: true,
        onCompleteProfile: () => setState(() => tab = 1),
        post: (path, body) => request(path, method: 'POST', body: body),
        onSaved: refresh,
        exercises: exercises,
        exerciseDetails: {
          for (final e in catalog?['exercises'] ?? [])
            if (e['type'] == 'weighted')
              '${e['id']}': Map<String, dynamic>.from(e),
        },
        rmRecords: rmRecords,
        currentPlan: plans.isEmpty
            ? null
            : Map<String, dynamic>.from(plans.first),
      ),
    ],
  );

  int _trainingEpoch = 0;
  void invalidateOfflineTraining({String? unlessRevision}) {
    if (unlessRevision == null) _trainingEpoch++;
    authSession.clearTraining(unlessRevision: unlessRevision).catchError((
      Object _,
    ) {
      if (mounted) notify('清除离线训练资料失败，请手动清除');
    });
  }

  Future<void> downloadTraining() async {
    final epoch = _trainingEpoch, generation = authSession.sessionGeneration;
    final owner = authSession.workoutKey, revision = privacyRevision;
    final result = await Future.wait([request('/plans'), request('/workouts')]);
    if (!mounted ||
        epoch != _trainingEpoch ||
        generation != authSession.sessionGeneration ||
        owner != authSession.workoutKey ||
        revision != privacyRevision) {
      throw Exception('资料已变化，请刷新后重试');
    }
    final days = result[0] as List;
    final snapshot = trainingSnapshot(
      days.isEmpty ? null : days.first,
      result[1]['items'],
      DateTime.now(),
    );
    await authSession.cacheExercises(
      workoutExercises,
      snapshot: snapshot,
      revision: revision,
    );
    if (mounted && epoch == _trainingEpoch && revision == privacyRevision) {
      notify(
        '已保存 ${snapshot['days'].length} 个训练日和 ${snapshot['history'].length} 次训练',
      );
    }
  }

  Widget progressionFor(Map w) => ProgressionPanel(
    key: ValueKey(w['id']),
    workoutId: w['id'],
    request: (path, method, body) => request(path, method: method, body: body),
    refresh: refresh,
  );

  Widget historyPage() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      panel('记录新训练', [
        const Text('每次训练完成后确认实际组次与感受，私教会据此了解你的表现并给出下次建议。'),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: () => openWorkoutLog(),
          icon: const Icon(Icons.task_alt),
          label: const Text('记录本次训练'),
        ),
        OutlinedButton.icon(
          icon: const Icon(Icons.insights),
          label: const Text('查看动作表现与进阶设置'),
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => TrainingToolsPage(
                request: (p, m, b) => request(p, method: m, body: b),
                admin: authSession.user?['role'] == 'admin',
              ),
            ),
          ),
        ),
        if (!kIsWeb) ...[
          const Text(
            '将当前计划和最近 10 次训练的组次、不适标记存到本机，离线可读 7 天。离线时可能看不到其他设备的更新或删除。',
          ),
          Wrap(
            children: [
              TextButton(
                onPressed: busy ? null : () => perform(downloadTraining),
                child: const Text('保存离线计划与历史'),
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () => perform(() async {
                        _trainingEpoch++;
                        await authSession.clearTraining();
                        if (mounted) notify('已清除离线计划与历史，草稿和待同步记录保留');
                      }),
                child: const Text('清除离线计划与历史'),
              ),
            ],
          ),
        ],
      ]),
      panel(
        '训练历史',
        workouts.isEmpty
            ? [const InfoStrip('还没有确认的训练记录', icon: Icons.history)]
            : [
                WorkoutHistory(
                  records: workouts,
                  buildRow: (w) => ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text(
                      '${w['day']} · ${(w['exercises'] as List).map((e) => e['name']).join('、')}',
                    ),
                    subtitle: Text(
                      w['source'] == 'legacy'
                          ? '旧版动作记录'
                          : w['pending_progression'] == true
                          ? '有待确认的训练调整'
                          : '${w['summary']?['summary'] ?? ''}${w['ai_review'] == null ? ' · 基础复盘' : ' · 已有 AI 复盘'}',
                    ),
                    children: [
                      for (final e in w['exercises']) ...[
                        Text('${e['name']} · ${e['weight_basis'] ?? ''}'),
                        for (int i = 0; i < (e['sets'] as List).length; i++)
                          Text(
                            '第 ${i + 1} 组：${e['sets'][i]['weight_kg']} kg × ${e['sets'][i]['reps']} · RPE ${e['sets'][i]['rpe']}${e['sets'][i]['pain'] == true ? ' · 有不适' : ''}',
                          ),
                        if ('${e['notes'] ?? ''}'.isNotEmpty)
                          Text('动作感受：${e['notes']}'),
                      ],
                      if (w['duration_minutes'] != null)
                        Text('本次用时 ${w['duration_minutes']} 分钟'),
                      if ('${w['notes'] ?? ''}'.isNotEmpty)
                        Text('整体感受：${w['notes']}'),
                      WorkoutReview(record: Map<String, dynamic>.from(w)),
                      if (w['plan_id'] != null &&
                          w['plan_progression'] == null &&
                          w['source'] != 'legacy')
                        progressionFor(w),
                      if (w['source'] != 'legacy' && w['ai_review'] == null)
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => perform(() async {
                                  await request(
                                    '/workouts/${w['id']}/review',
                                    method: 'POST',
                                    body: {
                                      'coach_id':
                                          coachReminders.settings.coachId,
                                    },
                                  );
                                  await loadCoachProfile();
                                  await refresh();
                                }),
                          child: const Text('生成 AI 私教复盘'),
                        ),
                    ],
                  ),
                ),
              ],
      ),
    ],
  );
  String get mealDay {
    final day = nutrition?['day'];
    if (day is! String) throw Exception('请先刷新当天饮食');
    return day;
  }

  MealPart currentPart() {
    final entry = (catalog?['foods'] as List? ?? [])
        .where((e) => e['id'] == food)
        .firstOrNull;
    if (entry == null) throw Exception('请选择食物');
    final weight = number(grams);
    if (weight <= 0 || weight > 3000) {
      throw Exception('每项可食重量应大于 0 且不超过 3000 克');
    }
    return MealPart(food, entry['name'], weight, portionSource);
  }

  Future<void> editPart(MealPart part) async {
    final form = GlobalKey<FormState>();
    var amount = part.grams;
    var source = part.source;
    final updated = await showDialog<MealPart>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(part.name),
        content: SingleChildScrollView(
          child: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  initialValue: '${part.grams}',
                  decoration: const InputDecoration(labelText: '可食重量 / g'),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  validator: (text) {
                    final value = double.tryParse(text ?? '');
                    if (value == null ||
                        !value.isFinite ||
                        value <= 0 ||
                        value > 3000) {
                      return '请输入大于 0 且不超过 3000 的克重';
                    }
                    amount = value;
                    return null;
                  },
                ),
                DropdownButtonFormField<String>(
                  initialValue: source,
                  decoration: const InputDecoration(labelText: '份量来源'),
                  items: [
                    for (final label in portionLabels.entries)
                      DropdownMenuItem(
                        value: label.key,
                        child: Text(label.value),
                      ),
                  ],
                  onChanged: (value) => source = value ?? source,
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.pop(
                  context,
                  MealPart(part.id, part.name, amount, source),
                );
              }
            },
            child: const Text('更新草稿'),
          ),
        ],
      ),
    );
    if (!mounted || updated == null) return;
    final index = mealDraft.parts.indexOf(part);
    if (index >= 0) changeMeal(() => mealDraft.parts[index] = updated);
  }

  Future<void> saveMeal() async {
    if (mealDraft.pending == null) {
      mealDraft.prepare(
        mealDay,
        mealType,
        single: mealDraft.parts.isEmpty ? currentPart() : null,
      );
    }
    final body = mealDraft.pending!;
    await persistMeal();
    if (!mounted || !identical(mealDraft.pending, body)) return;
    try {
      await request(
        body.containsKey('items') ? '/meals/batch' : '/meals',
        method: 'POST',
        body: body,
      );
    } on ApiFailure catch (e) {
      if (e.status >= 400 && e.status < 500 && e.status != 408) {
        mealDraft.pending = null;
        await persistMeal();
      }
      if (mealDraft.pending == null) await refreshNutrition();
      rethrow;
    } catch (_) {
      if (mounted) unawaited(refreshNutrition());
      rethrow;
    }
    if (!mounted || !identical(body, mealDraft.pending)) return;
    setState(() {
      mealDraft.clear();
      grams.clear();
      portionSource = 'unknown';
    });
    await persistMeal();
    notify('饮食已记录');
    await refreshNutrition();
  }

  Widget nutritionPage() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      panel('当天营养 · ${nutrition?['day'] ?? ''}', [
        const Text('按北京时间计算当天摄入，营养目标根据当前画像估算。'),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, box) => Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final entry in {
                'kcal': '热量',
                'protein': '蛋白质',
                'fat': '脂肪',
                'carbs': '碳水',
              }.entries)
                SizedBox(
                  width: box.maxWidth < 300
                      ? box.maxWidth
                      : box.maxWidth < 700
                      ? (box.maxWidth - 12) / 2
                      : (box.maxWidth - 36) / 4,
                  child: nutrientProgress(entry.key, entry.value),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        select(
          '今天记录完整度',
          nutrition?['diary']?['status'] ?? 'unknown',
          {'unknown': '未确认', 'partial': '只记录了一部分', 'complete': '今天已全部记录'},
          (v) {
            perform(() async {
              await request(
                '/nutrition/diary',
                method: 'PUT',
                body: {'status': v, 'notes': ''},
              );
              await refresh();
            });
          },
        ),
        InfoStrip(
          nutrition?['interpretation'] ?? '未确认完整度时，不能据此判断全天摄入不足。',
          icon: Icons.edit_note,
        ),
        if (nutrition?['target_status'] != 'ready')
          Text(
            nutrition?['target_status'] == 'stale'
                ? '请刷新以更新营养目标。'
                : nutrition?['target_status'] == 'needs_review'
                ? '请查看营养目标设置与适用情况，当前资料不适合自动估算。'
                : '先保存画像，才能估算每日营养目标。',
          ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: () async {
            await Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => NutritionGuidancePage(
                  request: (p, m, b) => request(p, method: m, body: b),
                  openHealth: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => HealthDataPage(
                        deviceSync: deviceSync,
                        request: (p, m, b) => request(p, method: m, body: b),
                      ),
                    ),
                  ),
                ),
              ),
            );
            if (mounted) {
              await refresh();
            }
          },
          icon: const Icon(Icons.tune),
          label: const Text('营养目标与依据'),
        ),
      ]),
      panel('记录当天这一餐', [
        const Text('营养按每100克可食部分计算，请核对生熟状态与来源。品牌食品可按包装标签新增。'),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: busy || mealDraft.pending != null
              ? null
              : () => openLibrary(kind: 'foods'),
          icon: const Icon(Icons.search),
          label: const Text('打开食物库'),
        ),
        OutlinedButton.icon(
          icon: const Icon(Icons.qr_code),
          label: const Text('录入包装标签'),
          onPressed: busy || mealDraft.pending != null
              ? null
              : () => perform(() async {
                  final id = await Navigator.of(context).push<String>(
                    MaterialPageRoute(
                      builder: (_) => LabelForm(
                        request: (p, m, b) => request(p, method: m, body: b),
                      ),
                    ),
                  );
                  if (id == null || !mounted) return;
                  await refreshCatalog();
                  if (mounted &&
                      (catalog!['foods'] as List).any((e) => e['id'] == id)) {
                    setState(() {
                      food = id;
                      grams.clear();
                      portionSource = 'unknown';
                    });
                  }
                }),
        ),
        OutlinedButton.icon(
          icon: const Icon(Icons.menu_book_outlined),
          label: const Text('我的配方与餐具份量'),
          onPressed: busy || mealDraft.pending != null
              ? null
              : () => perform(() async {
                  final today = mealDay;
                  final items = await Navigator.of(context)
                      .push<List<MealPart>>(
                        MaterialPageRoute(
                          builder: (_) => RecipeBook(
                            request: (p, m, b) =>
                                request(p, method: m, body: b),
                            parts: List.of(mealDraft.parts),
                            foods: {
                              for (final f in catalog?['foods'] ?? [])
                                f['id']: f['name'],
                            },
                          ),
                        ),
                      );
                  if (!mounted || items == null) return;
                  if (today != mealDay) throw Exception('日期已变化，请重新核对');
                  if (items.length + mealDraft.parts.length > 20) {
                    throw Exception('合并后超过 20 项，未加入草稿');
                  }
                  for (final part in items) {
                    mealDraft.add(part, today);
                  }
                  await persistMeal();
                }),
        ),
        if (mealDraft.pending != null) ...[
          Text(
            '${mealDraft.pending!['day']} · ${mealTypes[mealDraft.pending!['meal_type']]}',
          ),
          for (final part
              in mealDraft.pending!['items'] ?? [mealDraft.pending!])
            Text(
              "${(catalog?['foods'] as List? ?? []).where((f) => f['id'] == part['food_id']).firstOrNull?['name'] ?? part['food_id']} · ${part['grams']} g",
            ),
          const InfoStrip(
            '上次保存结果未知。请先核对日记，重试会沿用原来的内容和编号。',
            icon: Icons.sync_problem,
          ),
          action('重试上次保存', saveMeal),
          TextButton(
            onPressed: busy ? null : () => perform(refreshNutrition),
            child: const Text('刷新当天日记'),
          ),
          TextButton(
            onPressed: busy
                ? null
                : () => changeMeal(() => mealDraft.pending = null),
            child: const Text('已核对，结束重试'),
          ),
        ] else ...[
          select('餐次', mealType, mealTypes, (v) {
            mealType = v;
            unawaited(persistMeal());
          }),
          select(
            '食物',
            food,
            {
              for (final f in catalog?['foods'] ?? [])
                '${f['id']}': '${f['name']}',
            },
            (v) {
              food = v;
              portionSource = 'unknown';
            },
          ),
          field('可食重量 / g', grams),
          if ((((catalog?['foods'] as List? ?? [])
                          .where((e) => e['id'] == food)
                          .firstOrNull)?['portion_options']
                      as List? ??
                  [])
              .isNotEmpty)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('参考份量 · USDA'),
              subtitle: const Text('按相应食物的来源规格换算，填入克重后仍可修改。'),
              children: [
                for (final portion in (catalog!['foods'] as List).firstWhere(
                  (e) => e['id'] == food,
                )['portion_options'])
                  ListTile(
                    title: Text('${portion['label']} · ${portion['grams']} g'),
                    trailing: const Icon(Icons.north_west, size: 18),
                    subtitle: Text('${portion['source_measure']} · 可食部分参考'),
                    onTap: busy
                        ? null
                        : () => setState(() {
                            grams.text = '${portion['grams']}';
                            portionSource = 'estimated';
                          }),
                  ),
              ],
            ),
          select(
            '份量来源',
            portionSource,
            portionLabels,
            (v) => portionSource = v,
          ),
          OutlinedButton.icon(
            onPressed: busy
                ? null
                : () => perform(() async {
                    final part = currentPart();
                    mealDraft.add(part, mealDay);
                    unawaited(persistMeal());
                    grams.clear();
                    portionSource = 'unknown';
                  }),
            icon: const Icon(Icons.playlist_add),
            label: const Text('加入这餐，继续选食物'),
          ),
          if (mealDraft.parts.isNotEmpty) ...[
            Text('待确认 · ${mealTypes[mealType]} · ${mealDraft.day}'),
            for (final p in mealDraft.parts)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('${p.name} · ${p.grams} g'),
                subtitle: Text(portionLabels[p.source] ?? '未注明'),
                leading: IconButton(
                  tooltip: '修改份量',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: busy ? null : () => editPart(p),
                ),
                trailing: IconButton(
                  tooltip: '移除',
                  icon: const Icon(Icons.close),
                  onPressed: busy
                      ? null
                      : () => changeMeal(() => mealDraft.parts.remove(p)),
                ),
              ),
            const Text('仅保存上方清单。表单中的新食物需先加入这餐。'),
            OutlinedButton.icon(
              onPressed: busy ? null : () => perform(() => reviewMeal(const [])),
              icon: const Icon(Icons.calculate_outlined),
              label: const Text('预览清单营养与今日累计'),
            ),
            TextButton(
              onPressed: busy ? null : () => changeMeal(mealDraft.clear),
              child: const Text('清空这餐草稿'),
            ),
          ],
          action(
            mealDraft.parts.isEmpty
                ? '保存饮食'
                : '确认保存清单（${mealDraft.parts.length} 项）',
            saveMeal,
          ),
        ],
        OutlinedButton.icon(
          onPressed: busy || mealDraft.pending != null
              ? null
              : () => perform(analyzeMealPhoto),
          icon: const Icon(Icons.add_a_photo_outlined),
          label: const Text('识别餐食照片'),
        ),
        if (mealPhotoMessage != null) Text(mealPhotoMessage!),
      ]),
      for (final group in nutrition?['groups'] ?? [])
        panel('${group['label']} · ${group['totals']['kcal']} kcal', [
          Text(
            '蛋白质 ${group['totals']['protein']} g · 脂肪 ${group['totals']['fat']} g · 碳水 ${group['totals']['carbs']} g',
          ),
          if ((group['items'] as List).isEmpty) const Text('这餐还没有记录'),
          for (final m in group['items'])
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('${m['name']} · ${m['grams']} g'),
              subtitle: Text(
                '${m['nutrients']['kcal']} kcal · 蛋白质 ${m['nutrients']['protein']} g · 脂肪 ${m['nutrients']['fat']} g · 碳水 ${m['nutrients']['carbs']} g',
              ),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline),
                onPressed: busy
                    ? null
                    : () => perform(() async {
                        await request('/meals/${m['id']}', method: 'DELETE');
                        await refresh();
                      }),
              ),
            ),
        ]),
    ],
  );
  Widget nutrientProgress(String key, String label) {
    final metric = nutrition?['comparison'][key];
    if (metric == null) return const SizedBox.shrink();
    final unit = key == 'kcal' ? 'kcal' : 'g';
    final target = metric['target'];
    final excess = (metric['excess'] as num?)?.toDouble() ?? 0;
    final ratio = ((metric['percent'] as num?)?.toDouble() ?? 0) / 100;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.soft,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                label,
                style: const TextStyle(fontSize: 13, color: AppColors.muted),
              ),
              if (target != null && metric['percent'] != null)
                Text(
                  '${(ratio * 100).round()}%',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: excess > 0
                        ? const Color(0xff914410)
                        : AppColors.primary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${metric['consumed']} $unit',
            style: const TextStyle(
              fontSize: 24,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          Text(
            target == null ? '目标待设置' : '目标 $target $unit',
            style: const TextStyle(fontSize: 12, color: AppColors.muted),
          ),
          const SizedBox(height: 6),
          if (target != null) ...[
            LinearProgressIndicator(
              value: ratio.clamp(0.0, 1.0),
              minHeight: 6,
              semanticsLabel:
                  "$label 已记录 ${metric['consumed']} $unit，目标 $target $unit",
              backgroundColor: const Color(0xffd9dfe8),
              color: excess > 0 ? Colors.orange.shade700 : null,
            ),
            const SizedBox(height: 6),
            Text(
              excess > 0
                  ? '超出目标 $excess $unit'
                  : '距目标还差 ${metric['remaining']} $unit',
              style: const TextStyle(fontSize: 12, color: AppColors.muted),
            ),
          ],
        ],
      ),
    );
  }

  Widget analysisPage() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      panel('动作分类与动作库', [
        const Text('按关节动作和训练部位查找，查看示范与要点。'),
        const SizedBox(height: 12),
        FilledButton.icon(
          icon: const Icon(Icons.menu_book_outlined),
          label: const Text('浏览动作分类'),
          onPressed: () => openLibrary(kind: 'exercises'),
        ),
      ]),
      panel('实时动作训练', [
        const InfoStrip(
          '支架取景 → 侧面角度确认 → 耳机测试 → 实时姿态计次与语音提示。',
          icon: Icons.videocam_outlined,
        ),
        const SizedBox(height: 12),
        select('实时检测动作', liveExercise, {
          for (final e in catalog?['exercises'] ?? [])
            if (e['realtime_supported'] == true) e['id']: e['name'],
        }, (v) => liveExercise = v),
        ...[
          for (final e in catalog?['exercises'] ?? [])
            if (e['id'] == liveExercise) ...[
              Text(e['view']),
              TextButton.icon(
                icon: const Icon(Icons.menu_book_outlined),
                label: Text("查看${e['name']}相关知识"),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => KnowledgePage(
                      exerciseId: e['id'],
                      exerciseName: e['name'],
                      request: (p, m, b) => request(p, method: m, body: b),
                    ),
                  ),
                ),
              ),
            ],
        ],
        const SizedBox(height: 12),
        FilledButton.icon(
          icon: const Icon(Icons.videocam),
          label: const Text('进入实时训练'),
          onPressed: liveExercise.isEmpty
              ? null
              : () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => LiveSession(
                      exerciseId: liveExercise,
                      history: LiveHistory.latest(
                        workouts,
                        liveExercise,
                        DateTime.now().toUtc().add(const Duration(hours: 8)),
                      ),
                      onFinish: (sets, minutes, captureId) => openWorkoutLog(
                        liveId: liveExercise,
                        detected: sets,
                        captureId: captureId,
                        minutes: minutes,
                      ),
                      assetBase: apiBase,
                      exerciseDetails: Map<String, dynamic>.from(
                        (catalog!['exercises'] as List).firstWhere(
                          (e) => e['id'] == liveExercise,
                        ),
                      ),
                    ),
                  ),
                ),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: liveExercise.isEmpty
              ? null
              : () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => MotionReplayPage(exerciseId: liveExercise),
                  ),
                ),
          icon: const Icon(Icons.fact_check_outlined),
          label: const Text('证据回放与双人标注'),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: () => Navigator.of(
            context,
          ).push(MaterialPageRoute<void>(builder: (_) => const BarPathPage())),
          icon: const Icon(Icons.timeline),
          label: const Text('本地截图 · 杠铃轨迹标注'),
        ),
        const SizedBox(height: 12),
        const Text('实时姿态检测支持 Android / iOS；Web 可运行本地证据回放。计次和节奏规则仍需真机与教练验证。'),
        const SizedBox(height: 12),
        const Text('请采取保护措施，不要为了录像尝试更大重量。'),
        action('上传训练录像', () => upload('video', exerciseId: liveExercise)),
        const SizedBox(height: 6),
        const Text(
          '支持 MP4/MOV，最大100MB。',
          style: TextStyle(fontSize: 12, color: AppColors.muted),
        ),
      ]),
      panel(
        '上传记录',
        media.isEmpty
            ? [const Text('还没有上传记录')]
            : [
                for (final m in media)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(m['kind'] == 'video' ? '训练录像' : '餐食照片'),
                    subtitle: Text(m['message']),
                  ),
              ],
      ),
    ],
  );

  Future<void> upload(String kind, {String? exerciseId}) async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: kind == 'meal'
          ? ['jpg', 'jpeg', 'png']
          : ['mp4', 'mov'],
      withData: true,
    );
    if (picked == null) return;
    final file = picked.files.single;
    final limit = (kind == 'meal' ? 10 : 100) * 1024 * 1024;
    if (file.size > limit) throw Exception('文件超过大小限制');
    if (file.bytes == null) throw Exception('无法读取文件');
    final ext = file.extension?.toLowerCase();
    final mime = kind == 'meal'
        ? (ext == 'png' ? 'image/png' : 'image/jpeg')
        : (ext == 'mov' ? 'video/quicktime' : 'video/mp4');
    final req = http.MultipartRequest('POST', Uri.parse('$apiBase/api/media'))
      ..fields['kind'] = kind
      ..fields['exercise_id'] = exerciseId ?? exercise
      ..files.add(
        http.MultipartFile.fromBytes(
          'file',
          file.bytes!,
          filename: file.name,
          contentType: MediaType.parse(mime),
        ),
      );
    final response = await http.Response.fromStream(
      await authSession.send(req).timeout(const Duration(minutes: 3)),
    );
    final result = jsonDecode(response.body);
    if (response.statusCode >= 400) throw Exception(result['detail']);
    await refresh();
    notify(result['message']);
  }

  Future<void> analyzeMealPhoto() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png'],
      withData: true,
    );
    if (picked == null || !mounted) return;
    final file = picked.files.single;
    if (file.bytes == null || file.size > 2 * 1024 * 1024) {
      throw Exception('请选择 2 MB 内的 JPG 或 PNG。');
    }
    final consent = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('发送照片识别？'),
        content: const Text('本次照片会发给已配置的视觉服务。结果只用于核对食物和份量，确认保存饮食后才计入日记。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('发送并识别'),
          ),
        ],
      ),
    );
    if (consent != true || !mounted) return;
    setState(() {
      mealPhotoMessage = null;
    });
    final epoch = privateViewEpoch;
    final today = mealDay;
    final result = await request(
      '/nutrition/meal-photo/analyze',
      method: 'POST',
      body: {
        'image_base64': base64Encode(file.bytes!),
        'consent_to_send': true,
      },
    );
    if (!mounted || hidden || epoch != privateViewEpoch || today != mealDay) return;
    final candidates = result['items'] as List? ?? [];
    if (candidates.isEmpty) {
      setState(() => mealPhotoMessage = result['message']);
      return;
    }
    await reviewMeal(candidates);
  }

  Future<void> reviewMeal(List candidates) async {
    final today = mealDay;
    final epoch = privateViewEpoch;
    final revision = privacyRevision;
    if (mealDraft.pending != null ||
        (mealDraft.parts.isNotEmpty && mealDraft.day != today)) {
      throw Exception('请先处理已有清单或待确认的保存请求');
    }
    final added = await Navigator.of(context).push<List<MealPart>>(
      MaterialPageRoute(
        builder: (_) => MealReview(
          day: today,
          foods: catalog?['foods'] ?? const [],
          existing: List.of(mealDraft.parts),
          candidates: candidates,
          request: (p, m, b) => request(p, method: m, body: b),
        ),
      ),
    );
    if (!mounted || added == null || added.isEmpty) return;
    if (hidden || epoch != privateViewEpoch || revision != privacyRevision ||
        today != mealDay || mealDraft.pending != null ||
        mealDraft.parts.length + added.length > 20) {
      throw Exception('日期、授权或清单已变化，未加入，请重新核对');
    }
    changeMeal(() {
      for (final part in added) {
        mealDraft.add(part, today);
      }
    });
    notify('已加入清单，请核对餐次并确认保存。');
  }

  static const pageTitles = [
    'AI 私教',
    '我',
    '训练计划',
    '饮食',
    'AI 陪训',
    '私教提醒',
    '训练记录与复盘',
  ];

  void navigate(int destination) {
    if (destination != tab) FocusManager.instance.primaryFocus?.unfocus();
    closeNavigation();
    if (destination != tab) setState(() => tab = destination);
  }

  void closeNavigation() {
    if (shellKey.currentState?.isDrawerOpen == true) {
      shellKey.currentState!.closeDrawer();
    }
  }

  Future<void> showCoachPrompt({String? coachId}) => perform(() async {
    final result = await request(
      '/coach/prompt?coach_id=${coachId ?? coachReminders.settings.coachId}',
    );
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${result['coach']['name']} · 性格与私教提示词'),
        content: SizedBox(
          width: 640,
          child: SingleChildScrollView(child: SelectableText(result['prompt'])),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  });

  Future<void> chooseCoach() async {
    await coachReminders.initialize();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * .86,
        ),
        child: CoachPicker(
          selectedId: coachReminders.settings.coachId,
          onPrompt: (id) => showCoachPrompt(coachId: id),
          onSelect: (CoachPersona persona) async {
            final config = coachReminders.settings.copy();
            if (config.coachId != persona.id) {
              config.coachId = persona.id;
              config.coachName = persona.name;
            }
            await coachReminders.save(config, askPermission: false);
            String? syncError;
            try {
              await syncReminderSettings(config);
            } catch (e) {
              syncError = '已在本机切换教练；服务器同步失败，请连接后保存设置重试。';
            }
            if (sheetContext.mounted) Navigator.of(sheetContext).pop();
            if (mounted && syncError != null) notify(syncError);
          },
        ),
      ),
    );
  }

  Widget navigationPanel() => SafeArea(
    child: ListView(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
          child: Row(
            children: [
              CoachAvatar(size: 40, coachId: coachReminders.settings.coachId),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '练伴',
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.5,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${coachReminders.settings.coachName} · ${personaFor(coachReminders.settings.coachId).style}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        for (final item in const [
          (0, Icons.chat_bubble_outline, 'AI 私教'),
          (3, Icons.restaurant_outlined, '饮食'),
          (2, Icons.fitness_center, '训练计划'),
          (6, Icons.history, '训练记录与复盘'),
          (4, Icons.videocam_outlined, 'AI 陪训'),
          (1, Icons.person_outline, '我'),
          (5, Icons.notifications_outlined, '私教提醒'),
        ])
          ListTile(
            leading: Icon(
              item.$2,
              size: 20,
              color: tab == item.$1 ? AppColors.primary : AppColors.muted,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6),
            ),
            title: Text(
              item.$3,
              style: TextStyle(
                fontWeight: tab == item.$1 ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
            selected: tab == item.$1,
            selectedTileColor: AppColors.selected,
            onTap: () => navigate(item.$1),
          ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 28, 16, 12),
          child: Text(
            '工具与资料',
            style: TextStyle(fontSize: 12, color: AppColors.muted),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.insights),
          title: const Text('训练工具与资料'),
          onTap: () {
            closeNavigation();
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => TrainingToolsPage(
                  request: (p, m, b) => request(p, method: m, body: b),
                  admin: authSession.user?['role'] == 'admin',
                ),
              ),
            );
          },
        ),
        ListTile(
          leading: const Icon(Icons.accessibility_new_outlined),
          title: const Text('活动度测量'),
          onTap: () {
            closeNavigation();
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => MobilityPage(
                  request: (p, m, b) => request(p, method: m, body: b),
                ),
              ),
            );
          },
        ),
        ListTile(
          leading: const Icon(Icons.people_outline),
          title: const Text('线上私教'),
          onTap: () {
            closeNavigation();
            onlinePage();
          },
        ),
        ListTile(
          leading: const Icon(Icons.monitor_heart_outlined),
          title: const Text('健康与恢复'),
          onTap: () {
            closeNavigation();
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => HealthDataPage(
                  deviceSync: deviceSync,
                  request: (p, m, b) => request(p, method: m, body: b),
                ),
              ),
            );
          },
        ),
        ListTile(
          leading: const Icon(Icons.menu_book_outlined),
          title: const Text('健身知识库'),
          onTap: () {
            closeNavigation();
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => KnowledgePage(
                  request: (p, m, b) => request(p, method: m, body: b),
                  admin: authSession.user?['role'] == 'admin',
                ),
              ),
            );
          },
        ),
        ListTile(
          leading: const Icon(Icons.science_outlined),
          title: const Text('研究与私教改进'),
          onTap: () {
            closeNavigation();
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ResearchPage(
                  request: (p, m, b) => request(p, method: m, body: b),
                  admin: authSession.user?['role'] == 'admin',
                ),
              ),
            );
          },
        ),
        ListTile(
          leading: const Icon(Icons.manage_accounts_outlined),
          title: const Text('账号与安全'),
          onTap: () {
            closeNavigation();
            Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const AccountPage()),
            );
          },
        ),
        ListTile(
          leading: const Icon(Icons.description_outlined),
          title: const Text('私教提示词'),
          onTap: () {
            closeNavigation();
            showCoachPrompt();
          },
        ),
        const SizedBox(height: 16),
      ],
    ),
  );

  List<Widget> headerActions() => [
    IconButton(
      onPressed: chooseCoach,
      tooltip: '切换桌宠教练',
      icon: const Icon(Icons.groups_outlined, size: 22),
    ),
    if (tab == 2 || tab == 3 || tab == 4)
      IconButton(
        onPressed: () => openLibrary(kind: tab == 3 ? 'foods' : 'exercises'),
        tooltip: tab == 3 ? '食物库' : '动作库',
        icon: Icon(
          tab == 3 ? Icons.restaurant_menu : Icons.fitness_center,
          size: 22,
        ),
      ),
    IconButton(
      onPressed: busy ? null : initialize,
      tooltip: '刷新数据',
      icon: const Icon(Icons.refresh, size: 22),
    ),
    const SizedBox(width: 8),
  ];

  Widget desktopHeader() => Padding(
    padding: const EdgeInsets.fromLTRB(32, 28, 24, 12),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  pageTitles[tab],
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                '练伴 · 我的训练空间',
                style: TextStyle(fontSize: 12, color: AppColors.muted),
              ),
            ],
          ),
        ),
        ...headerActions(),
      ],
    ),
  );

  Widget connectionState() => Padding(
    padding: const EdgeInsets.symmetric(vertical: 32),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          busy ? '正在加载你的训练空间' : '暂时无法加载训练资料',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 12),
        const Text('请检查服务连接后重试，已保存的记录会在连接恢复后显示。'),
        const SizedBox(height: 16),
        OutlinedButton.icon(
          onPressed: busy ? null : initialize,
          icon: const Icon(Icons.refresh),
          label: const Text('重新加载'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      // The 240px nav folds below 1100px; canvas has equal 32px gutters.
      final wide = box.maxWidth >= 1100;
      return Scaffold(
        key: shellKey,
        appBar: wide
            ? null
            : AppBar(title: Text(pageTitles[tab]), actions: headerActions()),
        drawer: wide ? null : Drawer(child: navigationPanel()),
        body: Row(
          children: [
            if (wide) SizedBox(width: 240, child: navigationPanel()),
            Expanded(
              child: Column(
                children: [
                  if (wide) desktopHeader(),
                  BusyLine(active: busy),
                  if (error != null)
                    MaterialBanner(
                      content: Text(error!),
                      actions: [
                        TextButton(
                          onPressed: () => setState(() => error = null),
                          child: const Text('关闭'),
                        ),
                      ],
                    ),
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Offstage(
                          offstage: rechecking && tab != 0,
                          child: IndexedStack(
                            index: tab,
                            children: [
                              TickerMode(
                                enabled: tab == 0,
                                child: CoachChat(
                                  request: (path, method, body) =>
                                      request(path, method: method, body: body),
                                  openArea: openGuidanceArea,
                                  guidanceToken: tab == 0 && !hidden && !rechecking && plans.isNotEmpty
                                      ? appliedRefresh
                                      : null,
                                  onProfileChanged: profileFromChat,
                                  refreshToken: chatRefreshToken,
                                  coachName: coachReminders.settings.coachName,
                                  coachId: coachReminders.settings.coachId,
                                  onChooseCoach: chooseCoach,
                                  reminderText: petReminderText,
                                  reminderRevision: petReminderRevision,
                                ),
                              ),
                              for (final (index, page) in [
                                profilePage,
                                trainingPage,
                                nutritionPage,
                                analysisPage,
                              ].indexed)
                                TickerMode(
                                  enabled: tab == index + 1,
                                  child: AppContent(
                                    maxWidth: page == profilePage ? 800 : 1040,
                                    child: catalog == null
                                        ? connectionState()
                                        : page(),
                                  ),
                                ),
                              TickerMode(
                                enabled: tab == 5,
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.all(24),
                                  child: Center(
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 760,
                                      ),
                                      child: ReminderPage(
                                        service: coachReminders,
                                        calendar: () async => Map.from(
                                          await request('/training/calendar'),
                                        ),
                                        sync: syncReminderSettings,
                                        onChooseCoach: chooseCoach,
                                        readSaved: () async =>
                                            ReminderSettings.fromJson(
                                              Map<String, dynamic>.from(
                                                await request(
                                                  '/coach/reminders',
                                                ),
                                              ),
                                            ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              TickerMode(
                                enabled: tab == 6,
                                child: AppContent(
                                  child: catalog == null
                                      ? connectionState()
                                      : historyPage(),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (rechecking && tab != 0)
                          Center(
                            child: OutlinedButton.icon(
                              onPressed: busy || hidden
                                  ? null
                                  : () => perform(refresh),
                              icon: const Icon(Icons.sync),
                              label: const Text('重新获取当前资料'),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}
