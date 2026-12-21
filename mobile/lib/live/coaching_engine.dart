import 'dart:math' as math;

class CaptureGuide {
  const CaptureGuide(this.id, this.name, this.instructions, this.horizontal);
  final String id, name, instructions;
  final bool horizontal;
  static const all = [
    CaptureGuide(
      'bench',
      '平板杠铃卧推',
      '支架放在身体正侧面，镜头接近卧推凳高度。让头部、手臂、髋部和双脚入框，并为杠铃上下移动留出空间。',
      true,
    ),
    CaptureGuide(
      'squat',
      '高杠杠铃深蹲',
      '支架放在身体正侧面，镜头接近髋部高度。头部、双脚和杠铃全程入框，避免深蹲架遮挡。',
      false,
    ),
    CaptureGuide(
      'deadlift',
      '传统杠铃硬拉',
      '支架放在身体正侧面，镜头接近髋部高度。覆盖头部、双脚和地面杠铃，下俯时身体仍需在框内。',
      false,
    ),
  ];
}

class Joint {
  const Joint(this.x, this.y, this.confidence);
  final double x, y, confidence;
}

double? jointAngle(Joint a, Joint b, Joint c) {
  final ux = a.x - b.x, uy = a.y - b.y;
  final vx = c.x - b.x, vy = c.y - b.y;
  final length = math.sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy));
  if (length < 0.000001) return null;
  return math.acos(((ux * vx + uy * vy) / length).clamp(-1.0, 1.0)) *
      180 /
      math.pi;
}

class CoachingResult {
  const CoachingResult({
    required this.ready,
    required this.message,
    required this.reps,
    this.cue,
    this.reason,
  });
  final bool ready;
  final String message;
  final int reps;
  final String? cue;
  final String? reason;
}

/// Evidence describes detection, never a diagnosis or a confirmed training fact.
class MotionEvidence {
  const MotionEvidence({
    required this.kind,
    required this.setNumber,
    required this.timestampMs,
    required this.message,
    this.repNumber,
    this.startedMs,
    this.bottomMs,
    this.lowStartMs,
    this.lowExitMs,
    this.rangeChange = false,
    this.checkSides = false,
    this.minAngle,
    this.maxAngle,
    this.minVisibility,
    this.sideGap,
    this.pairedSamples = 0,
    this.tempoChange = false,
    this.samples,
    this.reason,
  });
  final String kind, message;
  final int setNumber, timestampMs;
  final int? repNumber, startedMs, bottomMs, samples;
  final double? minAngle, maxAngle, minVisibility, sideGap;
  final int pairedSamples;
  final bool tempoChange, rangeChange, checkSides;
  final int? lowStartMs, lowExitMs;

  // Half-open segments, from first movement to the third stable high frame.
  (int, int, int)? get phases {
    final start = startedMs, enter = lowStartMs, exit = lowExitMs;
    if (start == null ||
        enter == null ||
        exit == null ||
        start > enter ||
        enter >= exit ||
        exit > timestampMs) {
      return null;
    }
    return (enter - start, exit - enter, timestampMs - exit);
  }

  final String? reason;
  Map<String, dynamic> toJson() => {
    'kind': kind,
    'set_number': setNumber,
    'timestamp_ms': timestampMs,
    'message': message,
    if (reason != null) 'reason': reason,
    if (repNumber != null) 'rep_number': repNumber,
    if (startedMs != null) 'started_ms': startedMs,
    if (bottomMs != null) 'bottom_ms': bottomMs,
    if (lowStartMs != null) 'low_start_ms': lowStartMs,
    if (lowExitMs != null) 'low_exit_ms': lowExitMs,
    if (rangeChange) 'range_change': true,
    if (checkSides) 'check_sides': true,
    if (minAngle != null) 'min_angle_2d': minAngle,
    if (maxAngle != null) 'max_angle_2d': maxAngle,
    if (minVisibility != null) 'min_landmark_visibility': minVisibility,
    if (samples != null) 'samples': samples,
    if (kind == 'cycle') 'paired_samples': pairedSamples,
    if (sideGap != null) 'median_side_gap_2d': sideGap,
    if (tempoChange) 'tempo_change': true,
    'rule_version': CoachingEngine.ruleVersion,
    'engine_source_sha256': CoachingEngine.buildFingerprint,
    'estimator': CoachingEngine.estimator,
    'validated': false,
  };
}

