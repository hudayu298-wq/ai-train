import 'dart:async';
import 'dart:convert';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

import 'coaching_engine.dart';
import 'bar_tracker.dart';
import 'set_review.dart';
import 'session_review.dart';
import 'motion_evidence_panel.dart';
import 'motion_replay.dart';
import 'motion_replay_page.dart';
import '../exercise_reference.dart';
import '../ui_components.dart';

class LiveSession extends StatefulWidget {
  const LiveSession({
    super.key,
    required this.exerciseId,
    this.exerciseDetails,
    this.assetBase = 'http://127.0.0.1:8000',
    this.onFinish,
    this.history,
  });
  final String exerciseId;
  final LiveHistory? history;
  final Map<String, dynamic>? exerciseDetails;
  final String assetBase;
  final Future<bool> Function(List<int>, int, String)? onFinish;
  @override
  State<LiveSession> createState() => _LiveSessionState();
}

class _LiveSessionState extends State<LiveSession> with WidgetsBindingObserver {
  late CaptureGuide guide;
  late CoachingEngine engine;
  late MotionTrace trace;
  bool traceViewConfirmed = false;
  final tts = FlutterTts();
  final gate = CueGate();
  CameraController? camera;
  final tracker = BarTracker();
  bool tracking = false, autoLocate = false;
  bool get canTrack =>
      android &&
      camera?.description.lensDirection == CameraLensDirection.back &&
      [90, 270].contains(camera?.description.sensorOrientation);
  PoseDetector? detector;
  final clock = Stopwatch()..start();
  bool opening = false, processing = false, running = false, sound = true;
  bool angleConfirmed = false,
      audioConfirmed = false,
      ready = false,
      tempo = false;
  bool closing = false, useHistory = false;
  String? lastCue, lastReview;
  LiveHistory? get activeHistory => useHistory ? widget.history : null;
  int lastFrame = -200, reps = 0, latency = 0;
  String status = '点击开启相机，按示意框摆放支架';
  String? failure;
  int generation = 0;
  int motionGeneration = 0;
  SessionReview session = SessionReview([]);
  List<SetSnapshot> get completedSets => session.sets;
  int firstEvent = 0;
  int? finishedMinutes;
  int? trainingStarted;
  bool finishing = false;
  bool workoutEnded = false;
  final captureId = 'capture-${DateTime.now().microsecondsSinceEpoch}';
  bool get native =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);
  bool get android => defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    guide = CaptureGuide.all.firstWhere((g) => g.id == widget.exerciseId);
    engine = CoachingEngine(guide);
    trace = MotionTrace(widget.exerciseId);
    WidgetsBinding.instance.addObserver(this);
  }

  Future<void> speak(String text, {bool repetition = false}) async {
    if (!sound ||
        closing ||
        !gate.accept(text, clock.elapsedMilliseconds, repetition: repetition)) {
      return;
    }
    try {
      await tts.speak(text);
    } catch (e) {
      if (mounted && !closing) setState(() => failure = '语音播放失败，请重新测试耳机：$e');
    } finally {
      gate.speaking = false;
    }
  }

  Future<void> openCamera() async {
    if (opening || closing || camera != null) return;
    setState(() {
      opening = true;
      failure = null;
    });
    final token = ++generation;
    CameraController? next;
    try {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
      ]);
      final cameras = await availableCameras();
      if (cameras.isEmpty) throw Exception('没有可用相机');
      final back = cameras.where(
        (c) => c.lensDirection == CameraLensDirection.back,
      );
      next = CameraController(
        back.isNotEmpty ? back.first : cameras.first,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: android
            ? ImageFormatGroup.nv21
            : ImageFormatGroup.bgra8888,
      );
      await next.initialize();
      if (!mounted || closing || token != generation) {
        await next.dispose();
        return;
      }
      await next.lockCaptureOrientation(DeviceOrientation.portraitUp);
      detector ??= PoseDetector(
        options: PoseDetectorOptions(
          mode: PoseDetectionMode.stream,
          model: PoseDetectionModel.base,
        ),
      );
      await tts.setLanguage('zh-CN');
      await tts.setSpeechRate(.45);
      await tts.awaitSpeakCompletion(true);
      if (!mounted || closing || token != generation) {
        await next.dispose();
        return;
      }
      camera = next;
      await next.startImageStream(onFrame);
      if (mounted && !closing) setState(() => status = '按框摆放身体，等待关键部位稳定入框');
    } catch (e) {
      await next?.dispose();
      camera = null;
      if (mounted && !closing) setState(() => failure = '无法开启实时检测：$e');
    } finally {
      if (mounted && !closing) setState(() => opening = false);
    }
  }

  InputImage? inputImage(CameraImage image, CameraController c) {
    final rotation = InputImageRotationValue.fromRawValue(
      c.description.sensorOrientation,
    );
    final format = InputImageFormatValue.fromRawValue(image.format.raw);
    if (rotation == null ||
        image.planes.length != 1 ||
        (android && format != InputImageFormat.nv21) ||
        (!android && format != InputImageFormat.bgra8888)) {
      return null;
    }
    return InputImage.fromBytes(
      bytes: image.planes.first.bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format!,
        bytesPerRow: image.planes.first.bytesPerRow,
      ),
    );
  }

  Future<void> onFrame(CameraImage image) async {
    final c = camera;
    if (processing ||
        closing ||
        c == null ||
        clock.elapsedMilliseconds - lastFrame < 100) {
      return;
    }
    lastFrame = clock.elapsedMilliseconds;
    processing = true;
    final token = generation;
    final motionToken = motionGeneration;
    final started = clock.elapsedMilliseconds;
    try {
      final input = inputImage(image, c);
      if (input == null) {
        final result = engine.reject(
          'unsupported_format',
          started,
          active: running,
        );
        trace.add(
          ReplayFrame(
            started,
            1,
            running,
            0,
            0,
            {},
            externalReason: 'unsupported_format',
          ),
        );
        if (mounted) {
          setState(() {
            ready = false;
            status = result.message;
          });
        }
        return;
      }
      final poses = await detector!.processImage(input);
      if (!mounted ||
          closing ||
          token != generation ||
          motionToken != motionGeneration) {
        return;
      }
      final detectionMs = clock.elapsedMilliseconds - started;
      final rotated =
          c.description.sensorOrientation == 90 ||
          c.description.sensorOrientation == 270;
      // ML Kit Android emits rotation-corrected coordinates; iOS uses source axes.
      final w = android && rotated
          ? image.height.toDouble()
          : image.width.toDouble();
      final h = android && rotated
          ? image.width.toDouble()
          : image.height.toDouble();
      final points = <String, Joint>{};
      if (poses.length == 1) {
        for (final entry in poses.first.landmarks.entries) {
          points[entry.key.name.toLowerCase()] = Joint(
            entry.value.x / w,
            entry.value.y / h,
            entry.value.likelihood,
          );
        }
      }
      if (tracking && canTrack && (tracker.seed != null || autoLocate)) {
        if (poses.length != 1 ||
            detectionMs > 400 ||
            c.value.deviceOrientation != DeviceOrientation.portraitUp) {
          tracker.stop();
        } else {
          try {
            if (autoLocate && tracker.seed == null) {
              final joint = guide.id == 'squat' ? 'shoulder' : 'wrist';
              final anchors =
                  [points['left$joint'], points['right$joint']]
                      .whereType<Joint>()
                      .where((j) => j.confidence >= .75)
                      .toList()
                    ..sort((a, b) => b.confidence.compareTo(a.confidence));
              if (anchors.isNotEmpty) {
                final anchor = anchors.first;
                tracker.locate(
                  image,
                  c.description.sensorOrientation,
                  started,
                  Offset(anchor.x, anchor.y),
                );
              }
            }
            tracker.update(image, c.description.sensorOrientation, started);
          } catch (_) {
            tracker.stop();
          }
        }
      }
      final result = engine.process(
        points,
        started,
        active: running,
        aspect: w / h,
        tempoFeedback: tempo,
        poseCount: poses.length,
        detectionMs: detectionMs,
      );
      trace.add(
        ReplayFrame(started, w / h, running, poses.length, detectionMs, points),
      );
      setState(() {
        ready = result.ready;
        status = result.message;
        if (!result.ready) lastCue = null;
        if (result.cue != null) lastCue = result.cue;
        reps = result.reps;
        latency = detectionMs;
      });
      if (running && result.cue != null) {
        unawaited(speak(result.cue!, repetition: true));
      }
      if (running && !result.ready) {
        if (result.reason != 'stabilizing') {
          unawaited(speak('画面暂时不可用，已暂停判断。请在本组结束后查看拒判原因'));
        }
      }
    } catch (e) {
      if (mounted &&
          !closing &&
          token == generation &&
          motionToken == motionGeneration) {
        engine.reject('inference_error', started, active: running);
        trace.add(
          ReplayFrame(
            started,
            1,
            running,
            0,
            0,
            {},
            externalReason: 'inference_error',
          ),
        );
        setState(() {
          ready = false;
          running = false;
          failure = '检测失败，请重新打开页面：$e';
        });
      }
    } finally {
      processing = false;
    }
  }

  Future<void> releaseCamera() async {
    generation++;
    motionGeneration++;
    if (running) {
      final timestamp = clock.elapsedMilliseconds;
      engine.reject('paused', timestamp, active: true);
      trace.add(
        ReplayFrame(timestamp, 1, true, 0, 0, {}, externalReason: 'paused'),
      );
    }
    running = false;
    ready = false;
    angleConfirmed = false;
    engine.resetMotion();
    engine.validSince = null;
    tracker.reset();
    tracking = false;
    final old = camera;
    camera = null;
    await tts.stop();
    gate.speaking = false;
    if (old != null) {
      if (old.value.isStreamingImages) await old.stopImageStream();
      await old.dispose();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Permission dialogs may briefly inactivate the app before a camera exists.
    if (state == AppLifecycleState.inactive && camera == null) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      unawaited(
        releaseCamera().then((_) {
          if (mounted && !closing) setState(() => status = '已暂停，返回后请重新开启相机');
        }),
      );
    }
  }

  @override
  void dispose() {
    closing = true;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(shutdown());
    super.dispose();
  }

  Future<void> shutdown() async {
    await releaseCamera();
    while (processing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await detector?.close();
    trace.clear();
    if (native) {
      await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    }
  }

  Future<void> finishWorkout() async {
    if (finishing ||
        running ||
        completedSets.isEmpty ||
        widget.onFinish == null) {
      return;
    }
    setState(() => finishing = true);
    try {
      final minutes =
          finishedMinutes ??
          ((clock.elapsedMilliseconds - (trainingStarted ?? 0)) / 60000)
              .ceil()
              .clamp(1, 600);
      await releaseCamera();
      if (!mounted) return;
      setState(
        () => status = workoutEnded ? '检测已结束，请确认实际完成记录' : '相机已关闭。继续训练请重新开启相机。',
      );
      final proceed = await showDialog<bool>(
        context: context,
        builder: (_) => SessionReviewDialog(session, history: activeHistory),
      );
      if (!mounted || proceed != true) return;
      finishedMinutes = minutes;
      workoutEnded = true;
      setState(() => status = '检测已结束，请确认实际完成记录');
      final saved = await widget.onFinish!(
        [for (final s in completedSets) s.reps],
        minutes,
        captureId,
      );
      if (saved && mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => failure = '打开训练记录失败：$e');
    } finally {
      if (mounted) setState(() => finishing = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('${guide.name} · 实时训练')),
    body: ListView(
      padding: readingInsets(context, maxWidth: 600),
      children: [
        if (widget.exerciseDetails != null)
          ExpansionTile(
            title: const Text('本动作的关节动作、部位与注意细节'),
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: ExerciseReference(
                  exercise: widget.exerciseDetails!,
                  assetBase: widget.assetBase,
                  showDemo: false,
                ),
              ),
            ],
          ),
        if (!native)
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: InfoStrip(
              'Web 当前展示拍摄模板；实时姿态检测需在 Android / iOS 客户端运行。',
              icon: Icons.phone_android,
            ),
          ),
        Text(
          guide.instructions,
          style: const TextStyle(fontSize: 16, height: 1.6),
        ),
        const SizedBox(height: 12),
        AspectRatio(
          aspectRatio: camera?.value.isInitialized == true
              ? 1 / camera!.value.aspectRatio
              : .75,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: ColoredBox(
              color: const Color(0xff151a25),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (camera?.value.isInitialized == true)
                    CameraPreview(camera!),
                  IgnorePointer(
                    child: CustomPaint(painter: GuidePainter(guide, ready)),
                  ),
                  if (tracking && canTrack)
                    LayoutBuilder(
                      builder: (context, box) => GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (event) => setState(
                          () => tracker.reset(
                            Offset(
                              event.localPosition.dx / box.maxWidth,
                              event.localPosition.dy / box.maxHeight,
                            ),
                          ),
                        ),
                        child: CustomPaint(painter: BarOverlay(tracker)),
                      ),
                    ),
                  Positioned(
                    left: 16,
                    top: 12,
                    right: 16,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .72),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: 6,
                            horizontal: 10,
                          ),
                          child: Text(
                            running
                                ? '实时计次 $reps'
                                : '侧面机位 · ${guide.horizontal ? '卧姿' : '站姿'}取景',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        InfoStrip(
          running && ready && lastCue != null ? lastCue! : status,
          icon: running ? Icons.timer_outlined : Icons.videocam_outlined,
        ),
        const SizedBox(height: 8),
        if (canTrack)
          SwitchListTile(
            title: const Text('实验性杠铃跟踪 · 后置竖屏'),
            subtitle: Text(
              !tracking
                  ? '开启后点选杠铃片中心。仅在内存中比对图块，不参与计次、姿态判断或保存。'
                  : autoLocate && tracker.seed == null
                  ? '正在寻找圆形标记或杠铃片外缘，可随时点选。重新定位后另起轨迹。'
                  : tracker.lost
                  ? '跟踪中断。画面不清或存在相似位置，请重新点选。'
                  : tracker.seed == null
                  ? '固定手机，点按画面中的杠铃片中心。'
                  : '${tracker.automatic ? '自动候选 · ' : ''}最近 ${tracker.points.length} 帧 · 横向跨度占画宽 ${(tracker.spread * 100).toStringAsFixed(1)}% · ${tracker.rim ? '片缘候选' : '图块'}可能漂移。点击重新定位。',
            ),
            value: tracking,
            onChanged: (value) => setState(() {
              tracking = value;
              autoLocate = false;
              tracker.reset();
            }),
          ),
        if (canTrack && tracking)
          SwitchListTile(
            title: const Text('自动寻找杠铃片或标记'),
            subtitle: const Text('在手腕或肩附近寻找高对比圆形图案或完整片缘，可能误选。请核对位置，点按画面可手动修正。'),
            value: autoLocate,
            onChanged: (v) => setState(() {
              autoLocate = v;
              tracker.reset();
            }),
          ),
        Text('本次已结束 ${completedSets.length} 组检测；完成训练后需确认并保存实际组次。'),
        const SizedBox(height: 12),
        if (!running && lastReview != null)
          ExpansionTile(
            title: const Text('查看上一组复盘'),
            children: [
              Text(lastReview!),
              Text(session.restAdvice(activeHistory)),
            ],
          ),
        if (!running && completedSets.isNotEmpty)
          ExpansionTile(
            title: const Text('本次训练总结'),
            children: [Text(session.withGuidance(activeHistory))],
          ),
        MotionEvidencePanel(
          evidence: engine.evidence,
          dropped: engine.droppedEvidence,
        ),
        OutlinedButton.icon(
          onPressed: running
              ? null
              : () async {
                  await releaseCamera();
                  trace.clear();
                  traceViewConfirmed = false;
                  if (!context.mounted) return;
                  setState(() {});
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          MotionReplayPage(exerciseId: widget.exerciseId),
                    ),
                  );
                },
          icon: const Icon(Icons.fact_check_outlined),
          label: const Text('证据回放与双人标注'),
        ),
        SwitchListTile(
          title: const Text('仅在本页缓存关键点，供本人回放'),
          subtitle: const Text(
            '默认关闭；不含视频/音频，不上传、不交给AI。离页清除；关闭立即清除。最多6000帧或约4MB，满后停止采集。',
          ),
          value: trace.enabled,
          onChanged: running && !trace.enabled
              ? null
              : (v) => setState(() {
                  trace.clear();
                  traceViewConfirmed = false;
                  trace.enabled = v;
                  if (v) {
                    // A replay must include its own warm-up, not hidden old state.
                    engine.resetMotion();
                    engine.validSince = null;
                    engine.lastTimestamp = null;
                    engine.side = null;
                    ready = false;
                    status = '关键点缓存已开启，请重新稳定入框';
                  }
                }),
        ),
        if (trace.full) const Text('关键点缓存已满，采集已停止。已有证据仍可查看。'),
        if (trace.failure != null) Text(trace.failure!),
        if (trace.frames.isNotEmpty)
          TextButton(
            onPressed: () => setState(() {
              trace.clear();
              traceViewConfirmed = false;
            }),
            child: const Text('清除本地关键点缓存'),
          ),
        if (trace.frames.isNotEmpty)
          OutlinedButton(
            onPressed: running
                ? null
                : () => showDialog<void>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const Text('本人的本地关键点JSON'),
                      content: SizedBox(
                        width: 650,
                        child: SingleChildScrollView(
                          child: SelectableText(
                            jsonEncode(
                              trace.toJson(viewConfirmed: traceViewConfirmed),
                            ),
                          ),
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('关闭'),
                        ),
                      ],
                    ),
                  ),
            child: Text('查看本地轨迹JSON（${trace.frames.length}帧）'),
          ),

        if (failure != null)
          Text(failure!, style: const TextStyle(color: Colors.red)),
        if (native && camera == null)
          FilledButton(
            onPressed: opening || finishing || workoutEnded ? null : openCamera,
            child: Text(opening ? '开启中…' : '开启相机'),
          ),
        if (native) Text('本地处理 · 最近一次检测 ${latency}ms · 开发规则，计次未经真机评测'),
        CheckboxListTile(
          value: angleConfirmed,
          title: const Text('已确认正侧面拍摄，画面主角是本人'),
          onChanged: running
              ? null
              : (v) => setState(() => angleConfirmed = v ?? false),
        ),
        SwitchListTile(
          value: sound,
          title: const Text('语音播报'),
          onChanged: (v) {
            setState(() {
              sound = v;
              audioConfirmed = false;
            });
            if (!v) unawaited(tts.stop());
          },
        ),
        if (sound) ...[
          OutlinedButton(
            onPressed: native && camera != null
                ? () => speak('耳机测试，你将听到训练次数与取景提示')
                : null,
            child: const Text('测试耳机声音'),
          ),
          CheckboxListTile(
            value: audioConfirmed,
            title: const Text('已在耳机中听到提示'),
            onChanged: (v) => setState(() => audioConfirmed = v ?? false),
          ),
        ],
        if (widget.history case final LiveHistory history)
          SwitchListTile(
            value: useHistory,
            title: const Text('参考近期同动作记录'),
            subtitle: Text(
              useHistory
                  ? '${history.reference}\n${history.advice}'
                  : '仅本次参考近 28 天内最多 3 次已确认记录，用于休息和下次训练建议。开启语音后，首组开始时会播报提示。',
            ),
            onChanged: running
                ? null
                : (value) => setState(() => useHistory = value),
          ),
        SwitchListTile(
          value: tempo,
          title: const Text('实验性节奏提示'),
          subtitle: const Text('在周期短于 1.2 秒或比本组前两次均值缩短至少 25% 时提醒。仅供复核。'),
          onChanged: running ? null : (v) => setState(() => tempo = v),
        ),
        FilledButton(
          onPressed:
              !native ||
                  !ready ||
                  !angleConfirmed ||
                  (sound && !audioConfirmed) ||
                  running ||
                  workoutEnded
              ? null
              : () {
                  engine.startSet();
                  firstEvent = engine.droppedEvidence + engine.evidence.length;
                  motionGeneration++;
                  if (trace.enabled) traceViewConfirmed = true;
                  trainingStarted ??= clock.elapsedMilliseconds;
                  setState(() {
                    lastCue = null;
                    running = true;
                    reps = 0;
                  });
                  final personal = engine.setNumber == 1 ? activeHistory : null;
                  unawaited(speak(personal?.spoken ?? '开始本组训练'));
                },
          child: const Text('开始本组'),
        ),
        OutlinedButton(
          onPressed: !running
              ? null
              : () {
                  motionGeneration++;
                  final timestamp = clock.elapsedMilliseconds;
                  engine.endSet(timestamp);
                  final review = reviewSet(engine);
                  trace.add(ReplayFrame(timestamp, 1, false, 0, 0, {}));
                  setState(() {
                    running = false;
                    session = SessionReview([
                      ...completedSets,
                      SetSnapshot.capture(engine, generation, firstEvent),
                    ]);
                    lastReview = review;
                  });
                  final trend = completedSets.length > 1
                      ? '\n\n${session.trend}'
                      : '';
                  engine.resetMotion();
                  unawaited(tts.stop());
                  showDialog<void>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const Text('组间复盘'),
                      scrollable: true,
                      content: Text(
                        '$review$trend\n\n${session.restAdvice(activeHistory)}\n\n检测结果仅供复核。结束训练后请确认实际次数、重量和感受。',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('知道了'),
                        ),
                      ],
                    ),
                  );
                },
          child: const Text('结束本组'),
        ),
        if (widget.onFinish != null)
          FilledButton.icon(
            onPressed: running || opening || finishing || completedSets.isEmpty
                ? null
                : finishWorkout,
            icon: const Icon(Icons.task_alt),
            label: Text(finishing ? '正在结束检测…' : '结束训练并记录复盘'),
          ),
        const Text(
          '取景框是摆位参考，不会自动验证拍摄角度或识别杠铃。检测可能跟踪画面中其他人，开始前请确认。视频不录制、不上传；语音使用系统音频输出，耳机需自行连接。',
        ),
      ],
    ),
  );
}

