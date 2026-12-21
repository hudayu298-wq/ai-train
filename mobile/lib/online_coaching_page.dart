import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/services.dart' show StandardMessageCodec, MethodChannel;

import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;

import 'auth/session.dart';
import 'request_id.dart';
import 'online_coaching_chat.dart';
import 'review_feedback.dart';
import 'profile_setup.dart';
import 'ui_components.dart';

const _root = '/online-coaching';
const _scopes = {'plans': '训练计划', 'videos': '训练视频', 'analysis': 'AI动作观察与训练复盘'};
const _status = {
  'pending': '等待处理',
  'approved': '审核通过',
  'rejected': '未通过',
  'active': '服务中',
  'ended': '已结束',
  'declined': '已拒绝',
};

class OnlineCoachingPage extends StatefulWidget {
  const OnlineCoachingPage({
    super.key,
    required this.request,
    this.admin = false,
    this.alerts,
  });
  final FitnessRequest request;
  final bool admin;
  final ValueNotifier<bool>? alerts;
  @override
  State<OnlineCoachingPage> createState() => _OnlineCoachingPageState();
}

class _OnlineCoachingPageState extends State<OnlineCoachingPage> {
  List coaches = [], orders = [], applications = [];
  Timer? orderTimer;
  void scheduleOrders() {
    orderTimer?.cancel();
    if (!mounted || !foreground) return;
    orderTimer = Timer(const Duration(seconds: 30), () async {
      if (!mounted || !foreground) return;
      if (busy || ModalRoute.of(context)?.isCurrent != true) {
        scheduleOrders();
        return;
      }
      final stamp = version;
      try {
        final next = await widget.request('$_root/orders', 'GET', null);
        if (mounted && stamp == version && !busy) {
          setState(() => orders = next as List);
        }
      } catch (_) {
        if (mounted && stamp == version && !busy) {
          setState(() {
            orders = [];
            error = '服务状态未能确认，请下拉刷新。';
          });
        }
      } finally {
        if (mounted && stamp == version) scheduleOrders();
      }
    });
  }

