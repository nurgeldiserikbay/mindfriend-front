import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/app/app.dart';
import 'package:mindfriend/app/session.dart';
import 'package:mindfriend/app/settings_controller.dart';
import 'package:mindfriend/cloud/cloud_api.dart';
import 'package:mindfriend/cloud/credentials.dart';
import 'package:mindfriend/core/safety/safety_resources.dart';
import 'package:mindfriend/platform/reminder_platform.dart';
import 'package:mindfriend/data/workspace/key_store.dart';

import '../core/fixtures.dart';
import '../data/db_test_utils.dart';

/// Synthetic clock: 2026-12-01 10:00 Asia/Almaty (05:00Z).
int fixedNow = DateTime.utc(2026, 12, 1, 5).millisecondsSinceEpoch;

/// Full app with a real encrypted workspace in a temp dir.
Future<AppSession> pumpSessionApp(
  WidgetTester tester, {
  Directory? dir,
  InMemoryKeyStore? keys,
  Locale locale = const Locale('ru'),
  bool onboard = true,
  int Function()? now,
  bool publicBuild = false,
  ReminderPlatform reminderPlatform = const NoReminderPlatform(),
  CloudApi? cloudApi,
  Map<String, String> contentKeys = const {},
}) async {
  location('Asia/Almaty');
  tester.view.physicalSize =
      const Size(360, 740) * tester.view.devicePixelRatio;
  addTearDown(tester.view.resetPhysicalSize);
  final settings = SettingsController(locale: locale);
  final keyStore = keys ?? InMemoryKeyStore();
  final session = AppSession(
    manager: testManager(dir: dir ?? tempDir(), keys: keyStore),
    cloudApi: cloudApi,
    contentKeys: contentKeys,
    credentials: cloudApi == null ? null : CredentialStore(keyStore),
    settings: settings,
    catalog: loadCatalog(),
    timezoneName: 'Asia/Almaty',
    resources: SafetyResourcePackage.parse(
      File(bundledSafetyResourcesAsset).readAsStringSync(),
      expectedSha256: bundledSafetyResourcesSha256,
    ),
    publicBuild: publicBuild,
    reminderPlatform: reminderPlatform,
    now: now ?? () => fixedNow,
  );
  addTearDown(session.close);
  await tester.pumpWidget(MindFriendApp(settings: settings, session: session));
  await session.start();
  if (onboard) {
    await session.completeEligibility();
    settings.setLocale(locale);
  }
  await tester.pumpAndSettle();
  return session;
}

Future<void> tapTab(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(of: find.byType(NavigationBar), matching: find.text(label)),
  );
  await tester.pumpAndSettle();
}
