import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/features/settings/settings_screen.dart';
import 'package:mindfriend/core/engine/scheduler.dart';
import 'package:mindfriend/data/safety_repository.dart';

import 'session_harness.dart';

/// Scrolls the visible screen's own list (tabs keep other lists alive).
Future<void> _scrollIn<T>(WidgetTester tester, Finder f) async {
  await tester.scrollUntilVisible(
    f,
    100,
    scrollable: find
        .descendant(of: find.byType(T), matching: find.byType(Scrollable))
        .first,
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Future<void> _openSupport(WidgetTester tester) async {
  await tester.tap(find.text('Help').first);
  await tester.pumpAndSettle();
}

Future<void> _chooseKz(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('support-country')));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Kazakhstan').last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('SIG-01/CR-07 opening support and choosing a country sets no '
      'hold; dev build shows draft contacts', (tester) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    await _openSupport(tester);
    await _chooseKz(tester);
    expect(find.byKey(const Key('resource-kz-112')), findsOneWidget);
    expect(find.textContaining('DRAFT'), findsWidgets);
    expect(session.safety!.state.active, isFalse);
  });

  testWidgets('CR-05 public build shows no unverified number', (tester) async {
    await pumpSessionApp(tester, locale: const Locale('en'), publicBuild: true);
    await _openSupport(tester);
    await _chooseKz(tester);
    expect(find.byKey(const Key('resource-kz-112')), findsNothing);
    expect(find.textContaining('112'), findsNothing);
    expect(find.textContaining('no verified contacts'), findsOneWidget);
  });

  testWidgets('SIG-02 unsafe-now pauses program; UX23 release keeps it '
      'paused and resume is separate', (tester) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    final e = session.programs!.enroll(
      programId: 'P02',
      withBaseline: false,
      today: session.today,
      timezone: 'Asia/Almaty',
    );
    session.changed();
    await tester.pumpAndSettle();
    await _openSupport(tester);
    await _tap(tester, find.byKey(const Key('sig-a')));
    expect(session.safety!.state.active, isTrue);
    expect(find.byKey(const Key('hold-status')), findsOneWidget);
    expect(session.programs!.enrollment(e.id)!.state, EnrollmentState.paused);

    await _tap(tester, find.byKey(const Key('hold-open-release')));
    await _tap(tester, find.byKey(const Key('hold-release')));
    expect(find.text('Lift the safety pause?'), findsOneWidget);
    await _tap(tester, find.text('Cancel'));
    expect(session.safety!.state.active, isTrue, reason: 'HOLD-03');

    await _tap(tester, find.byKey(const Key('hold-release')));
    await _tap(tester, find.text('Lift the safety pause').last);
    expect(session.safety!.state.active, isFalse);
    expect(find.textContaining('The program stays paused'), findsOneWidget);
    expect(session.programs!.enrollment(e.id)!.state, EnrollmentState.paused);
  });

  testWidgets('Today shows the hold instead of tasks', (tester) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    session.safety!.activate(
      operationId: 'x',
      source: DangerSignal.sigA,
      today: session.today,
    );
    session.changed();
    await tester.pumpAndSettle();
    expect(find.text('Safety pause is on'), findsOneWidget);
  });

  testWidgets('SIG-B appears only after opt-in; Yes sets hold and opens help', (
    tester,
  ) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    session.programs!.enroll(
      programId: 'P02',
      withBaseline: false,
      today: session.today,
      timezone: 'Asia/Almaty',
    );
    session.changed();
    await tapTab(tester, 'Progress');
    expect(find.byKey(const Key('sig-b-yes')), findsNothing);
    await tapTab(tester, 'Settings');
    await _scrollIn<SettingsScreen>(
      tester,
      find.byKey(const Key('safety-question-toggle')),
    );
    await _tap(tester, find.byKey(const Key('safety-question-toggle')));
    await tapTab(tester, 'Progress');
    await _tap(tester, find.byKey(const Key('sig-b-yes')));
    expect(session.safety!.state.active, isTrue);
    expect(find.text('Quick support'), findsWidgets);
  });
}
