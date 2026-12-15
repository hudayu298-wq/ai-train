import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';

import 'api_failure.dart';
import 'request_id.dart';

import 'package:flutter/material.dart';

import 'profile_setup.dart';
import 'ui_theme.dart';
import 'ui_components.dart';

class OnlineCoachingChat extends StatefulWidget {
  const OnlineCoachingChat({
    super.key,
    required this.request,
    required this.path,
    required this.peer,
    required this.sourcesBuilder,
    this.allowVideo = false,
    this.videoBuilder,
  });

  final FitnessRequest request;
  final String path;
  final String peer;
  final WidgetBuilder sourcesBuilder;
  final bool allowVideo;
  final Widget Function(String)? videoBuilder;

  @override
  State<OnlineCoachingChat> createState() => _OnlineCoachingChatState();
}

class _OnlineCoachingChatState extends State<OnlineCoachingChat> {
  final _composer = TextEditingController();
  final _scroll = ScrollController();
  final _messages = <Map<String, dynamic>>[];
  late final AppLifecycleListener _lifecycle;
  Timer? _poll;
  bool _loading = false;
  bool _foreground = true, _covered = false, _verified = false, _queued = false;
  int _generation = 0, _delay = 2;
  bool get _visible => _foreground && !_covered;
  bool _sending = false;
  bool _hasOlder = false;
  String? _revision;
  String? _loadError;
  String? _sendError;
  String? _requestId;
  String? _attemptText, _seen, _marking;
  Map? _video;
  Map<String, String>? _attachment;
  Future<void> _chooseNote() async {
    final revision = _revision;
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['txt', 'csv', 'md'],
        withReadStream: true,
      );
      if (!mounted || picked == null) return;
      final file = picked.files.single;
      if (file.size > 8192 || file.readStream == null) {
        throw const FormatException();
      }
      final bytes = <int>[];
      await for (final chunk in file.readStream!) {
        if (bytes.length + chunk.length > 8192) throw const FormatException();
        bytes.addAll(chunk);
      }
      final content = utf8.decode(bytes);
      if (content.trim().isEmpty || content.contains('\x00')) {
        throw const FormatException();
      }
      if (!mounted || _sending || revision != _revision) return;
      setState(() {
        _attachment = {'name': file.name, 'content': content};
        _requestId = null;
        _sendError = null;
      });
    } catch (_) {
      if (mounted) setState(() => _sendError = '请选择 8 KB 以内、UTF-8 编码的文本文件');
    }
  }

  Route<dynamic>? _picker;

  Future<void> _openVideo(String id) async {
    if (widget.videoBuilder == null) return;
    _covered = true;
    _suspend();
    await Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => widget.videoBuilder!(id)),
    );
    _covered = false;
    if (mounted) await _fetch();
  }

  Future<void> _chooseVideo() async {
    final stamp = _generation;
    try {
      final response = await widget.request(
        widget.path.replaceFirst(RegExp(r'/messages$'), '/sources'),
        'GET',
        null,
      );
      if (!mounted || stamp != _generation || !_verified) return;
      final videos = response['videos'] as List? ?? [];
      if (videos.isEmpty) {
        setState(() => _sendError = '暂无获授权的训练视频');
        return;
      }
      _covered = true;
      _suspend();
      final selected = await showModalBottomSheet<Map>(
        context: context,
        builder: (ctx) {
          _picker = ModalRoute.of(ctx);
          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final v in videos)
                  ListTile(
                    title: Text("训练视频 · ${v['exercise_id'] ?? ''}"),
                    subtitle: Text("${v['created_at'] ?? ''}"),
                    onTap: () => Navigator.pop(ctx, v),
                  ),
              ],
            ),
          );
        },
      );
      _picker = null;
      _covered = false;
      if (!mounted) return;
      if (selected != null && _generation == stamp + 1) {
        setState(() {
          _video = selected;
          _requestId = null;
          _sendError = null;
        });
      }
      await _fetch();
    } catch (e) {
      if (mounted) setState(() => _sendError = '视频不可用，请刷新授权资料');
    }
  }

  void _markRead() {
    if (!mounted ||
        !_verified ||
        !_visible ||
        _messages.isEmpty ||
        _marking != null ||
        ModalRoute.of(context)?.isCurrent != true ||
        !_scroll.hasClients ||
        _scroll.offset > 24) {
      return;
    }
    final id = _messages.last['id'] as String;
    if (_seen == id) return;
    _marking = id;
    final stamp = _generation;
    widget
        .request('${widget.path}/seen', 'POST', {
          'message_id': id,
          'revision': _revision,
        })
        .then<void>((_) {
          if (mounted && stamp == _generation) _seen = id;
        })
        .catchError((Object _) {})
        .whenComplete(() {
          _marking = null;
        });
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_markRead);
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _foreground = state == AppLifecycleState.resumed;
        if (!_foreground && _picker?.isCurrent == true) {
          _picker?.navigator?.pop();
        }
        if (_visible) {
          unawaited(_fetch());
        } else {
          _suspend();
        }
      },
    );
    unawaited(_fetch());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _lifecycle.dispose();
    _scroll.dispose();
    _composer.dispose();
    super.dispose();
  }

  void _suspend() {
    _poll?.cancel();
    _generation++;
    setState(() {
      _messages.clear();
      _verified = _loading = _queued = _hasOlder = false;
    });
  }

  void _clearDraft() {
    _attachment = null;
    _composer.clear();
    _video = null;
    _requestId = null;
    _attemptText = null;
    _sendError = null;
  }

  void _failure(Object error) {
    _verified = false;
    _loadError = '$error';
    _delay = (_delay * 2).clamp(2, 30).toInt();
    if (error is ApiFailure && [401, 403, 404, 409].contains(error.status)) {
      _messages.clear();
      _revision = null;
      _clearDraft();
    }
  }

  Future<void> _fetch({bool older = false}) async {
    if (!mounted || !_visible) return;
    if (_loading) {
      if (!older) _queued = true;
      return;
    }
    _poll?.cancel();
    final generation = _generation;
    final cursor = _messages.isEmpty
        ? ''
        : older
        ? '?before=${_messages.first['id']}'
        : '?after=${_messages.last['id']}';
    _loading = true;
    try {
      final result = await widget.request('${widget.path}$cursor', 'GET', null);
      if (!mounted || generation != _generation) return;
      final page = (result['messages'] as List)
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();
      final revision = result['revision'] as String;
      final changed = _revision != null && _revision != revision;
      final reset = result['reset'] == true;
      if (!older && cursor.isNotEmpty && !reset && result['more'] == true) {
        _queued = true;
      }
      _delay = 2;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _markRead();
      });
      if (_verified && !changed && !reset && !older && page.isEmpty) return;
      setState(() {
        _verified = true;
        if (changed || reset) {
          _messages.clear();
          _clearDraft();
        }
        if (changed && cursor.isNotEmpty && !reset) {
          _queued = true;
          _verified = false;
        } else if (_messages.isEmpty || older) {
          _messages.insertAll(0, page);
          _hasOlder = result['more'] == true;
        } else {
          _messages.addAll(page);
        }
        if (_requestId != null &&
            _attemptText == _composer.text.trim() &&
            page.any(
              (row) =>
                  row['mine'] == true &&
                  row['request_id'] == _requestId &&
                  row['text'] == _attemptText &&
                  row['attachment']?['name'] == _attachment?['name'] &&
                  row['attachment']?['content'] == _attachment?['content'],
            )) {
          _clearDraft();
        }
        _revision = revision;
        _loadError = null;
      });
    } catch (error) {
      if (mounted && generation == _generation) setState(() => _failure(error));
    } finally {
      if (mounted && generation == _generation && _visible) {
        _loading = false;
        final delay = _queued ? Duration.zero : Duration(seconds: _delay);
        _queued = false;
        _poll = Timer(delay, _fetch);
      }
    }
  }

  Future<void> _send() async {
    final text = _composer.text.trim();
    final revision = _revision;
    if (!_verified ||
        _sending ||
        text.isEmpty ||
        revision == null ||
        _loadError != null) {
      return;
    }
    if (_requestId == null || _attemptText != text) {
      _requestId = newRequestId();
      _attemptText = text;
    }
    final attempt = _requestId;
    setState(() {
      _sending = true;
      _sendError = null;
    });
    try {
      await widget.request(widget.path, 'POST', {
        'text': text,
        if (_attachment != null) 'attachment': _attachment,
        if (_video != null) 'video_id': _video!['id'],
        'request_id': _requestId,
        'revision': revision,
      });
      if (!mounted || attempt != _requestId) return;
      _clearDraft();
      await _fetch();
      if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
    } catch (error) {
      if (mounted && attempt == _requestId) {
        if (error is ApiFailure &&
            [401, 403, 404, 409].contains(error.status)) {
          _suspend();
          setState(() => _failure(error));
        } else {
          setState(() => _sendError = '发送结果未确认。$error');
        }
        await _fetch();
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Widget _bubble(Map<String, dynamic> message) {
    final mine = message['mine'] == true;
    final colors = Theme.of(context).colorScheme;
    final time = DateTime.tryParse('${message['created_at']}')?.toLocal();
    final timestamp = time == null
        ? ''
        : ' · ${MaterialLocalizations.of(context).formatShortDate(time)} '
              '${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(time))}';
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: EdgeInsets.only(
            left: mine ? 36 : 0,
            right: mine ? 0 : 36,
            bottom: 12,
          ),
          child: Column(
            crossAxisAlignment: mine
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              Text(
                '${mine ? '我' : widget.peer}$timestamp',
                style: Theme.of(context).textTheme.labelSmall,
              ),
              if (message['attachment'] != null)
                ExpansionTile(
                  title: Text(message['attachment']['name']),
                  children: [SelectableText(message['attachment']['content'])],
                ),
              if (message['video'] != null && widget.videoBuilder != null)
                TextButton.icon(
                  onPressed: () => _openVideo(message['video']['id']),
                  icon: const Icon(Icons.movie_outlined),
                  label: Text(
                    "训练视频 · ${message['video']['exercise_id'] ?? ''}",
                  ),
                ),
              const SizedBox(height: 4),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: mine ? AppColors.ink : colors.surface,
                  border: mine ? null : Border.all(color: AppColors.line),
                  borderRadius: BorderRadius.only(
                    topLeft: Radius.circular(mine ? 14 : 4),
                    topRight: Radius.circular(mine ? 4 : 14),
                    bottomLeft: const Radius.circular(14),
                    bottomRight: const Radius.circular(14),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: SelectableText(
                    message['text'] as String,
                    style: TextStyle(
                      color: mine ? Colors.white : colors.onSurface,
                      height: 1.55,
                      fontSize: 15,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.peer),
      actions: [
        IconButton(
          tooltip: '查看授权资料',
          icon: const Icon(Icons.fact_check_outlined),
          onPressed: () async {
            _covered = true;
            _suspend();
            await Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: widget.sourcesBuilder));
            _covered = false;
            if (mounted) await _fetch();
          },
        ),
      ],
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            children: [
              Expanded(
                child: _loadError != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(_loadError!, textAlign: TextAlign.center),
                              TextButton(
                                onPressed: _fetch,
                                child: const Text('重试'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : !_verified || _revision == null
                    ? const Center(child: CircularProgressIndicator())
                    : _messages.isEmpty
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: InfoStrip(
                            '还没有消息。可以先聊聊这次训练。',
                            icon: Icons.chat_bubble_outline,
                          ),
                        ),
                      )
                    : ListView.builder(
                        controller: _scroll,
                        reverse: true,
                        padding: const EdgeInsets.all(16),
                        itemCount: _messages.length + (_hasOlder ? 1 : 0),
                        itemBuilder: (context, index) {
                          if (index == _messages.length) {
                            return TextButton(
                              onPressed: () => _fetch(older: true),
                              child: const Text('加载更早的消息'),
                            );
                          }
                          return _bubble(
                            _messages[_messages.length - 1 - index],
                          );
                        },
                      ),
              ),
              if (_verified) ...[
                if (_attachment != null)
                  ExpansionTile(
                    title: Text('待发送 · ${_attachment!['name']}'),
                    subtitle: const Text('展开核对，发送后对方可查看和复制'),
                    children: [
                      SelectableText(_attachment!['content']!),
                      TextButton(
                        onPressed: _sending
                            ? null
                            : () => setState(() {
                                _attachment = null;
                                _requestId = null;
                              }),
                        child: const Text('移除附件'),
                      ),
                    ],
                  ),
                if (_video != null)
                  InputChip(
                    label: Text("已授权视频 · ${_video!['exercise_id'] ?? ''}"),
                    onDeleted: _sending
                        ? null
                        : () => setState(() {
                            _video = null;
                            _requestId = null;
                          }),
                  ),
                if (_sendError != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      _sendError!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      IconButton(
                        onPressed: _sending ? null : _chooseNote,
                        tooltip: '添加文本附件（TXT、CSV、MD）',
                        icon: const Icon(Icons.note_add_outlined),
                      ),
                      if (widget.allowVideo)
                        IconButton(
                          onPressed: _sending ? null : _chooseVideo,
                          tooltip: '引用授权训练视频',
                          icon: const Icon(Icons.attach_file),
                        ),
                      Expanded(
                        child: TextField(
                          controller: _composer,
                          readOnly: _sending,
                          minLines: 1,
                          maxLines: 4,
                          maxLength: 2000,
                          decoration: const InputDecoration(
                            labelText: '发消息',
                            counterText: '',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ValueListenableBuilder(
                        valueListenable: _composer,
                        builder: (context, value, child) {
                          final enabled =
                              !_sending &&
                              _revision != null &&
                              _loadError == null &&
                              value.text.trim().isNotEmpty;
                          return PressFeedback(
                            enabled: enabled,
                            child: FilledButton(
                              onPressed: enabled ? _send : null,
                              child: Text(
                                _sending
                                    ? '发送中'
                                    : _sendError != null &&
                                          _requestId != null &&
                                          value.text.trim() == _attemptText
                                    ? '重试发送'
                                    : '发送',
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}
