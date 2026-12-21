import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'coaching_engine.dart';
import 'motion_evidence_panel.dart';
import 'motion_replay.dart';
import '../ui_components.dart';

class MotionReplayPage extends StatefulWidget {
  const MotionReplayPage({super.key, required this.exerciseId});
  final String exerciseId;
  @override
  State<MotionReplayPage> createState() => _MotionReplayPageState();
}

class _MotionReplayPageState extends State<MotionReplayPage> {
  final input = TextEditingController(), video = TextEditingController();
  final raterA = TextEditingController(), raterB = TextEditingController();
  final endsA = TextEditingController(), endsB = TextEditingController();
  bool independentA = false, independentB = false, judgeA = true, judgeB = true;
  Map<String, dynamic>? report;
  String? error;
  Map<String, dynamic>? baseline;
  String? comparison;
  bool sameSetup = false;

  Map<String, dynamic> snapshot(Map source, Map result) {
    if (source['source'] == 'synthetic_demo' ||
        source['camera_view'] != 'side' ||
        source['capture_truncated'] == true ||
        result['version_matches'] != true ||
        source['exercise_id'] != widget.exerciseId) {
      throw const FormatException('仅比较当前动作、同规则、未截断的本人侧面轨迹');
    }
    final cycles = (result['evidence'] as List)
        .where((e) => e['kind'] == 'cycle')
        .toList();
    if (cycles.isEmpty || cycles.length != result['detected_cycles']) {
      throw const FormatException('没有完整保留的检测周期');
    }
    double median(List<double> values) {
      values.sort();
      final i = values.length ~/ 2;
      return values.length.isOdd ? values[i] : (values[i - 1] + values[i]) / 2;
    }

    return {
      'identity': jsonEncode([
        source['subject_id'],
        source['exercise_id'],
        source['estimator'],
        source['rule_version'],
        source['engine_source_sha256'],
      ]),
      'count': cycles.length,
      'shortFraction':
          100 *
          cycles
              .where((e) => e['timestamp_ms'] - e['started_ms'] < 1200)
              .length /
          cycles.length,
      'return': median([
        for (final e in cycles) (e['timestamp_ms'] - e['low_exit_ms']) / 1000,
      ]),
      'time': median([
        for (final e in cycles) (e['timestamp_ms'] - e['started_ms']) / 1000,
      ]),
      'span': median([
        for (final e in cycles)
          (e['max_angle_2d'] - e['min_angle_2d'] as num).toDouble(),
      ]),
      'visible': 100 * (result['observable_frame_fraction'] as num),
    };
  }

  void compare() {
    try {
      final current = snapshot(MotionReplay.parse(input.text).data, report!);
      final prior = baseline;
      if (prior == null) {
        setState(() {
          baseline = current;
          comparison = null;
          sameSetup = false;
          error = null;
        });
        return;
      }
      if (prior['identity'] != current['identity'] || !sameSetup) {
        throw const FormatException('请确保人员、动作、模型、规则和拍摄条件一致');
      }
      String line(String label, String field, String unit) =>
          '$label  ${prior[field].toStringAsFixed(1)} → ${current[field].toStringAsFixed(1)} $unit';
      setState(() {
        error = null;
        comparison = [
          '基准 → 本次',
          '检测周期  ${prior['count']} → ${current['count']}',
          line('周期中位数', 'time', '秒'),
          line('返回段中位数', 'return', '秒'),
          line('短于 1.2 秒的周期占比', 'shortFraction', '%'),
          line('画面角度跨度中位数', 'span', '°'),
          line('可观察帧', 'visible', '%'),
          '仅描述两段画面的差异，不判断进步或动作质量。',
        ].join('\n');
      });
    } catch (e) {
      setState(() {
        comparison = null;
        error = '$e';
      });
    }
  }

  void invalidateReport(String _) => setState(() {
    report = null;
    comparison = null;
    sameSetup = false;
    error = null;
  });
  void resetAnnotations() {
    independentA = false;
    independentB = false;
    judgeA = true;
    judgeB = true;
    for (final c in [video, raterA, raterB, endsA, endsB]) {
      c.clear();
    }
  }

  @override
  void dispose() {
    for (final c in [input, video, raterA, raterB, endsA, endsB]) {
      c.dispose();
    }
    super.dispose();
  }