/// Development thresholds, not validated form assessment. Angles use pixel-space
/// points (normalised x/y must be scaled to the same aspect before measuring).
class CoachingEngine {
  CoachingEngine(this.guide);
  static const ruleVersion = 'live-cycle-4';
  static const buildFingerprint = String.fromEnvironment(
    'LIVE_ENGINE_SHA',
    defaultValue: 'unrecorded',
  );
  static const estimator = 'ML Kit base / stream（底层模型构建号未提供）';
  static const rejectionMessages = {
    'no_person': '未检测到人物，请调整取景和光线',
    'multiple_people': '检测到多个人物，暂停判断；请清空取景区域',
    'missing_landmarks': '关键部位缺失或被遮挡，请调整机位',
    'low_visibility': '关键部位可见性不足，请检查遮挡和光线',
    'out_of_frame': '关键部位出框，请调整支架距离',
    'invalid_geometry': '坐标或画面比例无效，暂停判断',
    'stabilizing': '请保持机位，正在检查入框稳定性',
    'frame_gap': '画面中断超过500毫秒，已放弃未完成周期',
    'out_of_order': '帧时间未递增，已放弃未完成周期',
    'side_changed': '跟踪侧发生变化，请重新稳定入框',
    'slow_detection': '检测超过500毫秒，暂停判断并放弃未完成周期',
    'unsupported_format': '设备帧格式不支持，请结束后更换设备测试',
    'inference_error': '检测发生错误，请重新开启相机',
    'paused': '离页或切换后台，已放弃未完成周期',
    'incomplete_cycle': '本组结束时周期未完成，不计入次数',
    'short_cycle': '周期短于600毫秒，未计次；此阈值未经训练质量验证',
  };
  final CaptureGuide guide;
  int reps = 0;
  int setNumber = 0, droppedEvidence = 0;
  final _evidence = <MotionEvidence>[];
  List<MotionEvidence> get evidence => List.unmodifiable(_evidence);
  String? _lastReason;
  double? _minAngle, _maxAngle, _minVisibility;
  int _samples = 0;
  int? _bottomMs, _lowStartMs, _lowExitMs;
  String? side;
  int? lastTimestamp, validSince, motionStarted;
  bool armed = false, lowered = false;
  int highFrames = 0, lowFrames = 0;

  final _paired = <double>[];
  final _lowAngles = <double>[];
  final _durations = <int>[];
  int _different = 0;

  double _median(List<double> values) {
    values.sort();
    return (values[values.length ~/ 2] + values[(values.length - 1) ~/ 2]) / 2;
  }

  void _resetComparisons() {
    _durations.clear();
    _different = 0;
    _baseline = null;
    _shortened = 0;
  }

  void resetMotion() {
    _paired.clear();
    _lowAngles.clear();
    armed = false;
    lowered = false;
    highFrames = 0;
    lowFrames = 0;
    motionStarted = null;
    _minAngle = _maxAngle = _minVisibility = null;
    _samples = 0;
    _bottomMs = _lowStartMs = _lowExitMs = null;
  }

  double? _baseline;
  int _shortened = 0;
  String? compareRange(double angle) {
    _baseline ??= angle;
    _shortened = angle - _baseline! >= 15 ? _shortened + 1 : 0;
    if (_shortened < 2) return null;
    _shortened = 0;
    final joint = switch (guide.id) {
      'bench' => '肘',
      'squat' => '膝',
      _ => '髋',
    };
    return '$joint部低位投影角度连续大于基准，请核对机位和动作幅度';
  }

  void startSet() {
    _resetComparisons();
    setNumber++;
    reps = 0;
    _lastReason = null;
    resetMotion();
  }

  void _append(MotionEvidence item) {
    if (_evidence.length >= 500) {
      _evidence.removeAt(0);
      droppedEvidence++;
    }
    _evidence.add(item);
  }

  CoachingResult reject(String reason, int timestamp, {required bool active}) {
    resetMotion();
    _resetComparisons();
    validSince = null;
    final message = rejectionMessages[reason]!;
    if (active && reason != _lastReason) {
      _append(
        MotionEvidence(
          kind: 'rejection',
          setNumber: math.max(1, setNumber),
          timestampMs: timestamp,
          message: message,
          reason: reason,
        ),
      );
    }
    _lastReason = reason;
    return CoachingResult(
      ready: false,
      message: message,
      reps: reps,
      reason: reason,
    );
  }

  void endSet(int timestamp, {String reason = 'incomplete_cycle'}) {
    if (motionStarted != null) reject(reason, timestamp, active: true);
    resetMotion();
  }

