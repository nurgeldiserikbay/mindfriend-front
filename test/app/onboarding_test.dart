import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/app/app.dart';
import 'package:mindfriend/app/home_shell.dart';
import 'package:mindfriend/app/session.dart';
import 'package:mindfriend/app/settings_controller.dart';
import 'package:mindfriend/data/settings_repository.dart';
import 'package:mindfriend/data/workspace/key_store.dart';
import 'package:mindfriend/features/onboarding/onboarding_flow.dart';
import 'package:mindfriend/features/storage/storage_problem_screen.dart';

import '../core/fixtures.dart';
import '../data/db_test_utils.dart';

Future<AppSession> _pumpSession(
  WidgetTester tester, {
  required Directory dir,
  required InMemoryKeyStore keys,
}) async {
  location('Asia/Almaty'); // initialise tz data
  tester.view.physicalSize =
      const Size(360, 740) * tester.view.devicePixelRatio;
  addTearDown(tester.view.resetPhysicalSize);
  final settings = SettingsController(locale: const Locale('en'));
  final session = AppSession(
    manager: testManager(dir: dir, keys: keys),
    settings: settings,
    catalog: loadCatalog(),
    timezoneName: 'Asia/Almaty',
    now: () => 1764590400000,
  );
  addTearDown(session.close);
  await tester.pumpWidget(MindFriendApp(settings: settings, session: session));
  await session.start();
  await tester.pumpAndSettle();
  return session;
}

void main() {
  testWidgets('UX19 offline local entry: U01 → U02 → home, no auth', (
    tester,
  ) async {
    final dir = tempDir();
    final session = await _pumpSession(
      tester,
      dir: dir,
      keys: InMemoryKeyStore(),
    );
    expect(find.byKey(const Key('u01')), findsOneWidget);
    expect(find.textContaining('without an account'), findsWidgets);

    await tester.tap(find.text('Continue without an account'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('u02')), findsOneWidget);

    // Continue disabled until both confirmations.
    final button = find.widgetWithText(FilledButton, 'Continue');
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    await tester.tap(find.text('I am 18 or older'));
    await tester.tap(
      find.text('I understand the app does not replace a professional'),
    );
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(find.byType(HomeShell), findsOneWidget);
    expect(session.status, SessionStatus.ready);
    final repo = SettingsRepository(session.database!.db, now: () => 0);
    expect(repo.get(SettingsRepository.keyAdultConfirmedAt), '1764590400000');
  });

  testWidgets('UX02/BR-T01 underage exit stores nothing', (tester) async {
    final dir = tempDir();
    await _pumpSession(tester, dir: dir, keys: InMemoryKeyStore());
    await tester.tap(find.text('Continue without an account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('I am under 18'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('u02-underage')), findsOneWidget);
    expect(find.textContaining('Nothing has been saved'), findsOneWidget);
    expect(dir.listSync(), isEmpty, reason: 'no workspace, no registry');
    // Help stays reachable from the exit screen.
    expect(find.text('Help'), findsOneWidget);
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('u02')), findsOneWidget);
  });

  testWidgets('settings persist across restart', (tester) async {
    final dir = tempDir();
    final keys = InMemoryKeyStore();
    final first = await _pumpSession(tester, dir: dir, keys: keys);
    await first.completeEligibility();
    first.settings.setLocale(const Locale('kk'));
    first.close();

    final second = await _pumpSession(tester, dir: dir, keys: keys);
    expect(second.status, SessionStatus.ready);
    expect(second.settings.locale, const Locale('kk'));
    expect(find.text('Бүгін'), findsWidgets);
  });

  testWidgets('L05 key unavailable: retry and help, no reset option', (
    tester,
  ) async {
    final dir = tempDir();
    final keys = InMemoryKeyStore();
    final first = await _pumpSession(tester, dir: dir, keys: keys);
    await first.completeEligibility();
    first.close();

    await _pumpSession(tester, dir: dir, keys: InMemoryKeyStore());
    expect(find.byType(StorageProblemScreen), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Start over'), findsNothing);
    expect(find.text('Help'), findsOneWidget);
  });

  testWidgets('onboarding pages meet tap-target and contrast guidelines', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pumpSession(tester, dir: tempDir(), keys: InMemoryKeyStore());
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    await tester.tap(find.text('Continue without an account'));
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingFlow), findsOneWidget);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    handle.dispose();
  });
}