  void runReplay() {
    try {
      final parsed = MotionReplay.parse(input.text);
      final data = Map<String, dynamic>.from(parsed.data);
      if (independentA || independentB) {
        if (!independentA || !independentB) {
          throw const FormatException('两份标注都需独立完成；不能只确认一份');
        }
        List<int> times(TextEditingController c) => c.text.trim().isEmpty
            ? []
            : c.text.trim().split(RegExp(r'[,，\s]+')).map((v) {
                final t = int.tryParse(v);
                if (t == null) throw const FormatException('标注时刻需为整数毫秒');
                return t;
              }).toList();
        data['annotations'] = [
          {
            'rater_id': raterA.text.trim(),
            'independent': true,
            'judgeable': judgeA,
            'rep_ends_ms': times(endsA),
          },
          {
            'rater_id': raterB.text.trim(),
            'independent': true,
            'judgeable': judgeB,
            'rep_ends_ms': times(endsB),
          },
        ];
        data['video_reference'] = video.text.trim();
        if (data['source'] != 'synthetic_demo' &&
            video.text.trim().isNotEmpty) {
          data['source'] = 'annotated_video_trace';
        }
      }
      final result = MotionReplay.parse(jsonEncode(data)).evaluate();
      setState(() {
        report = result;
        comparison = null;
        sameSetup = false;
        error = null;
      });
    } catch (e) {
      setState(() {
        error = '未完成回放：$e';
        report = null;
        comparison = null;
        sameSetup = false;
      });
    }
  }