  CoachingResult process(
    Map<String, Joint> points,
    int timestamp, {
    required bool active,
    required double aspect,
    bool tempoFeedback = false,
    int? poseCount,
    int detectionMs = 0,
  }) {
    if (lastTimestamp != null && timestamp <= lastTimestamp!) {
      return reject('out_of_order', timestamp, active: active);
    }
    final gap = lastTimestamp != null && timestamp - lastTimestamp! > 500;
    lastTimestamp = timestamp;
    if (detectionMs > 500) {
      return reject('slow_detection', timestamp, active: active);
    }
    if (!aspect.isFinite || aspect <= 0) {
      return reject('invalid_geometry', timestamp, active: active);
    }
    final count = poseCount ?? (points.isEmpty ? 0 : 1);
    if (count == 0) return reject('no_person', timestamp, active: active);
    if (count != 1) return reject('multiple_people', timestamp, active: active);
    if (gap) return reject('frame_gap', timestamp, active: active);
    final requiredNames = guide.id == 'bench'
        ? ['shoulder', 'elbow', 'wrist', 'hip', 'knee', 'ankle']
        : ['shoulder', 'hip', 'knee', 'ankle'];
    final names = switch (guide.id) {
      'bench' => ['shoulder', 'elbow', 'wrist'],
      'squat' => ['hip', 'knee', 'ankle'],
      _ => ['shoulder', 'hip', 'knee'],
    };
    // Never mix joints across sides. A high confidence cannot override framing.
    (String?, double, double?) inspect(String candidate) {
      var minimum = 1.0;
      var outside = false;
      for (final name in requiredNames) {
        final p = points['$candidate$name'];
        if (p == null) return ('missing_landmarks', -1, null);
        if (!p.x.isFinite ||
            !p.y.isFinite ||
            !p.confidence.isFinite ||
            p.confidence < 0 ||
            p.confidence > 1) {
          return ('invalid_geometry', 0, null);
        }
        minimum = math.min(minimum, p.confidence);
        outside |=
            p.x < .08 ||
            p.x > .92 ||
            p.y < (guide.horizontal ? .20 : .08) ||
            p.y > (guide.horizontal ? .80 : .92);
      }
      if (minimum < .7) return ('low_visibility', minimum, null);
      if (outside) return ('out_of_frame', minimum, null);
      Joint metric(String name) {
        final p = points['$candidate$name']!;
        return Joint(p.x * aspect, p.y, p.confidence);
      }

      final angle = jointAngle(
        metric(names[0]),
        metric(names[1]),
        metric(names[2]),
      );
      if (angle == null || !angle.isFinite) {
        return ('invalid_geometry', minimum, null);
      }
      return (null, minimum, angle);
    }

    final left = inspect('left');
    final right = inspect('right');
    if (left.$1 != null && right.$1 != null) {
      final failed = side == 'right' || (side == null && right.$2 > left.$2)
          ? right
          : left;
      return reject(failed.$1!, timestamp, active: active);
    }
    final useLeft =
        left.$1 == null &&
        (right.$1 != null ||
            side == 'left' ||
            (side == null && left.$2 >= right.$2));
    final best = useLeft ? 'left' : 'right';
    if (side != null && side != best) {
      side = best;
      return reject('side_changed', timestamp, active: active);
    }
    side = best;
    final angle = (useLeft ? left : right).$3!;
    validSince ??= timestamp;
    if (timestamp - validSince! < 800) {
      // Warming up is a status, not a new failure every frame.
      return CoachingResult(
        ready: false,
        message: rejectionMessages['stabilizing']!,
        reps: reps,
        reason: 'stabilizing',
      );
    }
    if (!active) {
      return CoachingResult(
        ready: true,
        message: '关键部位已入框；请手动确认侧面角度与人物',
        reps: reps,
      );
    }
    _lastReason = null;
    final low = guide.id == 'bench' ? 100 : 115;
    final high = guide.id == 'bench' ? 150 : 160;
    highFrames = angle > high ? highFrames + 1 : 0;
    lowFrames = angle < low ? lowFrames + 1 : 0;
    String? cue;
    if (!armed && highFrames >= 3) {
      armed = true;
    }
    if (armed && !lowered && angle < high) {
      motionStarted ??= timestamp;
    }
    // A shallow dip that returned to the top cannot lengthen the next rep.
    if (motionStarted != null && !lowered && highFrames >= 3) {
      resetMotion();
      armed = true;
    }
    if (motionStarted != null) {
      if (angle < low && _lowAngles.length < 180) _lowAngles.add(angle);
      // Only compare paired, clearly visible joints in the same frame.
      if (_samples < 180) {
        final opposite = best == 'left' ? 'right' : 'left';
        final pair = [
          for (final s in [best, opposite])
            for (final n in names) points['$s$n'],
        ];
        if (pair.every(
          (p) =>
              p != null &&
              p.confidence >= .85 &&
              p.confidence <= 1 &&
              p.x >= .08 &&
              p.x <= .92 &&
              p.y >= (guide.horizontal ? .20 : .08) &&
              p.y <= (guide.horizontal ? .80 : .92),
        )) {
          Joint other(int i) {
            final p = pair[i + 3]!;
            return Joint(p.x * aspect, p.y, p.confidence);
          }

          final second = jointAngle(other(0), other(1), other(2));
          if (second != null && second.isFinite) {
            _paired.add((angle - second).abs());
          }
        }
      }
      _minAngle = math.min(_minAngle ?? angle, angle);
      _maxAngle = math.max(_maxAngle ?? angle, angle);
      final visibility = (useLeft ? left : right).$2;
      _minVisibility = math.min(_minVisibility ?? visibility, visibility);
      _samples++;
    }
    if (armed && !lowered && lowFrames == 1) _lowStartMs = timestamp;
    if (lowered && lowFrames == 0) _lowExitMs ??= timestamp;
    if (armed && lowFrames >= 3) {
      lowered = true;
      _bottomMs ??= timestamp;
    }
    if (lowered && highFrames >= 3) {
      final duration = timestamp - (motionStarted ?? timestamp);
      if (duration >= 600) {
        reps++;
        final gap2d = _paired.length >= 5 && _paired.length * 4 >= _samples * 3
            ? _median(_paired)
            : null;
        _different = gap2d != null && gap2d >= 20 ? _different + 1 : 0;
        final checkSides = _different >= 2;
        if (checkSides) _different = 0;
        final faster =
            _durations.length == 2 &&
            duration <= (_durations.first + _durations.last) * .375;
        if (_durations.length < 2) _durations.add(duration);
        final range = compareRange(_median(_lowAngles));
        final feedback = [
          if (checkSides) '双侧投影角度连续出现差异，请在组间复核机位和遮挡',
          ?range,
          if (faster) '周期比本组前两次均值缩短至少四分之一，请复核节奏',
        ];
        final instruction = checkSides
            ? '组间请核对机位和遮挡'
            : range ??
                  (tempoFeedback && (duration < 1200 || faster)
                      ? '注意控制节奏'
                      : null);
        cue = instruction == null ? '第$reps次' : '第$reps次，$instruction';
        _append(
          MotionEvidence(
            kind: 'cycle',
            setNumber: math.max(1, setNumber),
            timestampMs: timestamp,
            message: feedback.isEmpty
                ? '完整高角度→低角度→高角度周期；不代表动作合格'
                : feedback.join('。'),
            sideGap: gap2d,
            pairedSamples: _paired.length,
            tempoChange: faster,
            repNumber: reps,
            startedMs: motionStarted,
            bottomMs: _bottomMs,
            lowStartMs: _lowStartMs,
            lowExitMs: _lowExitMs,
            rangeChange: range != null,
            checkSides: checkSides,
            minAngle: _minAngle,
            maxAngle: _maxAngle,
            minVisibility: _minVisibility,
            samples: _samples,
          ),
        );
      } else {
        return reject('short_cycle', timestamp, active: active);
      }
      resetMotion();
      // The return already supplied three stable top frames.
      armed = true;
    }
    return CoachingResult(
      ready: true,
      message: '实验性计次中 · 不代表动作质量合格',
      reps: reps,
      cue: cue,
    );
  }
}

