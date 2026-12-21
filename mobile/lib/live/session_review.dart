import 'coaching_engine.dart';

/// Computed once at set end, independently of the rolling evidence buffer.
class SetSnapshot {
  const SetSnapshot({
    required this.number,
    required this.reps,
    required this.camera,
    required this.side,
    required this.cycleMs,
    required this.returnMs,
    this.exclusion,
  });

  final int number, reps, camera;
  final String? side, exclusion;
  final double? cycleMs, returnMs;

  factory SetSnapshot.capture(
    CoachingEngine engine,
    int camera,
    int firstEvent,
  ) {
    final events = engine.evidence.where(
      (e) => e.setNumber == engine.setNumber,
    );
    final cycles = events.where((e) => e.kind == 'cycle').toList();
    final missing =
        engine.droppedEvidence > firstEvent ||
        cycles.length != engine.reps ||
        cycles.any((e) => e.phases == null);
    double? median(int Function(MotionEvidence) value) {
      if (missing || cycles.isEmpty) return null;
      final sorted = cycles.map(value).toList()..sort();
      return (sorted[sorted.length ~/ 2] + sorted[(sorted.length - 1) ~/ 2]) /
          2;
    }

    return SetSnapshot(
      number: engine.setNumber,
      camera: camera,
      side: engine.side,
      reps: engine.reps,
      cycleMs: median((e) => e.timestampMs - e.startedMs!),
      returnMs: median((e) => e.phases!.$3),
      exclusion: missing
          ? '证据不完整'
          : events.any((e) => e.kind == 'rejection')
          ? '有未判断记录'
          : cycles.any((e) => e.checkSides || e.rangeChange)
          ? '先复核机位与幅度'
          : cycles.any((e) => e.phases!.$3 <= 0)
          ? '返回段时间不足'
          : cycles.length < 3
          ? '不足 3 个周期'
          : engine.side == null
          ? '跟踪侧未知'
          : null,
    );
  }

  bool follows(SetSnapshot prior) =>
      exclusion == null &&
      prior.exclusion == null &&
      camera == prior.camera &&
      side == prior.side &&
      number == prior.number + 1;

  String get line {
    final times = cycleMs == null
        ? ''
        : ' · 周期 ${(cycleMs! / 1000).toStringAsFixed(2)} 秒 · 返回 ${(returnMs! / 1000).toStringAsFixed(2)} 秒';
    return '第 $number 组 · $reps 个周期$times${exclusion == null ? "" : "（$exclusion）"}';
  }
}

class SessionReview {
  SessionReview(List<SetSnapshot> sets) : sets = List.unmodifiable(sets);
  final List<SetSnapshot> sets;

  // Compare only the uninterrupted run ending at the latest completed set.
  late final int _start = _baseline();
  int _baseline() {
    var start = sets.length - 1;
    while (start > 0 && sets[start].follows(sets[start - 1])) {
      start--;
    }
    return start;
  }

  bool get slowed {
    if (sets.length - _start < 3) return false;
    final first = sets[_start];
    bool slower(SetSnapshot s) =>
        s.returnMs! >= first.returnMs! * 1.25 &&
        s.returnMs! - first.returnMs! >= 200;
    return slower(sets.last) && slower(sets[sets.length - 2]);
  }

  String get trend {
    if (sets.isEmpty) return '暂无已结束的组。';
    final last = sets.last;
    if (last.exclusion != null) return '本组${last.exclusion}，暂停跨组比较。';
    final first = sets[_start];
    if (first == last) return '以第 ${last.number} 组为新基准，等待下一组可比较的数据。';
    String delta(double now, double prior) {
      final difference = ((now - prior) * 100 / prior).round();
      if (difference == 0) return '基本不变';
      return '${difference > 0 ? "延长" : "缩短"} ${difference.abs()}%';
    }

    final comparison =
        '第 ${last.number} 组比第 ${first.number} 组，周期${delta(last.cycleMs!, first.cycleMs!)}，返回段${delta(last.returnMs!, first.returnMs!)}。';
    if (slowed) {
      return '$comparison\n连续两组返回段变慢。请先核对负重、机位和计划节奏是否一致。若感觉疲劳，可延长休息。如有疼痛，请暂停训练。';
    }
    return comparison;
  }

  String restAdvice(LiveHistory? history) {
    if (history?.pain == true) return '上次记录有不适。请先确认身体状态，仍有不适就暂停该动作。';
    final seconds = history?.restSeconds;
    final reference = seconds == null
        ? ''
        : '此前 ${history!.restSamples} 段组间休息的中位数为 $seconds 秒，仅供参考。';
    final extra =
        slowed ||
        history?.strenuous == true ||
        (history?.hardSessions ?? 0) >= 2;
    return reference +
        (extra ? '给恢复多留些时间，呼吸平稳、有余力再决定是否继续。' : '按计划休息，结合当前感受决定何时继续。');
  }

  String nextAdvice(LiveHistory? history) {
    if (history?.pain == true) return '下次先检查上次不适是否缓解。若仍有不适，暂停该动作。';
    if (history?.strenuous == true || (history?.hardSessions ?? 0) >= 2) {
      return '下次先检查恢复状态，热身后再决定工作组安排，留出余力。';
    }
    if (slowed) return '下次记录每组的负重、休息和用力程度，便于核对返回段变慢的原因。';
    if (sets.isEmpty || sets.last.exclusion != null) {
      return '下次先检查机位和遮挡，确认实际组次后再做比较。';
    }
    if (history?.restSeconds != null) {
      return '下次若负重和安排相近，可参考此前组间休息中位数 ${history!.restSeconds} 秒。按恢复情况调整，记录实际休息时长。';
    }
    return '下次按计划热身，以当天状态安排工作组，记录实际次数和用力程度。';
  }

  String withGuidance(LiveHistory? history) => [
    summary,
    if (history != null) '已确认的同动作记录\n${history.reference}',
    '下次训练建议\n${nextAdvice(history)}',
  ].join('\n\n');

  late final String summary = [
    '已结束 ${sets.length} 组，共检测到 ${sets.fold<int>(0, (n, s) => n + s.reps)} 个周期。',
    trend,
    '各组用时取中位数。仅比较同一次相机开启期间、跟踪侧一致的连续有效组。画面变化不能确定疲劳程度。',
    for (final s in sets.reversed) s.line,
    '请核对实际组次、重量与感受，确认后再保存。',
  ].join('\n\n');
}
