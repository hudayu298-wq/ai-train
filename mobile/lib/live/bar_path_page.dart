import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../ui_components.dart';

class _Frame {
  _Frame(this.name, this.image, this.gray);
  final String name;
  final ui.Image image;
  final Uint8List gray;

  static Future<_Frame> decode(PlatformFile file) async {
    final bytes = file.bytes;
    if (bytes == null || bytes.length > 2 * 1024 * 1024) {
      throw const FormatException('每张截图不能超过 2 MB');
    }
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: 400,
      allowUpscaling: false,
    );
    try {
      final image = (await codec.getNextFrame()).image;
      try {
        if (image.height > 1000 || image.height < 80 || image.width < 80) {
          throw const FormatException('请使用常规横屏或竖屏截图');
        }
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (data == null) throw const FormatException('无法读取截图');
        final gray = Uint8List(image.width * image.height);
        for (var i = 0; i < gray.length; i++) {
          gray[i] =
              (data.getUint8(i * 4) +
                  2 * data.getUint8(i * 4 + 1) +
                  data.getUint8(i * 4 + 2)) ~/
              4;
        }
        return _Frame(file.name, image, gray);
      } catch (_) {
        image.dispose();
        rethrow;
      }
    } finally {
      codec.dispose();
    }
  }

  // Local block matching suggests a similar patch, never an identified object.
  Offset? suggest(_Frame previous, Offset mark) {
    final w = image.width, h = image.height;
    final x = (mark.dx * w).floor(), y = (mark.dy * h).floor();
    const radius = 10;
    if (x < radius || x >= w - radius || y < radius || y >= h - radius) {
      return null;
    }
    final offsets = [
      for (int j = -radius; j <= radius; j += 2)
        for (int i = -radius; i <= radius; i += 2) j * w + i,
    ];
    final template = [for (final d in offsets) previous.gray[y * w + x + d]];
    if (template.reduce(math.max) - template.reduce(math.min) < 45) return null;
    int difference(int cx, int cy) {
      final center = cy * w + cx;
      var sum = 0;
      for (var i = 0; i < offsets.length; i++) {
        sum += (gray[center + offsets[i]] - template[i]).abs();
      }
      return sum;
    }

    final candidates = <({int cost, int x, int y})>[];
    for (
      int cy = math.max(radius, y - h ~/ 3);
      cy < math.min(h - radius, y + h ~/ 3);
      cy += 4
    ) {
      for (
        int cx = math.max(radius, x - w ~/ 5);
        cx < math.min(w - radius, x + w ~/ 5);
        cx += 4
      ) {
        candidates.add((cost: difference(cx, cy), x: cx, y: cy));
      }
    }
    if (candidates.isEmpty) return null;
    candidates.sort((a, b) => a.cost.compareTo(b.cost));
    final best = candidates.first;
    if (best.cost > offsets.length * 32 ||
        candidates
            .skip(1)
            .any(
              (c) =>
                  c.cost <= best.cost * 1.2 + offsets.length * 2 &&
                  ((c.x - best.x).abs() > radius ||
                      (c.y - best.y).abs() > radius),
            )) {
      return null;
    }
    var match = best;
    for (
      int cy = math.max(radius, best.y - 3);
      cy <= math.min(h - radius - 1, best.y + 3);
      cy++
    ) {
      for (
        int cx = math.max(radius, best.x - 3);
        cx <= math.min(w - radius - 1, best.x + 3);
        cx++
      ) {
        final cost = difference(cx, cy);
        if (cost < match.cost) match = (cost: cost, x: cx, y: cy);
      }
    }
    return Offset((match.x + 0.5) / w, (match.y + 0.5) / h);
  }
}

class BarPathPage extends StatefulWidget {
  const BarPathPage({super.key});
  @override
  State<BarPathPage> createState() => _BarPathPageState();
}

class _BarPathPageState extends State<BarPathPage> {
  final frames = <_Frame>[];
  final marks = <Offset>[];
  Offset? point;
  bool busy = false, suggested = false;
  String? error;

  void clear() {
    for (final frame in frames) {
      frame.image.dispose();
      frame.gray.fillRange(0, frame.gray.length, 0);
    }
    frames.clear();
    marks.clear();
    point = null;
    suggested = false;
    error = null;
  }

  @override
  void dispose() {
    clear();
    super.dispose();
  }