  Future<void> importFile() async {
    try {
      final selected = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
        withData: true,
      );
      if (selected == null || !mounted) return;
      final file = selected.files.single;
      if (file.size > 4 * 1024 * 1024 || file.bytes == null) {
        throw const FormatException('请选择不超过4MB的JSON');
      }
      final text = utf8.decode(file.bytes!);
      MotionReplay.parse(text);
      setState(() {
        input.text = text;
        report = null;
        comparison = null;
        sameSetup = false;
        error = null;
        resetAnnotations();
      });
    } catch (e) {
      if (mounted) setState(() => error = '无法读取本地轨迹：$e');
    }
  }

  void showJson(Map<String, dynamic> data) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('本地结果JSON'),
        content: SizedBox(
          width: 650,
          child: SingleChildScrollView(
            child: SelectableText(
              const JsonEncoder.withIndent('  ').convert(data),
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
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('伴练证据回放与标注')),
    body: ListView(
      padding: readingInsets(context),
      children: [
        const InfoStrip(
          '本页在本机回放关键点JSON，不上传或读取录像，不写训练记录。演示仅验证流程，不能证明真实识别准确率。',
          icon: Icons.phonelink_lock,
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          children: [
            OutlinedButton(
              onPressed: () {
                setState(() {
                  input.text = jsonEncode(demoMotionTrace(widget.exerciseId));
                  report = null;
                  comparison = null;
                  sameSetup = false;
                  error = null;
                  resetAnnotations();
                });
                runReplay();
              },
              child: const Text('运行合成演示'),
            ),
            OutlinedButton(
              onPressed: importFile,
              child: const Text('导入本地轨迹JSON'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        TextField(
          controller: input,
          maxLines: 5,
          onChanged: (_) => setState(() {
            report = null;
            comparison = null;
            sameSetup = false;
            error = null;
            resetAnnotations();
          }),
          decoration: const InputDecoration(
            labelText: '轨迹JSON（也可粘贴）',
            border: OutlineInputBorder(),
          ),
        ),
        ExpansionTile(
          title: const Text('可选：两位标注者独立核对本地录像'),
          children: [
            const Text(
              '录像需另行授权、另行保存在本机。本页仅填写引用，不读取文件。结束时刻填写轨迹对应的整数毫秒，逗号分隔；0次可留空。相差超过300毫秒视为分歧，不能用平均分掩盖。',
            ),
            TextField(
              controller: video,
              onChanged: invalidateReport,
              decoration: const InputDecoration(labelText: '本地录像引用（编号或文件名）'),
            ),
            for (final a in [true, false]) ...[
              TextField(
                controller: a ? raterA : raterB,
                onChanged: invalidateReport,
                decoration: InputDecoration(
                  labelText: '标注者${a ? 'A' : 'B'}匿名编号',
                ),
              ),
              TextField(
                controller: a ? endsA : endsB,
                onChanged: invalidateReport,
                decoration: InputDecoration(
                  labelText: '${a ? 'A' : 'B'}完成时刻（毫秒）',
                ),
              ),
              SwitchListTile(
                title: Text('${a ? 'A' : 'B'}可判断次数'),
                value: a ? judgeA : judgeB,
                onChanged: (v) => setState(() {
                  report = null;
                  error = null;
                  if (a) {
                    judgeA = v;
                  } else {
                    judgeB = v;
                  }
                }),
              ),
              CheckboxListTile(
                title: Text('${a ? 'A' : 'B'}已独立标注，未查看另一份答案'),
                value: a ? independentA : independentB,
                onChanged: (v) => setState(() {
                  report = null;
                  error = null;
                  if (a) {
                    independentA = v ?? false;
                  } else {
                    independentB = v ?? false;
                  }
                }),
              ),
            ],
          ],
        ),
        FilledButton(onPressed: runReplay, child: const Text('回放并计算')),
        if (error != null)
          Text(error!, style: const TextStyle(color: Colors.red)),
        if (report != null) ...[
          const Divider(),
          Text(
            report!['source'] == 'synthetic_demo'
                ? '合成演示结果 · 无真实训练录像'
                : '本地轨迹回放结果',
          ),
          Text(
            '检测到 ${report!['detected_cycles']} 个周期；可观察帧 ${report!['observable_frame_fraction'] == null ? '无训练帧' : '${((report!['observable_frame_fraction'] as num) * 100).toStringAsFixed(1)}%'}',
          ),
          Text(
            '采集时记录的检测耗时P95：${report!['recorded_detection_p95_ms'] ?? '无'}毫秒；不代表手机端到端延迟',
          ),
          Text(
            '两位标注：${report!['two_raters_agree'] == null
                ? '未完成或无法判断'
                : report!['two_raters_agree'] == true
                ? '时间标注一致'
                : '存在分歧，需复核'}',
          ),
          if (report!['eligible_for_labeled_count_comparison'] == true)
            Text(
              '共识次数 ${report!['consensus_count']} · 计次绝对误差 ${report!['count_absolute_error']} · 事件精确率 ${report!['event_precision'] ?? '不适用'} · 召回率 ${report!['event_recall'] ?? '不适用'}',
            )
          else
            const Text('未生成准确率结论：需真实录像引用、同版本侧面轨迹及两份可判断且一致的独立标注。'),
          if (report!['source'] != 'synthetic_demo') ...[
            if (baseline != null)
              CheckboxListTile(
                title: const Text('两段为本人同一变式、负重、侧面机位与拍摄比例'),
                value: sameSetup,
                onChanged: (v) => setState(() {
                  sameSetup = v == true;
                  comparison = null;
                }),
              ),
            OutlinedButton(
              onPressed: baseline == null || sameSetup ? compare : null,
              child: Text(baseline == null ? '设为本页基准，再导入另一段轨迹' : '与本页基准对比'),
            ),
            if (comparison != null) Text(comparison!),
            if (baseline != null)
              TextButton(
                onPressed: () => setState(() {
                  baseline = null;
                  comparison = null;
                  sameSetup = false;
                }),
                child: const Text('清除基准'),
              ),
          ],
          Text('不可用帧原因：${report!['unavailable_frames_by_reason']}'),
          Text(
            '规则 ${report!['rule_version']} · 轨迹规则 ${report!['recorded_rule_version']}',
          ),
          const Text('姿态纠错、评分与安全性未验证；本页不会激活动作规则。'),
          OutlinedButton(
            onPressed: () => showJson(report!),
            child: const Text('查看可复核报告JSON'),
          ),
          MotionEvidencePanel(
            evidence: (report!['evidence'] as List)
                .map(
                  (v) => MotionEvidence(
                    kind: v['kind'],
                    setNumber: v['set_number'],
                    timestampMs: v['timestamp_ms'],
                    message: v['message'],
                    repNumber: v['rep_number'],
                    startedMs: v['started_ms'],
                    bottomMs: v['bottom_ms'],
                    lowStartMs: v['low_start_ms'],
                    lowExitMs: v['low_exit_ms'],
                    pairedSamples: v['paired_samples'] ?? 0,
                    sideGap: v['median_side_gap_2d'],
                    tempoChange: v['tempo_change'] == true,
                    checkSides: v['check_sides'] == true,
                    rangeChange: v['range_change'] == true,
                    minAngle: v['min_angle_2d'],
                    maxAngle: v['max_angle_2d'],
                    minVisibility: v['min_landmark_visibility'],
                    samples: v['samples'],
                    reason: v['reason'],
                  ),
                )
                .toList(),
            dropped: report!['dropped_evidence'],
          ),
        ],
      ],
    ),
  );
}
