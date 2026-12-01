import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/features/settings/settings_screen.dart';
import 'package:mindfriend/app/app.dart';
import 'package:mindfriend/app/session.dart';
import 'package:mindfriend/data/safety_repository.dart';
import 'package:mindfriend/features/onboarding/onboarding_flow.dart';
import 'package:mindfriend/features/privacy/privacy_screen.dart';

import '../fakes.dart';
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

Future<void> _enroll(AppSession session) async {
  final e = session.programs!.enroll(
    programId: 'P02',
    withBaseline: false,
    today: session.today,
    timezone: 'Asia/Almaty',
  );
  session.programs!.setTaskCap(e.id, 1);
}

void main() {
  testWidgets('BR-16 reminders opt-in schedules; hold cancels them', (
    tester,
  ) async {
    final os = FakeReminderPlatform();
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      reminderPlatform: os,
    );
    await _enroll(session);
    session.changed();
    await tester.pumpAndSettle();
    expect(os.scheduled, isEmpty, reason: 'off by default');

    await tapTab(tester, 'Settings');
    await _tap(tester, find.byKey(const Key('reminders-toggle')));
    await tester.pumpAndSettle();
    expect(os.scheduled, hasLength(1));
    expect(os.bodies.single, 'MindFriend|There is a small task for today');

    session.safety!.activate(
      operationId: 'h',
      source: DangerSignal.sigA,
      today: session.today,
    );
    session.changed();
    await tester.pumpAndSettle();
    expect(os.scheduled, isEmpty);
  });

  testWidgets('denied permission keeps reminders off', (tester) async {
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      reminderPlatform: FakeReminderPlatform(grant: false),
    );
    await tapTab(tester, 'Settings');
    await _tap(tester, find.byKey(const Key('reminders-toggle')));
    expect(session.settings.reminders, isFalse);
    expect(find.textContaining('permission was not granted'), findsOneWidget);
  });

  testWidgets('U17 export warns first and hands over JSON', (tester) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    String? exported;
    await tester.pumpWidget(
      MindFriendApp(
        settings: session.settings,
        session: session,
        home: PrivacyScreen(sink: (name, json) async => exported = name),
      ),
    );
    await tester.pumpAndSettle();
    await _scrollIn<PrivacyScreen>(
      tester,
      find.byKey(const Key('privacy-export')),
    );
    await _tap(tester, find.byKey(const Key('privacy-export')));
    expect(find.textContaining('not encrypted'), findsOneWidget);
    await _tap(tester, find.text('Export').last);
    expect(exported, 'mindfriend-export-2026-12-01.json');
  });

  testWidgets('U17 delete all local data returns to onboarding', (
    tester,
  ) async {
    final session = await pumpSessionApp(tester, locale: const Locale('en'));
    await tapTab(tester, 'Settings');
    await _scrollIn<SettingsScreen>(
      tester,
      find.byKey(const Key('open-privacy')),
    );
    await _tap(tester, find.byKey(const Key('open-privacy')));
    await _scrollIn<PrivacyScreen>(
      tester,
      find.byKey(const Key('privacy-delete')),
    );
    await _tap(tester, find.byKey(const Key('privacy-delete')));
    await _tap(tester, find.text('Delete everything on this device').last);
    await tester.runAsync(() async {});
    await tester.pumpAndSettle();
    expect(session.status, SessionStatus.onboarding);
    expect(session.database, isNull);
    expect(find.byType(OnboardingFlow), findsOneWidget);
  });
}
