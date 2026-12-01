import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/app/session.dart';
import 'package:mindfriend/core/engine/scheduler.dart';
import 'package:mindfriend/features/calendar/calendar_screen.dart';

import 'session_harness.dart';

Future<AppSession> _enrolled(WidgetTester tester) async {
  final session = await pumpSessionApp(tester, locale: const Locale('en'));
  session.programs!.enroll(
    programId: 'P02',
    withBaseline: false,
    today: session.today,
    timezone: 'Asia/Almaty',
  );
  session.changed();
  await tester.pumpAndSettle();
  return session;
}

Future<void> _openTask(WidgetTester tester) async {
  await tester.tap(find.text('Выбрать одну значимую задачу'));
  await tester.pumpAndSettle();
}

Future<void> _tapAction(WidgetTester tester, String label) async {
  await tester.scrollUntilVisible(find.text(label), 100);
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'UX21 skip from U06 returns to Today updated once, no restriction',
    (tester) async {
      final session = await _enrolled(tester);
      await _openTask(tester);
      await _tapAction(tester, 'Skip');
      expect(find.textContaining('Skipped'), findsOneWidget);
      final occ = session.programs!.occurrencesOn(session.today).single;
      expect(session.programs!.tasks.events(occ.id), hasLength(1));
      expect(
        session.database!.db.select('SELECT * FROM restriction_rule'),
        isEmpty,
      );
    },
  );

  testWidgets('BR-T06 double tap on done records one event', (tester) async {
    final session = await _enrolled(tester);
    await _openTask(tester);
    await tester.scrollUntilVisible(find.text('Mark as done'), 100);
    await tester.tap(find.text('Mark as done'));
    await tester.tap(find.text('Mark as done'), warnIfMissed: false);
    await tester.pumpAndSettle();
    final occ = session.programs!.occurrencesOn(session.today).single;
    expect(occ.status, 'done');
    expect(session.programs!.tasks.events(occ.id), hasLength(1));
  });

  testWidgets('start then correct a terminal mark', (tester) async {
    final session = await _enrolled(tester);
    await _openTask(tester);
    await _tapAction(tester, 'Start');
    expect(find.textContaining('In progress'), findsOneWidget);
    await _tapAction(tester, 'Mark as done');
    await _openTask(tester);
    await _tapAction(tester, 'Correct the mark');
    await tester.tap(find.text('Skipped'));
    await tester.pumpAndSettle();
    final occ = session.programs!.occurrencesOn(session.today).single;
    expect(occ.status, 'skipped');
    expect(session.programs!.tasks.events(occ.id).map((e) => e['type']), [
      'in_progress',
      'done',
      'corrected',
    ]);
  });

  testWidgets(
    'BR-T13 pause needs confirmation, cancels today, resume is separate',
    (tester) async {
      final session = await _enrolled(tester);
      await tapTab(tester, 'Programs');
      await _tapAction(tester, 'Pause');
      expect(find.textContaining('History is kept'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        session.programs!.currentEnrollment()!.state,
        EnrollmentState.active,
      );

      await _tapAction(tester, 'Pause');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(
        session.programs!.currentEnrollment()!.state,
        EnrollmentState.paused,
      );
      expect(
        session.programs!.occurrencesOn(session.today).single.status,
        'cancelled',
      );

      await _tapAction(tester, 'Resume');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(
        session.programs!.currentEnrollment()!.state,
        EnrollmentState.active,
      );
    },
  );

  testWidgets('BR-T05 daily cap control: 0 stops new tasks', (tester) async {
    final session = await _enrolled(tester);
    await tapTab(tester, 'Programs');
    await tester.scrollUntilVisible(find.byKey(const Key('daily-cap')), 100);
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('daily-cap')),
        matching: find.text('0'),
      ),
    );
    await tester.pumpAndSettle();
    expect(session.programs!.currentEnrollment()!.taskCap, 0);
  });

  testWidgets('BR-T12 stop with confirmation; program list is offered again', (
    tester,
  ) async {
    final session = await _enrolled(tester);
    await tapTab(tester, 'Programs');
    await _tapAction(tester, 'Stop program');
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(session.programs!.currentEnrollment(), isNull);
    expect(find.text('Choose a program'), findsOneWidget);
  });

  testWidgets('U07 calendar lists today task', (tester) async {
    await _enrolled(tester);
    await tester.tap(find.text('Calendar'));
    await tester.pumpAndSettle();
    expect(find.byType(CalendarScreen), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Выбрать одну значимую задачу'),
      200,
    );
    expect(find.text('Выбрать одну значимую задачу'), findsOneWidget);
  });
}
