import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

/// Magnifies a physical ruler. No photos, inferred distances or trial writes.
class RulerCamera extends StatefulWidget {
  const RulerCamera({super.key});
  @override
  State<RulerCamera> createState() => _RulerCameraState();
}

class _RulerCameraState extends State<RulerCamera> {
  CameraController? camera;
  late final AppLifecycleListener lifecycle;
  int generation = 0;
  bool opening = false, paused = false;
  double x = .5, y = .5;
  String? error;
  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused ||
            (state == AppLifecycleState.inactive && camera != null)) {
          setState(release);
        }
      },
    );
  }

  void release() {
    generation++;
    final old = camera;
    camera = null;
    paused = opening = false;
    if (old != null) unawaited(old.dispose());
  }

  @override
  void dispose() {
    lifecycle.dispose();
    release();
    super.dispose();
  }

  Future<void> open() async {
    if (opening || camera != null) return;
    final token = ++generation;
    setState(() {
      opening = true;
      error = null;
    });
    CameraController? next;
    try {
      final devices = await availableCameras();
      if (!mounted || generation != token) return;
      final device = devices.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
      );
      next = CameraController(
        device,
        ResolutionPreset.high,
        enableAudio: false,
      );
      await next.initialize();
      if (!mounted || token != generation) return;
      camera = next;
      next = null;
    } catch (_) {
      if (mounted && generation == token) error = '无法开启后置相机，请检查相机权限或直接手动读尺。';
    } finally {
      await next?.dispose();
      if (mounted && token == generation) setState(() => opening = false);
    }
  }

  Future<void> freeze(CameraController active) async {
    try {
      if (paused) {
        await active.resumePreview();
      } else {
        await active.pausePreview();
      }
      if (mounted && active == camera) {
        setState(() => paused = active.value.isPreviewPaused);
      }
    } catch (_) {
      if (mounted && active == camera) {
        setState(() {
          release();
          error = '预览中断，请重新打开。';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = camera;
    return Scaffold(
      appBar: AppBar(title: const Text('辅助读尺')),
      body: SafeArea(
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                '将实体尺刻度与脚趾放在同一画面。点按移动辅助线，双指放大查看。仅预览，不拍照、不上传、不自动填写。出现疼痛立即停止。',
              ),
            ),
            if (error != null) Text(error!),
            Expanded(
              child: active == null
                  ? Center(
                      child: FilledButton(
                        onPressed: opening ? null : open,
                        child: Text(opening ? '开启中…' : '开启后置相机'),
                      ),
                    )
                  : InteractiveViewer(
                      maxScale: 5,
                      child: Center(
                        child: AspectRatio(
                          aspectRatio:
                              MediaQuery.orientationOf(context) ==
                                  Orientation.portrait
                              ? 1 / active.value.aspectRatio
                              : active.value.aspectRatio,
                          child: LayoutBuilder(
                            builder: (context, box) => GestureDetector(
                              onTapUp: (event) => setState(() {
                                x = event.localPosition.dx / box.maxWidth;
                                y = event.localPosition.dy / box.maxHeight;
                              }),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  CameraPreview(active),
                                  Positioned(
                                    left: x * box.maxWidth,
                                    top: 0,
                                    bottom: 0,
                                    width: 1,
                                    child: const ColoredBox(
                                      color: Colors.amber,
                                    ),
                                  ),
                                  Positioned(
                                    top: y * box.maxHeight,
                                    left: 0,
                                    right: 0,
                                    height: 1,
                                    child: const ColoredBox(
                                      color: Colors.amber,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
            if (active != null)
              OutlinedButton(
                onPressed: () => freeze(active),
                child: Text(paused ? '恢复预览' : '暂停画面读尺'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('返回手动记录'),
            ),
          ],
        ),
      ),
    );
  }
}
