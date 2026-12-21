import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/live/live_session.dart';
import 'package:liftlab/live/session_review.dart';

SetSnapshot sample(
  int number,
  double back, {
  int camera = 1,
  String side = 'left',
  String? exclusion,
}) => SetSnapshot(
  number: number,
  reps: 4,
  camera: camera,
  side: side,
  cycleMs: back + 1200,
  returnMs: back,
  exclusion: exclusion,
);

void main() {
  test('fatigue check requires both thresholds in two subsequent sets', () {
    String trend(double first, double second, double third) =>
        SessionReview([sample(1, first), sample(2, second), sample(3, third)])
            .trend;
    expect(trend(800, 1000, 1000), contains('连续两组'));
    expect(trend(800, 1000, 1000), contains('返回段延长 25%'));
    expect(trend(800, 999, 1000), isNot(contains('连续两组')));
    expect(trend(400, 550, 550), isNot(contains('连续两组')));
    expect(trend(1200, 1400, 1400), isNot(contains('连续两组')));
    expect(trend(800, 1000, 600), contains('返回段缩短 25%'));
  });

  test('ineligible groups and interrupted captures never bridge trends', () {
    for (final middle in [
      sample(2, 1200, camera: 2),
      sample(2, 1200, side: 'right'),
      sample(2, 1200, exclusion: '有未判断记录'),
      sample(5, 1200),
    ]) {
      final result = SessionReview([sample(1, 800), middle, sample(3, 1200)]);
      expect(result.trend, contains('新基准'));
      expect(result.summary, contains('12 个周期'));
    }
    expect(
      SessionReview([sample(1, 800, exclusion: '证据不完整')]).trend,
      contains('暂停跨组比较'),
    );
    expect(SessionReview([]).trend, contains('暂无'));
  });

  testWidgets('long summary remains scrollable and requires explicit handoff', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final review = SessionReview(List.generate(20, (i) => sample(i + 1, 800)));
    bool? answer;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                answer = await showDialog<bool>(
                  context: context,
                  builder: (_) => SessionReviewDialog(review),
                );
              },
              child: const Text('复盘'),
            ),
          ),
        ),
      ),
    );
    for (final action in ['返回', '去核对记录']) {
      await tester.tap(find.text('复盘'));
      await tester.pumpAndSettle();
      expect(find.textContaining('80 个周期'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(answer, action == '去核对记录');
    }
  });
}
