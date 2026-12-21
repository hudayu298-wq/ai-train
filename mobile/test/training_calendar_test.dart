import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:liftlab/training_calendar.dart';
import 'package:liftlab/reminders/coach_reminders.dart';
import 'package:liftlab/reminders/reminder_page.dart';

void main() {
  testWidgets('周视图、执行率、取消、确认和冲突刷新', (tester) async {
    tester.view.physicalSize = const Size(360, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    Map? write;
    int reads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: TrainingCalendar(
          request: (path, method, body) async {
            if (method == 'PUT') {
              if (write != null) {
                throw Exception('计划已变化');
              }
              write = body as Map;
            } else {
              reads++;
            }
            return {
              'revision': write == null ? 'a' : 'b',
              'plan': '计划',
              'start': '2026-12-28',
              'today': '2026-12-30',
              'earliest': '2026-12-30',
              'latest': '2027-01-27',
              'week': 1,
              'attempt': 1,
              'review': false,
              'closed': false,
              'total': 2,
              'done': 0,
              'recorded': 1,
              'occupied': [],
              'days': [
                {
                  'name': '推',
                  'status': 'recorded',
                  'day': '2026-12-28',
                  'original': '2026-12-28',
                  'editable': false,
                  'records': ['2026-12-29'],
                },
                {
                  'name': '拉',
                  'status': write == null ? 'unverified' : 'upcoming',
                  'day': write?['day'] ?? '2026-12-29',
                  'original': '2026-12-29',
                  'suggestion': write == null ? '2027-01-01' : null,
                  'records': [],
                  'editable': true,
                },
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    expect(find.textContaining('执行率 50%'), findsOneWidget);
    await tap(find.text('29'));
    expect(find.textContaining('记录：推'), findsOneWidget);
    await tap(find.byTooltip('下一周'));
    expect(find.text('2027-01-04'), findsOneWidget);
    await tap(find.textContaining('建议日期 · '));
    await tap(find.text('取消'));
    expect(write, isNull);
    await tap(find.textContaining('建议日期 · '));
    await tap(find.text('确认调整'));
    expect(write, {'day': '2027-01-01', 'name': '拉', 'revision': 'a'});
    await tap(find.text('恢复原安排'));
    await tap(find.text('确认调整'));
    expect(reads, 2);
    expect(find.text('计划已变化'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入星期只更新草稿，未保存前不排通知', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final service = CoachReminders(native: false, ownerId: 'calendar');
    await service.initialize();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ReminderPage(
              service: service,
              sync: (_) async {
                fail('unexpected sync');
              },
              calendar: () async => {
                'days': [
                  {'day': '2026-12-29'},
                  {'day': null},
                  {'day': '2027-01-05'},
                ],
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final button = find.text('从训练日历导入星期');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('每周重复：周二'), findsOneWidget);
    await tester.tap(find.text('导入草稿'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, '周二')).selected,
      isTrue,
    );
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, '周一')).selected,
      isFalse,
    );
    expect(service.settings.trainingEnabled, isFalse);
    expect(service.settings.trainingDays, [1, 3, 5]);
    await tester.pumpWidget(const SizedBox());
    service.dispose();
  });
}