/// Drops speech while busy and rate-limits repeated coaching; never queues stale cues.
class CueGate {
  int? lastSpoken;
  String? lastText;
  bool speaking = false;
  final _lastAdvice = <String, int>{};
  bool accept(String text, int now, {bool repetition = false}) {
    if (speaking) return false;
    if (lastSpoken != null && now - lastSpoken! < (repetition ? 1800 : 8000)) {
      return false;
    }
    if (lastText == text && lastSpoken != null && now - lastSpoken! < 12000) {
      return false;
    }
    // Rep numbers change even when the coaching instruction is identical.
    if (repetition && text.contains('，')) {
      final advice = text.substring(text.indexOf('，') + 1);
      final prior = _lastAdvice[advice];
      if (prior != null && now - prior < 12000) return false;
      _lastAdvice[advice] = now;
    }
    speaking = true;
    lastSpoken = now;
    lastText = text;
    return true;
  }
}

/// Read-only reference from the newest confirmed workouts, never replay data.
class LiveHistory {
  const LiveHistory(
    this.day,
    this.sets,
    this.reps,
    this.pain,
    this.strenuous, {
    this.sessions = 1,
    this.hardSessions = 0,
    this.restSeconds,
    this.restSamples = 0,
  });
  final String day;
  final int sets, reps, sessions, hardSessions, restSamples;
  final int? restSeconds;
  final bool pain, strenuous;

