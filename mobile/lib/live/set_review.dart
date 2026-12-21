import 'coaching_engine.dart';

/// Read-only summary of the current camera set. No workout or target fields.
String reviewSet(CoachingEngine engine) {
  final events = engine.evidence
      .where((e) => e.setNumber == engine.setNumber)
      .toList();
  final cycles = events.where((e) => e.kind == 'cycle').toList();
  final gaps = events.where((e) => e.kind == 'rejection').toList();
  final phases = cycles.map((e) => e.phases).nonNulls.toList();
  String medianSeconds(int Function((int, int, int)) select) {
    final sorted = phases.map(select).toList()..sort();
    final middle = sorted.length ~/ 2;
    return ((sorted[middle] + sorted[(sorted.length - 1) ~/ 2]) / 2000)
        .toStringAsFixed(2);
  }

  final joint = switch (engine.guide.id) {
    'bench' => '肩、肘、腕',
    'squat' => '髋、膝、踝',
    _ => '肩、髋、膝',
  };
  final shortened = cycles.where((e) => e.rangeChange).lastOrNull;
  final faster = cycles.where((e) => e.tempoChange).lastOrNull;
  final shortCount = cycles
      .where((e) => e.timestampMs - e.startedMs! < 1200)
      .length;
  String focus() {
    final interruption = gaps
        .where(
          (e) => e.reason != 'incomplete_cycle' && e.reason != 'short_cycle',
        )
        .lastOrNull;
    if (interruption != null) return '${interruption.message}。重新入框后再开始。';
    if (cycles.any((e) => e.checkSides)) {
      return '双侧投影连续出现差异。请检查侧拍角度及$joint是否被遮挡。';
    }
    if (shortened != null) {
      return '第${shortened.repNumber}次检测到连续低位角度变化。请先固定机位，再核对$joint的移动范围，避免刻意加深。';
    }
    if (faster != null) {
      return '第${faster.repNumber}次周期比前两次均值缩短至少 25%。下一组按舒适节奏完成，留意转折时是否赶速。';
    }
    if (shortCount >= 2) return '有 $shortCount 个周期短于 1.2 秒。请先核对有无误计，再检查转折节奏。';
    if (gaps.isNotEmpty) return gaps.last.message;
    if (cycles.isEmpty) return '未检测到完整周期。请检查$joint是否全程入框。';
    return '请核对实际次数。下一组保持相同机位，方便对照。';
  }

  return [
    '第 ${engine.setNumber} 组 · 检测到 ${engine.reps} 个周期',
    if (cycles.length != engine.reps)
      '部分周期已移出缓存，无法复盘整组。请核对实际次数。'
    else ...[
      if (phases.isNotEmpty) ...[
        '各段中位数（${phases.length} 次）',
        '进入 ${medianSeconds((p) => p.$1)} 秒 · 低位 ${medianSeconds((p) => p.$2)} 秒 · 返回 ${medianSeconds((p) => p.$3)} 秒',
        '按画面角度阈值分段，低位时长不等于停顿时间。',
      ],
      if (gaps.isNotEmpty) '另有 ${gaps.length} 条未判断记录。',
      focus(),
    ],
  ].join('\n');
}
