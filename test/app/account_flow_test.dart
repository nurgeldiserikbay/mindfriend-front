import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/cloud/credentials.dart';
import 'package:mindfriend/data/settings_repository.dart';
import 'package:mindfriend/data/workspace/key_store.dart';
import 'package:mindfriend/features/settings/settings_screen.dart';

import '../cloud/fake_cloud.dart';
import '../data/db_test_utils.dart';
import 'session_harness.dart';

Future<void> _openAccount(WidgetTester tester) async {
  final f = find.byKey(const Key('open-account'));
  await tester.scrollUntilVisible(
    f,
    100,
    scrollable: find
        .descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await _tap(tester, f);
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

FakeCloud _cloud({bool newAccount = false}) => FakeCloud({
  'POST /v1/auth/challenges': (_) => json(200, {
    'data': {'challengeId': '00000000-0000-4000-8000-0000000000c1'},
  }),
  'POST /v1/auth/verify': (_) => newAccount
      ? json(202, {
          'data': {
            'enrollmentCredential': 'e' * 40,
            'expiresAt': '2026-12-01T06:00:00Z',
            'termsVersion': 'terms-1',
          },
        })
      : json(201, tokens()),
  'POST /v1/auth/enroll': (_) => json(200, tokens()),
  'POST /v1/auth/logout': (_) => json(200, {
    'data': {'ok': true},
  }),
});

Future<void> _signIn(WidgetTester tester, {bool terms = false}) async {
  await tapTab(tester, 'Settings');
  await _openAccount(tester);
  await tester.enterText(
    find.byKey(const Key('account-email')),
    'person@example.test',
  );
  await tester.pumpAndSettle();
  await _tap(tester, find.byKey(const Key('account-send-code')));
  await tester.enterText(find.byKey(const Key('account-code')), '123456');
  await tester.pumpAndSettle();
  await _tap(tester, find.byKey(const Key('account-verify')));
  if (terms) {
    expect(find.byKey(const Key('account-create')), findsOneWidget);
    final create = tester.widget<FilledButton>(
      find.byKey(const Key('account-create')),
    );
    expect(create.onPressed, isNull, reason: 'terms not yet accepted');
    await _tap(tester, find.byKey(const Key('terms-accept')));
    await _tap(tester, find.byKey(const Key('account-create')));
  }
}

void main() {
  testWidgets('no cloud address: no account entry and no traffic', (
    tester,
  ) async {
    await pumpSessionApp(tester, locale: const Locale('en'));
    await tapTab(tester, 'Settings');
    await tester.scrollUntilVisible(
      find.byKey(const Key('open-privacy')),
      100,
      scrollable: find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.byKey(const Key('open-account')), findsNothing);
  });

  testWidgets(
    'sign-in opens a separate account workspace; guest data stays apart',
    (tester) async {
      final keys = InMemoryKeyStore();
      final cloud = _cloud();
      final session = await pumpSessionApp(
        tester,
        locale: const Locale('en'),
        keys: keys,
        cloudApi: cloud.api,
      );
      final guestId = session.database!.workspaceId;
      session.programs!.enroll(
        programId: 'P02',
        withBaseline: false,
        today: session.today,
        timezone: 'Asia/Almaty',
      );

      await _signIn(tester);

      expect(session.workspaceKind, 'account');
      final accountId = session.database!.workspaceId;
      expect(accountId, isNot(guestId));
      expect(session.cloud, isNotNull);
      // L07/AUTH-12: nothing from the guest workspace moved over.
      expect(session.programs!.currentEnrollment(), isNull);
      expect(
        SettingsRepository(
          session.database!.db,
          now: () => 0,
        ).get(SettingsRepository.keyAdultConfirmedAt),
        isNotNull,
      );
      final creds = await CredentialStore(keys).read(accountId);
      expect(creds!.refreshToken, startsWith('refresh-1'));
      // Refresh token never lands in the database.
      final dump = session.database!.db
          .select('SELECT value FROM app_setting')
          .map((r) => r['value'])
          .join();
      expect(dump, isNot(contains('refresh-1')));
      expect(
        session.database!.db
            .select('SELECT account_id FROM sync_state')
            .single['account_id'],
        '00000000-0000-4000-8000-00000000a001',
      );

      // Sign out, keep the copy: back to the guest workspace with its data.
      await _openAccount(tester);
      await _tap(tester, find.byKey(const Key('account-sign-out')));
      await _tap(tester, find.byKey(const Key('sign-out-keep')));
      expect(session.database!.workspaceId, guestId);
      expect(session.programs!.currentEnrollment(), isNotNull);
      expect(await CredentialStore(keys).read(accountId), isNull);
      expect(cloud.to('/v1/auth/logout'), hasLength(1));
      final reg = await session.manager.registry.load();
      expect(reg.workspaces.map((w) => w.id), contains(accountId));

      // Signing in again reuses the same account workspace.
      await _signIn(tester);
      expect(session.database!.workspaceId, accountId);
    },
  );

  testWidgets('UX28 new account needs explicit terms; decline keeps guest', (
    tester,
  ) async {
    final cloud = _cloud(newAccount: true);
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      cloudApi: cloud.api,
    );
    final guestId = session.database!.workspaceId;
    await _signIn(tester);
    await _tap(tester, find.byKey(const Key('account-decline')));
    expect(session.database!.workspaceId, guestId);
    expect(cloud.to('/v1/auth/enroll'), isEmpty);

    await _signIn(tester, terms: true);
    expect(session.workspaceKind, 'account');
    expect(cloud.to('/v1/auth/enroll').single.body!['termsVersion'], 'terms-1');
  });

  testWidgets('sign-out with deletion removes only the account copy', (
    tester,
  ) async {
    final dir = tempDir();
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      dir: dir,
      cloudApi: _cloud().api,
    );
    final guestId = session.database!.workspaceId;
    await _signIn(tester);
    final accountId = session.database!.workspaceId;
    await _openAccount(tester);
    await _tap(tester, find.byKey(const Key('account-sign-out')));
    await _tap(tester, find.byKey(const Key('sign-out-delete')));
    expect(session.database!.workspaceId, guestId);
    final reg = await session.manager.registry.load();
    expect(reg.workspaces.map((w) => w.id), isNot(contains(accountId)));
    expect(
      session.manager.registry.databaseFile(accountId).existsSync(),
      isFalse,
    );
  });

  testWidgets('wrong code shows a neutral message and keeps the form', (
    tester,
  ) async {
    final cloud = _cloud();
    cloud.routes['POST /v1/auth/verify'] = (_) =>
        error(401, 'invalid_or_expired');
    await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      cloudApi: cloud.api,
    );
    await _signIn(tester);
    expect(
      find.text('The code is wrong or expired. Request a new one.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('account-verify')), findsOneWidget);
  });

  testWidgets('sync consent: explicit choice about existing entries', (
    tester,
  ) async {
    final cloud = _cloud();
    var rev = 0;
    cloud.routes['POST /v1/consents'] = (_) => json(200, {
      'data': {'id': 'k', 'revision': ++rev},
    });
    cloud.routes['POST /v1/auth/refresh'] = (_) => json(200, tokens());
    cloud.routes['POST /v1/sync'] = (c) => json(200, {
      'data': {
        'cursor': 'c1',
        'hasMore': false,
        'resetRequired': false,
        'results': [
          for (final ch
              in (c.body!['changes']! as List).cast<Map<String, Object?>>())
            {
              'operationId': ch['operationId'],
              'status': 'applied',
              'revision': 1,
            },
        ],
        'changes': [],
      },
    });
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      cloudApi: cloud.api,
    );
    await _signIn(tester);
    session.reviews!.recordCheckIn(
      'perceived_tension',
      2,
      date: session.today,
      timezone: 'Asia/Almaty',
    );
    await _openAccount(tester);
    await _tap(tester, find.byKey(const Key('sync-consent')));
    expect(find.text('Also send entries recorded earlier (1)'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('sync-include-existing')));
    await _tap(tester, find.byKey(const Key('sync-consent-confirm')));
    expect(session.consents!.granted('sync'), isTrue);
    final sent = cloud.to('/v1/sync').single.body!['changes']! as List;
    expect(sent, hasLength(1));
    expect(find.byKey(const Key('sync-status')), findsOneWidget);
    expect(find.text('Synced: 1 sent, 0 received.'), findsOneWidget);

    // Revoke: no more uploads.
    await _tap(tester, find.byKey(const Key('sync-consent')));
    await _tap(tester, find.byKey(const Key('sync-consent-confirm')));
    expect(session.consents!.granted('sync'), isFalse);
    expect(cloud.to('/v1/consents').last.body!['decision'], 'revoke');
  });
}