  static bool _working(Map s) =>
      (s['set_type'] ?? 'working') == 'working' &&
      s['assisted'] != true &&
      s['reps'] is int &&
      s['reps'] > 0;

  /// /workouts is ordered by day and creation time, newest first.
  static LiveHistory? latest(
    List<dynamic> records,
    String exerciseId,
    DateTime now,
  ) {
    final today = DateTime.utc(now.year, now.month, now.day);
    final rests = <int>[];
    final recent = <LiveHistory>[];
    (String, String)? setup;
    for (final record in records) {
      if (record is! Map ||
          record['day'] is! String ||
          record['exercises'] is! List) {
        continue;
      }
      final day = DateTime.tryParse("${record['day']}T00:00:00Z");
      if (day == null ||
          day.isAfter(today) ||
          today.difference(day).inDays >= 28) {
        continue;
      }
      final rows = (record['exercises'] as List).whereType<Map>().where(
        (row) => row['exercise_id'] == exerciseId && row['sets'] is List,
      );
      if (rows.isEmpty) continue;
      final groups = record['execution_groups'];
      final alternating =
          groups is List &&
          groups.any((g) => g is List && g.contains(exerciseId));
      final sets = <Map>[];
      final intervals = <int>[];
      final equipment = rows
          .map(
            (row) => (
              '${row['equipment_id'] ?? ''}',
              '${row['load_basis'] ?? 'catalog'}',
            ),
          )
          .toSet();
      for (final row in rows) {
        final entries = row['sets'] as List;
        sets.addAll(entries.whereType<Map>());
        if (alternating) continue;
        // Rest is stored on the preceding set. Never infer an interval
        // across an assisted set, warmup, exercise boundary or final set.
        for (var i = 0; i + 1 < entries.length; i++) {
          final a = entries[i], b = entries[i + 1];
          if (a is! Map || b is! Map || !_working(a) || !_working(b)) continue;
          final seconds = a['rest_seconds'];
          if (seconds is int && seconds > 0 && seconds <= 1800) {
            intervals.add(seconds);
          }
        }
      }
      final work = sets.where(_working).toList();
      final pain =
          sets.any((s) => s['pain'] == true) ||
          rows.any(
            (r) =>
                r['discomfort_area'] is String &&
                r['discomfort_area'].trim().isNotEmpty,
          );
      final hard =
          record['readiness'] == 'poor' ||
          record['completion_reason'] == 'fatigue' ||
          work.any((s) => s['rpe'] is num && s['rpe'] >= 9);
      if (work.isEmpty && !pain) continue;
      if (recent.isEmpty && equipment.length == 1) setup = equipment.single;
      if (!pain && equipment.length == 1 && setup == equipment.single) {
        rests.addAll(intervals);
      }
      recent.add(
        LiveHistory(
          record['day'],
          work.length,
          work.fold<int>(0, (sum, s) => sum + (s['reps'] as int)),
          pain,
          hard,
        ),
      );
      if (recent.length == 3) break;
    }
    if (recent.isEmpty) return null;
    final last = recent.first;
    rests.sort();
    return LiveHistory(
      last.day,
      last.sets,
      last.reps,
      last.pain,
      last.strenuous,
      sessions: recent.length,
      hardSessions: recent.where((h) => h.strenuous).length,
      restSamples: rests.length,
      restSeconds: rests.length < 2
          ? null
          : ((rests[(rests.length - 1) ~/ 2] + rests[rests.length ~/ 2]) / 2)
                .round(),
    );
  }

  String get reference =>
      '$day · 非辅助工作组 $sets 组，共 $reps 次。近 $sessions 次记录中，$hardSessions 次有高用力、疲劳或恢复不佳记录。';

  String get advice => pain
      ? '上次记录有不适，请先确认当前情况。如仍有不适，暂停该动作。'
      : strenuous
      ? '上次训练较吃力，请先检查恢复状态，本组留出余力。'
      : '按今天的状态训练，不必追赶上次的次数。';

  String get spoken => pain
      ? '先确认身体状态，如有不适请暂停'
      : strenuous
      ? '注意恢复，本组留出余力'
      : '按今天的状态控制节奏';
}
