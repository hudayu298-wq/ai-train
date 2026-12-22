import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/coach_guidance.dart';
import 'package:liftlab/training_decisions.dart';

const report = {
  'name': '平板杠铃卧推',
  'exercise_id': 'bench',
  'latest_day': '2026-12-01',
  'equipment_id': '',
  'weight_basis': '总重',
  'coaching_hint': '先确认症状',
  'pain_day': '2026-11-30',
  'span_days': 30,
  'delta_kg': 5,
  'endpoints': [
    {'day': '2026-12-01', 'weight_kg': 45, 'reps': 6, 'rpe': 7},
    {'day': '2026-11-01', 'weight_kg': 40, 'reps': 6, 'rpe': 7},
  ],
  'review': {
    'days': 5,
    'weeks': 5,
    'sets': 16,
    'usual_gap': 7,
    'days_since': 16,
    'next_step': '核对间隔',
    'goal': {
      'weight_kg': 50,
      'reps': 6,
      'sets': 3,
      'best_sets': 2,
      'end': '2027-01-01',
    },
  },
  'guide': {
    'title': '卧推知识卡',
    'citation_id': 'kb:1:guide_bench',
    'setup': ['设置保护杠'],
    'limitations': [],
  },
};

void main() {
  testWidgets('从建议进入跨周复盘，只返回问题草稿', (tester) async {
    GuidanceResult? result;
    final calls = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await openGuidance(context, (path, method, body) async {
                calls.add('$method $path');
                if (path == '/training/guidance') return {};
                return {
                  'items': [report],
                };
              }, canAsk: true);
            },
            child: const Text('开始'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('开始'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('近 12 周动作复盘'));
    await tester.pumpAndSettle();
    expect(find.textContaining('负重变化 +5 kg'), findsOneWidget);
    expect(find.textContaining('记录过不适'), findsOneWidget);
    expect(find.textContaining('通常间隔 7 天'), findsOneWidget);
    expect(find.textContaining('单次最多达标 2 组'), findsOneWidget);
    expect(find.text('核对间隔'), findsOneWidget);
    expect(find.text('kb:1:guide_bench'), findsOneWidget);
    final ask = find.text('起草训练追问');
    await tester.ensureVisible(ask);
    await tester.pumpAndSettle();
    await tester.tap(ask);
    await tester.pumpAndSettle();
    expect(result?.question, startsWith('近12周平板杠铃卧推表现'));
    expect(calls, ['GET /training/guidance', 'GET /training/decisions']);
  });

  testWidgets('读取失败可重试，无记录时不显示追问', (tester) async {
    var first = true;
    await tester.pumpWidget(
      MaterialApp(
        home: TrainingDecisions(
          canAsk: false,
          request: (_, _, _) async {
            if (first) {
              first = false;
              throw Exception();
            }
            return {'items': []};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('点击重试'));
    await tester.pumpAndSettle();
    expect(find.textContaining('暂无可用记录'), findsOneWidget);
    expect(find.text('起草训练追问'), findsNothing);
  });

  testWidgets('切到后台后清除复盘并在恢复时重新核对', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: TrainingDecisions(
          canAsk: false,
          request: (_, _, _) async => {
            'items': calls++ == 0 ? [report] : [],
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('平板杠铃卧推'), findsOneWidget);
    expect(find.text('起草训练追问'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    // Paused apps do not paint. Inspect the first drawable frame before resume.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.text('平板杠铃卧推'), findsNothing);
    expect(calls, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.textContaining('暂无可用记录'), findsOneWidget);
    expect(calls, 2);
  });
}
