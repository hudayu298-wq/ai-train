import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

/// Rear Android portrait preview. Only a small luminance template survives a frame.
class BarTracker {
  Offset? seed;
  List<int>? template;
  final points = <Offset>[];
  int last = 0;
  (int, int, int)? _geometry;
  bool lost = false;
  Offset? _candidate;
  int _candidateAt = -1000;
  bool automatic = false;
  bool rim = false;
  bool _candidateRim = false;
  double get spread => points.isEmpty
      ? 0
      : points.map((p) => p.dx).reduce(math.max) -
            points.map((p) => p.dx).reduce(math.min);

  /// Look for a unique high-contrast circular hub near a visible wrist or
  /// shoulder. Require a second frame and never bridge gaps in the path.
  void locate(CameraImage frame, int rotation, int ms, Offset anchor) {
    if (seed != null ||
        frame.planes.length != 1 ||
        ![90, 270].contains(rotation) ||
        !anchor.dx.isFinite ||
        !anchor.dy.isFinite ||
        ms - _candidateAt < 120) {
      return;
    }
    final w = frame.height, h = frame.width, plane = frame.planes.first;
    final stride = plane.bytesPerRow, bytes = plane.bytes;
    if (stride < h || bytes.length < stride * w) return;
    int at(int x, int y) =>
        bytes[rotation == 90
            ? (w - 1 - x) * stride + y
            : x * stride + h - 1 - y];
    final ax = (anchor.dx * w).round(), ay = (anchor.dy * h).round();
    final hits = <(int, int, int)>[];
    for (int y = ay - 60; y <= ay + 60; y += 4) {
      for (int x = ax - 60; x <= ax + 60; x += 4) {
        if (x < 24 || y < 24 || x >= w - 24 || y >= h - 24) continue;
        final center = at(x, y);
        for (final r in [8, 12, 16, 20]) {
          final d = (r * .707).round();
          int score = 0, bright = 0, dark = 0;
          for (final (dx, dy) in [
            (r, 0),
            (-r, 0),
            (0, r),
            (0, -r),
            (d, d),
            (-d, d),
            (d, -d),
            (-d, -d),
          ]) {
            final inner = at(x + dx ~/ 2, y + dy ~/ 2);
            if ((center - inner).abs() > 45) continue;
            final contrast = inner - at(x + dx, y + dy);
            if (contrast >= 50) bright++;
            if (contrast <= -50) dark++;
            score += contrast.abs();
          }
          if (bright >= 7 || dark >= 7) hits.add((score, x, y));
        }
      }
    }
    // When no hub is visible, vote across the outer plate edge. The
    // centre must have local texture for subsequent patch tracking.
    final rims = <(int, int, int)>[];
    if (!hits.any((hit) => hit.$1 >= 1000)) {
      for (int y = ay - 40; y <= ay + 40; y += 4) {
        for (int x = ax - 40; x <= ax + 40; x += 4) {
          for (final r in [28, 36, 44, 56, 72, 92, 116]) {
            if (x < r + 4 || y < r + 4 || x >= w - r - 4 || y >= h - r - 4) {
              continue;
            }
            final d = (r * .707).round();
            var dark = 0, light = 0, score = 0;
            for (final (i, j) in [
              (r, 0),
              (-r, 0),
              (0, r),
              (0, -r),
              (d, d),
              (-d, d),
              (d, -d),
              (-d, -d),
            ]) {
              final delta =
                  at(x + i - i.sign * 4, y + j - j.sign * 4) -
                  at(x + i + i.sign * 4, y + j + j.sign * 4);
              if (delta > 40) light++;
              if (delta < -40) dark++;
              score += delta.abs();
            }
            if (light >= 7 || dark >= 7) rims.add((score, x, y));
          }
        }
      }
    }
    final useRim =
        rims.isNotEmpty &&
        (hits.isEmpty ||
            rims.map((p) => p.$1).reduce(math.max) >
                hits.map((p) => p.$1).reduce(math.max) * 1.25);
    if (useRim) {
      hits
        ..clear()
        ..addAll(rims);
    }
    int distance((int, int, int) p) => (p.$2 - ax).abs() + (p.$3 - ay).abs();
    hits.sort(
      (a, b) => b.$1 != a.$1
          ? b.$1.compareTo(a.$1)
          : distance(a).compareTo(distance(b)),
    );
    final previous = _candidate;
    final gap = ms - _candidateAt;
    _candidateAt = ms;
    _candidate = null;
    if (hits.isEmpty) return;
    final best = hits.first;
    if (hits.any(
      (p) =>
          p.$1 >= best.$1 * .85 &&
          ((p.$2 - best.$2).abs() > 12 || (p.$3 - best.$3).abs() > 12),
    )) {
      return;
    }
    final next = Offset(best.$2 / w, best.$3 / h);
    if (previous == null ||
        _candidateRim != useRim ||
        gap > 450 ||
        ((previous.dx - next.dx) * w).abs() > 12 ||
        ((previous.dy - next.dy) * h).abs() > 24) {
      _candidateRim = useRim;
      _candidate = next;
      return;
    }
    reset(next);
    rim = useRim;
    automatic = true;
  }