class SessionReviewDialog extends StatelessWidget {
  const SessionReviewDialog(this.review, {super.key, this.history});
  final LiveHistory? history;
  final SessionReview review;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('本次训练总结'),
    scrollable: true,
    content: Text(review.withGuidance(history)),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: const Text('返回'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, true),
        child: const Text('去核对记录'),
      ),
    ],
  );
}

class GuidePainter extends CustomPainter {
  GuidePainter(this.guide, this.ready);
  final CaptureGuide guide;
  final bool ready;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(
      size.width * .08,
      size.height * (guide.horizontal ? .20 : .08),
      size.width * .84,
      size.height * (guide.horizontal ? .60 : .84),
    );
    final paint = Paint()
      ..color = ready ? const Color(0xff91b7ff) : Colors.white70
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(16)),
      paint,
    );
    final body = Paint()
      ..color = Colors.white24
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;
    Offset at(double x, double y) => Offset(size.width * x, size.height * y);
    if (guide.horizontal) {
      canvas.drawCircle(
        at(.24, .45),
        size.width * .035,
        body..style = PaintingStyle.stroke,
      );
      canvas.drawLine(at(.29, .49), at(.65, .49), body);
      canvas.drawLine(at(.4, .49), at(.44, .33), body);
      canvas.drawLine(at(.65, .49), at(.75, .66), body);
      canvas.drawLine(at(.18, .57), at(.67, .57), body);
    } else {
      canvas.drawCircle(
        at(.5, .22),
        size.width * .04,
        body..style = PaintingStyle.stroke,
      );
      canvas.drawLine(at(.5, .28), at(.5, .55), body);
      canvas.drawLine(at(.5, .55), at(.4, .8), body);
      canvas.drawLine(at(.5, .55), at(.6, .8), body);
      canvas.drawLine(at(.5, .34), at(.37, .52), body);
      canvas.drawLine(at(.5, .34), at(.63, .52), body);
    }
  }

  @override
  bool shouldRepaint(GuidePainter old) =>
      old.ready != ready || old.guide != guide;
}
