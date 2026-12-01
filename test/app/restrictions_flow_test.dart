import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/core/restrictions/restriction_rules.dart';
import 'package:mindfriend/features/settings/settings_screen.dart';

import '../fakes.dart';
import 'session_harness.dart';

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Future<void> _openRestrictions(WidgetTester tester) async {
  await tapTab(tester, 'Settings');
  final entry = find.byKey(const Key('open-restrictions'));
  await tester.scrollUntilVisible(
    entry,
    100,
    scrollable: find
        .descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await _tap(tester, entry);
}

Future<void> _createRule(WidgetTester tester) async {
  await _tap(tester, find.byKey(const Key('restriction-new')));
  await _tap(tester, find.byKey(const Key('rule-preview')));
  expect(find.text('Check before turning on'), findsOneWidget);
  await _tap(tester, find.byKey(const Key('rule-authorize')));
}

void main() {
  testWidgets('U12 preview → authorize schedules window reminders; '
      'REM-01/R16 only the notification prompt, after a tap', (tester) async {
    final os = FakeReminderPlatform();
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      reminderPlatform: os,
    );
    await _openRestrictions(tester);
    expect(find.byKey(const Key('restrictions-capability')), findsOneWidget);
    expect(os.permissionRequests, 0);
    await _createRule(tester);
    expect(os.permissionRequests, 1);
    final rule = session.restrictions!.rules().single;
    expect(rule.snapshot.state, RuleState.authorized);
    expect(rule.snapshot.mode, RestrictionMode.reminder);
    // Tue–Thu at 21:00 Almaty within the 3-day horizon.
    expect(os.scheduled, hasLength(3));
    expect(
      os.bodies.first,
      'MindFriend|A reminder about the screen-free window you chose.',
    );
  });

  testWidgets('R02 denied notification permission leaves the rule off', (
    tester,
  ) async {
    final os = FakeReminderPlatform(grant: false);
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      reminderPlatform: os,
    );
    await _openRestrictions(tester);
    await _createRule(tester);
    expect(session.restrictions!.rules(), isEmpty);
    expect(os.scheduled, isEmpty);
  });

  testWidgets('UX24/REM-03 one-tap disable from help, no confirmation', (
    tester,
  ) async {
    final os = FakeReminderPlatform();
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      reminderPlatform: os,
    );
    await _openRestrictions(tester);
    await _createRule(tester);
    expect(os.scheduled, isNotEmpty);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Help').first);
    await tester.pumpAndSettle();
    await _tap(tester, find.byKey(const Key('disable-all')));
    expect(find.byType(AlertDialog), findsNothing);
    expect(session.restrictions!.anyAuthorized, isFalse);
    expect(os.scheduled, isEmpty);
  });
}