  Future<void> choose() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    final pending = <_Frame>[];
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['png', 'jpg', 'jpeg'],
        allowMultiple: true,
        withData: true,
      );
      if (picked == null || !mounted) return;
      if (picked.files.length < 2 || picked.files.length > 8) {
        throw const FormatException('请选取 2–8 张连续截图');
      }
      for (final file in picked.files) {
        final frame = await _Frame.decode(file);
        pending.add(frame);
        if (!mounted) return;
        if (frame.image.width != pending.first.image.width ||
            frame.image.height != pending.first.image.height) {
          throw const FormatException('画面比例或尺寸不一致，请使用固定机位、相同裁切的截图');
        }
      }
      setState(() {
        clear();
        frames.addAll(pending);
        pending.clear();
      });
    } on FormatException catch (e) {
      if (mounted) setState(() => error = e.message);
    } catch (_) {
      if (mounted) setState(() => error = '无法打开图片，请选择 JPG 或 PNG 截图');
    } finally {
      for (final frame in pending) {
        frame.image.dispose();
      }
      if (mounted) setState(() => busy = false);
    }
  }

  void confirm() {
    if (point == null || marks.length >= frames.length) return;
    setState(() {
      marks.add(point!);
      final i = marks.length;
      point = i == frames.length
          ? null
          : frames[i].suggest(frames[i - 1], marks.last);
      suggested = point != null;
    });
  }

  Widget editor() {
    final done = marks.length == frames.length;
    final frame = done ? frames.last : frames[marks.length];
    final ratio = frame.image.width / frame.image.height;
    final range = marks.map((p) => p.dx);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          done
              ? '已确认 ${marks.length} 个位置'
              : '第 ${marks.length + 1} / ${frames.length} 帧 · ${frame.name}',
        ),
        const SizedBox(height: 8),
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 440 * ratio),
            child: AspectRatio(
              aspectRatio: ratio,
              child: LayoutBuilder(
                builder: (context, box) => GestureDetector(
                  onTapUp: done
                      ? null
                      : (event) => setState(() {
                          point = Offset(
                            event.localPosition.dx / box.maxWidth,
                            event.localPosition.dy / box.maxHeight,
                          );
                          suggested = false;
                        }),
                  child: CustomPaint(
                    foregroundPainter: _PathPainter(
                      [...marks],
                      point,
                      suggested,
                    ),
                    child: RawImage(image: frame.image, fit: BoxFit.fill),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (!done) ...[
          Text(
            suggested
                ? '橙圈是相似图块候选。请核对，点按图片可改位置。'
                : point == null
                ? '点按画面中同一侧杠铃片的中心。看不清时请换图。'
                : '已标点，确认后进入下一帧。',
          ),
          FilledButton(
            onPressed: point == null ? null : confirm,
            child: const Text('确认这个位置'),
          ),
        ] else
          Text(
            '水平跨度约占画面宽度的 ${((range.reduce(math.max) - range.reduce(math.min)) * 100).toStringAsFixed(1)}%。连线仅示意已确认点的顺序。',
          ),
        if (marks.isNotEmpty)
          TextButton(
            onPressed: () => setState(() {
              point = marks.removeLast();
              suggested = false;
            }),
            child: const Text('撤销上一个标点'),
          ),
        if (marks.isEmpty)
          ExpansionTile(
            title: const Text('核对截图顺序'),
            children: [
              for (final (index, item) in frames.indexed)
                ListTile(
                  leading: SizedBox(
                    width: 42,
                    child: RawImage(image: item.image, fit: BoxFit.contain),
                  ),
                  title: Text('${index + 1} · ${item.name}'),
                  trailing: IconButton(
                    tooltip: '上移一帧',
                    icon: const Icon(Icons.arrow_upward),
                    onPressed: index == 0
                        ? null
                        : () => setState(() {
                            frames.insert(index - 1, frames.removeAt(index));
                            point = null;
                          }),
                  ),
                ),
            ],
          ),
        TextButton(
          onPressed: () => setState(clear),
          child: const Text('清除截图与标点'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('杠铃轨迹标注')),
    body: AppContent(
      maxWidth: 600,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('选择同一固定侧面机位的 2–8 张连续截图，每张不超过 2 MB。先核对顺序，再逐帧标记同一点。'),
          const SizedBox(height: 12),
          if (frames.isEmpty)
            OutlinedButton.icon(
              onPressed: busy ? null : choose,
              icon: const Icon(Icons.photo_library_outlined),
              label: const Text('选择本地截图'),
            ),
          if (busy) const LinearProgressIndicator(),
          if (error != null) Text(error!),
          if (frames.isNotEmpty) editor(),
          const SizedBox(height: 12),
          const InfoStrip(
            '仅在本页处理，退出清除。不上传、不写入训练记录。画面位移受视角影响，无法据此计算实际距离、速度或判定动作质量。',
            icon: Icons.lock_outline,
          ),
        ],
      ),
    ),
  );
}

class _PathPainter extends CustomPainter {
  _PathPainter(this.marks, this.point, this.suggested);
  final List<Offset> marks;
  final Offset? point;
  final bool suggested;
  @override
  void paint(Canvas canvas, Size size) {
    Offset at(Offset p) => Offset(p.dx * size.width, p.dy * size.height);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = Colors.lightGreenAccent;
    for (var i = 0; i < marks.length; i++) {
      final p = at(marks[i]);
      if (i > 0) canvas.drawLine(at(marks[i - 1]), p, stroke);
      canvas.drawCircle(p, 4, stroke);
    }
    if (point != null) {
      final p = at(point!);
      canvas.drawCircle(
        p,
        11,
        stroke
          ..color = Colors.black87
          ..strokeWidth = 5,
      );
      canvas.drawCircle(
        p,
        11,
        stroke
          ..color = (suggested ? Colors.orangeAccent : Colors.white)
          ..strokeWidth = 3,
      );
      canvas.drawCircle(p, 2, stroke..style = PaintingStyle.fill);
    }
  }

  @override
  bool shouldRepaint(_PathPainter oldDelegate) => true;
}
