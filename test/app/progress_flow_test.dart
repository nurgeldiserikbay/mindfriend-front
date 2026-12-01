import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/core/engine/task_transitions.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/features/progress/progress_screen.dart';

import '../core/fixtures.dart';
import 'session_harness.dart';

void main() {
  testWidgets('U09 no ended tasks → "no data", never 0', (tester) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    session.programs!.enroll(
      programId: 'P02',
      withBaseline: false,
      today: session.today,
      timezone: 'Asia/Almaty',
    );
    session.changed();
    await tapTab(tester, 'Progress');
    expect(find.textContaining('This is not zero'), findsOneWidget);
    expect(find.textContaining('0%'), findsNothing);
  });

  testWidgets('U08 check-in saves only when answered', (tester) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    session.programs!.enroll(
      programId: 'P02',
      withBaseline: false,
      today: session.today,
      timezone: 'Asia/Almaty',
    );
    session.changed();
    await tapTab(tester, 'Progress');
    final db = session.database!.db;
    expect(db.select('SELECT * FROM check_in'), isEmpty);
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('checkin-program')),
        matching: find.text('2'),
      ),
    );
    await tester.pumpAndSettle();
    final row = db.select('SELECT measure, value FROM check_in').single;
    expect(row['measure'], 'perceived_difficulty');
    expect(row['value'], 2);
  });

  testWidgets('U10 weekly review: high burden → accept reduces cap', (
    tester,
  ) async {
    var clock = fixedNow;
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      now: () => clock,
    );
    final start = session.today;
    final e = session.programs!.enroll(
      programId: 'P02',
      withBaseline: false,
      today: start,
      timezone: 'Asia/Almaty',
    );
    session.programs!.setTaskCap(e.id, 2);
    session.programs!.generateToday(today: start);
    final o = session.programs!.occurrencesOn(start).first;
    session.programs!.tasks.apply(
      operationId: 'op1',
      occurrenceId: o.id,
      type: TaskEventType.done,
      expectedRevision: o.revision,
    );
    clock += const Duration(days: 7).inMilliseconds;
    expect(session.today, LocalDate(2026, 12, 8));
    session.changed();
    await tapTab(tester, 'Progress');
    expect(find.textContaining('1 of 1 ended tasks done'), findsOneWidget);
    expect(find.text('Weekly review'), findsOneWidget);
    await tester.ensureVisible(
      find.descendant(
        of: find.byKey(const Key('checkin-perceived_burden')),
        matching: find.text('4'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('checkin-perceived_burden')),
        matching: find.text('4'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('review-propose')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('review-propose')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Reduce cards per day to 1.'),
      -100,
      scrollable: find
          .descendant(
            of: find.byType(ProgressScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('Reduce cards per day to 1.'), findsOneWidget);
    expect(find.text('You said the tasks felt hard.'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('proposal-accept')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('proposal-accept')));
    await tester.pumpAndSettle();
    expect(session.programs!.enrollment(e.id)!.taskCap, 1);
    expect(find.text('Weekly review'), findsNothing);
  });

  testWidgets('U10 stale proposal shows message, plan unchanged', (
    tester,
  ) async {
    location('Asia/Almaty');
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    final e = session.programs!.enroll(
      programId: 'P02',
      withBaseline: false,
      today: session.today,
      timezone: 'Asia/Almaty',
    );
    session.programs!.setTaskCap(e.id, 2);
    final reviews = session.reviews!;
    reviews.recordCheckIn(
      'perceived_burden',
      4,
      date: session.today,
      timezone: 'Asia/Almaty',
    );
    reviews.createProposal(
      session.programs!.enrollment(e.id)!,
      reviews.decide(session.programs!.enrollment(e.id)!, session.today),
    );
    session.programs!.setTaskCap(e.id, 3);
    session.changed();
    await tapTab(tester, 'Progress');
    await tester.ensureVisible(find.byKey(const Key('proposal-accept')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('proposal-accept')));
    await tester.pumpAndSettle();
    expect(find.textContaining('out of date'), findsOneWidget);
    expect(session.programs!.enrollment(e.id)!.taskCap, 3);
  });
}