  late final AppLifecycleListener lifecycle;
  int version = 0;
  bool foreground = true;
  Map application = {};
  bool busy = true;
  String? error;
  final name = TextEditingController(),
      bio = TextEditingController(),
      qualifications = TextEditingController();
  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        foreground = state == AppLifecycleState.resumed;
        if (foreground) {
          unawaited(load());
        } else {
          orderTimer?.cancel();
          version++;
          setState(() {
            orders = [];
            applications = [];
          });
        }
      },
    );
    load();
  }

  @override
  void dispose() {
    orderTimer?.cancel();
    lifecycle.dispose();
    name.dispose();
    bio.dispose();
    qualifications.dispose();
    super.dispose();
  }

  Future<void> load() async {
    if (!mounted || !foreground) return;
    orderTimer?.cancel();
    final current = ++version;
    try {
      final c = await widget.request('$_root/coaches', 'GET', null);
      final o = await widget.request('$_root/orders', 'GET', null);
      final a = await widget.request('$_root/application', 'GET', null);
      final pending = widget.admin
          ? await widget.request('$_root/applications', 'GET', null)
          : [];
      if (!mounted || version != current) return;
      setState(() {
        coaches = c as List;
        orders = o as List;
        application = a as Map;
        applications = pending as List;
        error = null;
      });
    } catch (e) {
      if (mounted && current == version) {
        setState(() {
          orders = [];
          applications = [];
          error = '$e';
        });
      }
    } finally {
      if (mounted && current == version) {
        setState(() => busy = false);
        scheduleOrders();
      }
    }
  }

  Future<void> act(String path, Object? body, [String method = 'POST']) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.request('$_root$path', method, body);
      await load();
    } catch (e) {
      if (path.endsWith('/feedback')) {
        await load();
      }
      if (mounted) {
        setState(() {
          error = '$e';
          busy = false;
        });
      }
    }
  }

  Future<void> hire(Map coach) async {
    final selected = <String>{};
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text('聘请 ${coach['name']}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '接单后，教练可查看你勾选的现有和后续资料。健康原始记录、饮食及 AI 聊天不会共享。双方可在服务单发消息，结束服务时会清除对话。',
                ),
                for (final entry in _scopes.entries)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(entry.value),
                    value: selected.contains(entry.key),
                    onChanged: (v) => update(() {
                      if (v == true) {
                        selected.add(entry.key);
                      } else {
                        selected.remove(entry.key);
                      }
                    }),
                  ),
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
              child: const Text('授权并发起邀请'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) {
      await act('/orders', {
        'coach_id': coach['id'],
        'scopes': selected.toList(),
      });
    }
  }

  Future<void> inspect(Map order) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            CoachingSourcesPage(request: widget.request, order: order),
      ),
    );
    await load();
  }

  Future<void> openChat(Map order) async {
    final isCoach = order['coach_id'] == authSession.user?['id'];
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => OnlineCoachingChat(
          request: widget.request,
          path: '$_root/orders/${order['id']}/messages',
          peer:
              (isCoach ? order['student_name'] : order['coach_name'])
                  ?.toString() ??
              (isCoach ? '学员' : '教练'),
          allowVideo: (order['scopes'] as List? ?? []).contains('videos'),
          videoBuilder: (id) => CoachingSourcesPage(
            request: widget.request,
            order: order,
            videoId: id,
          ),
          sourcesBuilder: (_) =>
              CoachingSourcesPage(request: widget.request, order: order),
        ),
      ),
    );
    if (mounted) await load();
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: widget.admin ? 4 : 3,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('练伴 · 线上私教'),
        bottom: TabBar(
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          tabs: [
            const Tab(text: '请私教'),
            const Tab(text: '服务与建议'),
            const Tab(text: '教练入驻'),
            if (widget.admin) const Tab(text: '入驻审核'),
          ],
        ),
      ),
      body: Column(
        children: [
          BusyLine(active: busy),
          if (error != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Expanded(
            child: TabBarView(
              children: [
                RefreshIndicator(
                  onRefresh: load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: readingInsets(context),
                    children: [
                      const Text(
                        '让真人教练参与你的训练',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text('AI提供分析，教练给出人工建议，由你决定是否调整计划。本模块暂不收款。'),
                      ),
                      if (widget.alerts != null)
                        ValueListenableBuilder<bool>(
                          valueListenable: widget.alerts!,
                          builder: (context, value, _) => SwitchListTile(
                            title: const Text('本次登录的新消息提醒'),
                            subtitle: const Text(
                              '应用运行期间每分钟检查，系统暂停应用时可能延迟。通知不显示正文。',
                            ),
                            value: value,
                            onChanged: (v) => widget.alerts!.value = v,
                          ),
                        ),
                      if (!busy && error == null && coaches.isEmpty)
                        const ListTile(
                          title: Text('暂无可接单教练'),
                          subtitle: Text('教练完成入驻审核后将在这里展示。'),
                        ),
                      for (final c in coaches)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SectionHeading(
                                  '${c['name']}',
                                  icon: Icons.person_outline,
                                ),
                                const SizedBox(height: 10),
                                Text('${c['bio']}'),
                                const SizedBox(height: 6),
                                Text(
                                  "资质自述：${c['qualifications']}",
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                                const SizedBox(height: 12),
                                OutlinedButton(
                                  onPressed: busy ? null : () => hire(c as Map),
                                  child: const Text('聘请'),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                RefreshIndicator(
                  onRefresh: load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: readingInsets(context),
                    children: [
                      const SectionHeading(
                        '我的邀请、接单与人工建议',
                        icon: Icons.handshake_outlined,
                      ),
                      const SizedBox(height: 14),
                      if (!busy && error == null && orders.isEmpty)
                        const ListTile(
                          title: Text('暂无服务单'),
                          subtitle: Text('学员可在「请私教」发起邀请；教练在此处理接单。'),
                        ),
                      for (final o in orders)
                        Card(
                          elevation: 0,
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SectionHeading(
                                  "${o['coach_name']} · ${_status[o['status']] ?? o['status']}${(o['unread'] ?? 0) > 0 ? ' · ${o['unread']} 条未读' : ''}",
                                  icon: switch (o['status']) {
                                    'active' => Icons.chat_bubble_outline,
                                    'pending' => Icons.schedule,
                                    _ => Icons.history,
                                  },
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  '授权：${(o['scopes'] as List).map((s) => _scopes[s]).join('、')}',
                                ),
                                if (o['student_id'] != authSession.user?['id'])
                                  Text('学员：${o['student_name'] ?? '训练者'}'),
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    if (o['status'] == 'pending' &&
                                        o['coach_id'] ==
                                            authSession.user?['id']) ...[
                                      TextButton(
                                        onPressed: busy
                                            ? null
                                            : () => act(
                                                '/orders/${o['id']}/decision',
                                                {'action': 'accept'},
                                              ),
                                        child: const Text('接单'),
                                      ),
                                      TextButton(
                                        onPressed: busy
                                            ? null
                                            : () => act(
                                                '/orders/${o['id']}/decision',
                                                {'action': 'decline'},
                                              ),
                                        child: const Text('拒绝'),
                                      ),
                                    ],
                                    if (o['status'] == 'active') ...[
                                      TextButton(
                                        onPressed: busy
                                            ? null
                                            : () => openChat(o as Map),
                                        child: const Text('发消息'),
                                      ),
                                      TextButton(
                                        onPressed: busy
                                            ? null
                                            : () => inspect(o as Map),
                                        child: const Text('查看资料 / 写建议'),
                                      ),
                                    ],
                                    if ([
                                      'active',
                                      'pending',
                                    ].contains(o['status']))
                                      TextButton(
                                        onPressed: busy
                                            ? null
                                            : () => act(
                                                '/orders/${o['id']}/decision',
                                                {'action': 'end'},
                                              ),
                                        child: const Text('结束服务并撤权'),
                                      ),
                                  ],
                                ),
                                for (final r in (o['reviews'] as List? ?? []))
                                  ReviewFeedback(
                                    key: ValueKey(r['id']),
                                    review: r,
                                    respond:
                                        busy ||
                                            o['status'] != 'active' ||
                                            o['student_id'] == null ||
                                            o['student_id'] !=
                                                authSession.user?['id']
                                        ? null
                                        : (choice, version) async {
                                            await act(
                                              "/orders/${o['id']}/reviews/${r['id']}/feedback",
                                              {
                                                'choice': choice,
                                                'version': version,
                                              },
                                              'PUT',
                                            );
                                          },
                                  ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                ListView(
                  padding: readingInsets(context),
                  children: [
                    InfoStrip(
                      '入驻状态：${_status[application['status']] ?? '尚未申请'}',
                    ),
                    const Text('填写真实资料，由管理员人工审核后开放接单。重新提交将回到待审核状态。'),
                    TextField(
                      controller: name,
                      decoration: const InputDecoration(labelText: '教练姓名'),
                      maxLength: 80,
                    ),
                    TextField(
                      controller: bio,
                      decoration: const InputDecoration(labelText: '服务介绍与擅长方向'),
                      maxLines: 3,
                      maxLength: 2000,
                    ),
                    TextField(
                      controller: qualifications,
                      decoration: const InputDecoration(
                        labelText: '资质、证书信息与从业经历（自述）',
                      ),
                      maxLines: 3,
                      maxLength: 2000,
                    ),
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () => act('/application', {
                              'name': name.text.trim(),
                              'bio': bio.text.trim(),
                              'qualifications': qualifications.text.trim(),
                            }, 'PUT'),
                      child: const Text('提交人工审核'),
                    ),
                  ],
                ),
                if (widget.admin)
                  ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      const Text('请核实申请人的身份、证书和服务能力后再通过。'),
                      for (final a in applications)
                        ListTile(
                          title: Text('${a['name']} · ${_status[a['status']]}'),
                          subtitle: Text('${a['bio']}\n${a['qualifications']}'),
                          trailing: Wrap(
                            children: [
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => act(
                                        '/applications/${a['id']}/approve',
                                        null,
                                      ),
                                child: const Text('通过'),
                              ),
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => act(
                                        '/applications/${a['id']}/reject',
                                        null,
                                      ),
                                child: const Text('拒绝'),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class CoachingSourcesPage extends StatefulWidget {
  const CoachingSourcesPage({
    super.key,
    required this.request,
    required this.order,
    this.videoId,
  });
  final FitnessRequest request;
  final Map order;
  final String? videoId;
  @override
  State<CoachingSourcesPage> createState() => _CoachingSourcesPageState();
}

class _CoachingSourcesPageState extends State<CoachingSourcesPage> {
  Map? sources;
  late final AppLifecycleListener lifecycle;
  Timer? watch;
  int version = 0;
  String? lastRevision, reviewId, reviewText;
  bool foreground = true;
  bool submitting = false;
  String? previewId;
  MethodChannel? videoChannel;
  bool canPreview(Map item) =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      item['bytes'] is int &&
      item['bytes'] > 0;

  void openPreview(Map item) {
    closePreview();
    final current = version;
    final id = item['id'] as String;
    final length = item['bytes'] as int;
    final channel = MethodChannel('lianban/video/${newRequestId()}');
    channel.setMethodCallHandler((call) async {
      if (call.method != 'chunk' ||
          !mounted ||
          current != version ||
          videoChannel != channel) {
        return null;
      }
      final offset = call.arguments as int;
      if (offset < 0 || offset >= length) return null;
      final uri = Uri.parse('$apiBase/api$path/videos/$id').replace(
        queryParameters: {
          'preview': 'true',
          'revision': lastRevision!,
          'offset': '$offset',
        },
      );
      try {
        final stream = await authSession
            .send(http.Request('GET', uri))
            .timeout(const Duration(seconds: 10));
        final expected = (length - offset).clamp(0, 1048576);
        if (stream.statusCode != 206 ||
            stream.contentLength != expected ||
            stream.headers['content-range'] !=
                'bytes $offset-${offset + expected - 1}/$length') {
          await stream.stream.listen((_) {}).cancel();
          throw Exception('视频分段读取失败，请重新核对授权');
        }
        final result = await http.Response.fromStream(stream)
            .timeout(const Duration(seconds: 5));
        if (!mounted || version != current || videoChannel != channel) {
          return null;
        }
        return result.bodyBytes;
      } catch (e) {
        if (mounted && version == current && videoChannel == channel) {
          setState(() {
            invalidate();
            error = '播放中断，请刷新授权资料。';
          });
        }
        return null;
      }
    });
    setState(() {
      previewId = id;
      videoChannel = channel;
    });
  }

  void closePreview() {
    previewId = null;
    videoChannel?.setMethodCallHandler(null);
    videoChannel = null;
  }

  void invalidate() {
    watch?.cancel();
    closePreview();
    version++;
    sources = null;
    busy = false;
  }

  void discardDraft() {
    text.clear();
    lastRevision = reviewId = reviewText = null;
  }

  Future<void> checkRevision(int current) async {
    if (version != current || !mounted || sources == null) return;
    try {
      final latest = await widget.request(
        '$path/sources/revision',
        'GET',
        null,
      );
      if (!mounted || version != current) return;
      if (latest['revision'] != lastRevision) {
        setState(() {
          invalidate();
          discardDraft();
          error = '授权资料已变化，请刷新后重新核对';
        });
      } else {
        scheduleCheck(current);
      }
    } catch (e) {
      if (mounted && current == version) {
        setState(() {
          invalidate();
          error = '无法确认当前授权，请刷新。$e';
        });
      }
    }
  }

  void scheduleCheck(int current) {
    watch?.cancel();
    watch = Timer(const Duration(seconds: 20), () => checkRevision(current));
  }

  String? error;
  bool busy = false;
  final text = TextEditingController();
  String get path => '$_root/orders/${widget.order['id']}';
  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        foreground = state == AppLifecycleState.resumed;
        if (!foreground) {
          setState(invalidate);
        } else {
          unawaited(load());
        }
      },
    );
    load();
  }

  @override
  void dispose() {
    lifecycle.dispose();
    watch?.cancel();
    closePreview();
    text.dispose();
    super.dispose();
  }

  Future<void> load() async {
    if (!mounted || !foreground) return;
    setState(() {
      invalidate();
      busy = true;
    });
    final current = version;
    try {
      final v = await widget.request('$path/sources', 'GET', null);
      if (mounted && current == version) {
        if (lastRevision != v['revision']) discardDraft();
        lastRevision = v['revision'];
        scheduleCheck(current);
        setState(() {
          sources = v as Map;
          if (widget.videoId != null) {
            final videos = (v['videos'] as List? ?? [])
                .where((item) => item['id'] == widget.videoId)
                .toList();
            if (videos.isEmpty) {
              invalidate();
              error = '视频已不可用';
              return;
            }
            sources = {'videos': videos, 'revision': v['revision']};
          }
          error = null;
        });
      }
    } catch (e) {
      if (mounted && current == version) setState(() => error = '$e');
    } finally {
      if (mounted && current == version) setState(() => busy = false);
    }
  }

  Future<void> submit() async {
    if (busy || submitting || sources == null) return;
    final body = text.text.trim();
    if (body.isEmpty) {
      setState(() => error = '请先填写人工建议');
      return;
    }
    if (reviewText != body) {
      reviewText = body;
      reviewId = newRequestId();
    }
    final current = version;
    setState(() => submitting = true);
    try {
      await widget.request('$path/reviews', 'POST', {
        'text': body,
        'request_id': reviewId,
        'revision': sources!['revision'],
      });
      if (mounted && current == version) Navigator.pop(context);
    } catch (e) {
      if (mounted && current == version) {
        setState(() {
          invalidate();
          error = '$e，请刷新资料后再提交';
          busy = false;
        });
      }
    } finally {
      if (mounted) setState(() => submitting = false);
    }
  }

  Future<void> download(String id) async {
    if (busy || submitting || sources == null) return;
    final current = version;
    setState(() {
      closePreview();
      busy = true;
    });
    try {
      final uri = Uri.parse('$apiBase/api$path/videos/$id');
      final stream = await authSession
          .send(http.Request('GET', uri))
          .timeout(const Duration(seconds: 30));
      final response = await http.Response.fromStream(stream)
          .timeout(const Duration(seconds: 90));
      if (response.statusCode != 200) throw Exception('视频不可访问，请刷新授权状态');
      if (!mounted || version != current) return;
      await checkRevision(current);
      if (!mounted || version != current) return;
      await FilePicker.platform.saveFile(
        dialogTitle: '保存训练视频',
        fileName:
            'training-$id.${response.headers['content-type']?.contains('quicktime') == true ? 'mov' : 'mp4'}',
        bytes: response.bodyBytes,
      );
    } catch (e) {
      if (mounted && current == version) {
        setState(() {
          invalidate();
          error = '$e';
        });
      }
    } finally {
      if (mounted && current == version) setState(() => busy = false);
    }
  }

  String describe(dynamic value) {
    if (value is Map) {
      return value.entries
          .where(
            (e) => ![
              'id',
              'source_kind',
              'context_access',
              'profile_snapshot',
            ].contains(e.key),
          )
          .map((e) => '${_labels[e.key] ?? e.key}：${describe(e.value)}')
          .join('\n');
    }
    if (value is List) return value.map(describe).join('\n\n');
    return value?.toString() ?? '暂无';
  }

  static const _labels = {
    'name': '名称',
    'days': '训练日',
    'exercises': '动作',
    'exercise_id': '动作编号',
    'sets': '组数',
    'reps': '次数',
    'weight_kg': '重量kg',
    'rest_seconds': '组间休息秒',
    'ai_review': 'AI复盘',
    'summary': '总结',
    'observations': '观察',
    'evidence': '依据',
    'confidence': '置信程度',
    'day': '训练日期',
    'notes': '备注',
    'source': '来源',
    'status': '状态',
  };
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('授权资料与人工建议'),
      actions: [
        IconButton(
          onPressed: busy || submitting ? null : load,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: ListView(
      padding: readingInsets(context),
      children: [
        const Text('AI结论属于辅助建议。教练建议由学员自行判断，调整计划仍需学员确认。'),
        BusyLine(active: busy || submitting),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (sources != null) ...[
          for (final scope in _scopes.entries)
            if (sources!.containsKey(scope.key)) ...[
              Padding(
                padding: const EdgeInsets.only(top: 20),
                child: Text(
                  scope.value,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if ((sources![scope.key] as List).isEmpty) const Text('暂无可共享记录'),
              for (final item in sources![scope.key])
                if (scope.key == 'videos')
                  Column(
                    children: [
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text('训练视频 · ${item['exercise_id'] ?? ''}'),
                        subtitle: Wrap(
                          spacing: 8,
                          children: [
                            if (canPreview(item))
                              TextButton.icon(
                                icon: Icon(
                                  previewId == item['id']
                                      ? Icons.close
                                      : Icons.play_circle_outline,
                                ),
                                onPressed: busy || submitting
                                    ? null
                                    : () {
                                        if (previewId == item['id']) {
                                          setState(closePreview);
                                        } else {
                                          openPreview(item);
                                        }
                                      },
                                label: Text(
                                  previewId == item['id'] ? '关闭预览' : '应用内预览',
                                ),
                              ),
                            TextButton(
                              onPressed: busy || submitting
                                  ? null
                                  : () => download('${item['id']}'),
                              child: const Text('保存查看'),
                            ),
                          ],
                        ),
                      ),
                      if (previewId == item['id'] && videoChannel != null)
                        SizedBox(
                          height: 320,
                          child: AndroidView(
                            key: ValueKey(previewId),
                            viewType: 'lianban/private_video',
                            creationParams: {
                              'length': item['bytes'],
                              'channel': videoChannel!.name,
                            },
                            creationParamsCodec: const StandardMessageCodec(),
                          ),
                        ),
                    ],
                  )
                else
                  ExpansionTile(
                    title: Text(
                      '${item['name'] ?? item['day'] ?? item['exercise_name'] ?? 'AI分析'}',
                    ),
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: SelectableText(describe(item)),
                      ),
                    ],
                  ),
            ],
          if (widget.videoId == null &&
              widget.order['coach_id'] == authSession.user?['id']) ...[
            TextField(
              controller: text,
              readOnly: submitting,
              maxLines: 5,
              maxLength: 6000,
              decoration: const InputDecoration(
                labelText: '人工建议',
                hintText: '说明观察依据、调整建议和待学员确认的事项',
              ),
            ),
            FilledButton(
              onPressed: busy || submitting ? null : submit,
              child: const Text('提交建议供学员判断'),
            ),
          ],
        ],
      ],
    ),
  );
}
