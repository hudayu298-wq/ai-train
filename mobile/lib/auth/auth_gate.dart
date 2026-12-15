import 'package:flutter/material.dart';

import 'dart:async';

import '../workout_log.dart';
import '../app.dart';
import '../reminders/coach_reminders.dart';
import 'login_page.dart';
import 'session.dart';

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});
  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  Timer? timer;
  bool reconnecting = false;
  Future<void> reconnect() async {
    if (reconnecting || clearing || authSession.editors > 0) return;
    setState(() => reconnecting = true);
    try {
      await authSession.restore();
    } finally {
      if (mounted) setState(() => reconnecting = false);
    }
  }

  void sync() {
    if (mounted &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        authSession.offlineExercises != null &&
        ModalRoute.of(context)?.isCurrent == true) {
      unawaited(reconnect());
      return;
    }
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        authSession.user != null) {
      authSession.syncWorkouts().catchError(
        (Object _) {},
      ); // Leave failures queued for manual recovery.
    }
  }

  bool clearing = true;
  String? startupError;
  @override
  void initState() {
    super.initState();
    authSession.addListener(changed);
    timer = Timer.periodic(const Duration(minutes: 1), (_) => sync());
    start();
  }

  Future<void> start() async {
    setState(() {
      clearing = true;
      startupError = null;
    });
    try {
      await CoachReminders.clearLocalSession();
      if (!authSession.ready) await authSession.restore();
      sync();
    } catch (_) {
      if (mounted) startupError = '启动准备失败，请重试';
    } finally {
      if (mounted) setState(() => clearing = false);
    }
  }

  void changed() {
    if (authSession.user == null && authSession.offlineExercises != null) {
      setState(() {});
      return;
    }
    if (authSession.user == null) {
      setState(() {
        clearing = true;
        startupError = null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
      });
      CoachReminders.clearLocalSession().then(
        (_) {
          if (mounted) setState(() => clearing = false);
        },
        onError: (Object error, StackTrace stack) {
          if (mounted) {
            setState(() {
              clearing = false;
              startupError = '启动准备失败，请重试';
            });
          }
        },
      );
    } else if (mounted) {
      setState(() {});
      sync();
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    authSession.removeListener(changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (startupError != null) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(startupError!),
              const SizedBox(height: 16),
              FilledButton(onPressed: start, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (!authSession.ready || clearing) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final exercises = authSession.offlineExercises;
    if (authSession.user == null && exercises != null) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('连接失败，可用本机动作资料记录训练'),
                FilledButton(
                  onPressed: reconnecting
                      ? null
                      : () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => WorkoutLogPage(
                              exercises: exercises,
                              coachId: '',
                              onSaved: () async {},
                              request: (_, _, _) async =>
                                  throw Exception('离线中，请加入待同步列表，联网后重新登录'),
                            ),
                          ),
                        ),
                  child: const Text('离线记录训练'),
                ),
                TextButton(
                  onPressed: reconnecting ? null : reconnect,
                  child: const Text('重新连接'),
                ),
                TextButton(
                  onPressed: reconnecting
                      ? null
                      : () =>
                            setState(() => authSession.offlineExercises = null),
                  child: const Text('返回登录'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (authSession.user == null) return const LoginPage();
    return Home(key: ValueKey(authSession.user!['id']));
  }
}