  void reset([Offset? start]) {
    rim = false;
    automatic = false;
    _candidate = null;
    _geometry = null;
    _candidateAt = -1000;
    seed = start;
    template = null;
    points.clear();
    lost = false;
  }

  void stop() {
    _candidate = null;
    template = null;
    seed = null;
    lost = true;
  }

  void update(CameraImage frame, int rotation, int ms) {
    if (seed == null || lost) return;
    final geometry = (frame.width, frame.height, rotation);
    if (frame.planes.length != 1 ||
        (rotation != 90 && rotation != 270) ||
        (template != null &&
            (ms <= last || ms - last > 450 || _geometry != geometry))) {
      stop();
      return;
    }
    _geometry = geometry;
    last = ms;
    final plane = frame.planes.first;
    final stride = plane.bytesPerRow, bytes = plane.bytes;
    final w = frame.height, h = frame.width;
    if (stride < h || bytes.length < stride * w) {
      stop();
      return;
    }
    int address(int x, int y) =>
        rotation == 90 ? (w - 1 - x) * stride + y : x * stride + h - 1 - y;
    final offsets = [
      for (int j = -12; j <= 12; j += 2)
        for (int i = -12; i <= 12; i += 2)
          address(16 + i, 16 + j) - address(16, 16),
    ];
    final x = (seed!.dx * w).round(), y = (seed!.dy * h).round();
    if (x < 12 || x >= w - 12 || y < 12 || y >= h - 12) {
      stop();
      return;
    }
    if (template == null) {
      final patch = [for (final d in offsets) bytes[address(x, y) + d]];
      if (patch.reduce(math.max) - patch.reduce(math.min) < 50) {
        stop();
        return;
      }
      template = patch;
    } else {
      final patch = template!;
      int cost(int a, int b) {
        final index = address(a, b);
        int sum = 0;
        for (int i = 0; i < patch.length; i++) {
          sum += (bytes[index + offsets[i]] - patch[i]).abs();
        }
        return sum;
      }

      final choices = <(int, int, int)>[];
      for (int j = y - 60; j <= y + 60; j += 4) {
        if (j < 12 || j >= h - 12) continue;
        for (int i = x - 28; i <= x + 28; i += 4) {
          if (i < 12 || i >= w - 12) continue;
          choices.add((cost(i, j), i, j));
        }
      }
      choices.sort((a, b) => a.$1.compareTo(b.$1));
      var match = choices.first;
      final bx = match.$2, by = match.$3;
      for (int j = by - 3; j <= by + 3; j++) {
        for (int i = bx - 3; i <= bx + 3; i++) {
          if (i < 12 || i >= w - 12 || j < 12 || j >= h - 12) continue;
          final score = cost(i, j);
          if (score < match.$1) match = (score, i, j);
        }
      }
      if (match.$1 > patch.length * 26 ||
          choices.any(
            (p) =>
                ((p.$2 - match.$2).abs() > 12 ||
                    (p.$3 - match.$3).abs() > 12) &&
                p.$1 <= match.$1 * 1.25 + patch.length * 3,
          )) {
        stop();
        return;
      }
      seed = Offset(match.$2 / w, match.$3 / h);
    }
    points.add(seed!);
    if (points.length > 300) points.removeAt(0);
  }
}

class BarOverlay extends CustomPainter {
  BarOverlay(this.tracker);
  final BarTracker tracker;
  @override
  void paint(Canvas canvas, Size size) {
    Offset at(Offset p) => Offset(p.dx * size.width, p.dy * size.height);
    final line = Paint()
      ..strokeWidth = 3
      ..color = tracker.lost ? Colors.orange : Colors.lightGreenAccent
      ..style = PaintingStyle.stroke;
    final points = tracker.points;
    for (int i = 1; i < points.length; i++) {
      canvas.drawLine(at(points[i - 1]), at(points[i]), line);
    }
    if (tracker.seed != null) canvas.drawCircle(at(tracker.seed!), 13, line);
  }

  @override
  bool shouldRepaint(BarOverlay oldDelegate) => true;
}
