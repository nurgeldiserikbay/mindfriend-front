import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/cloud/credentials.dart';
import 'package:mindfriend/data/settings_repository.dart';
import 'package:mindfriend/data/workspace/key_store.dart';
import 'package:mindfriend/features/account/cloud_data_section.dart';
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
  if (f.evaluate().isEmpty) {
    // Below the fold of a lazy list (account screen).
    await tester.scrollUntilVisible(
      f,
      200,
      scrollable: find.byType(Scrollable).last,
    );
  }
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

  testWidgets('journal sync: separate consent, passphrase twice, only the '
      'wrapped key leaves the device', (tester) async {
    final cloud = _cloud();
    var rev = 0;
    Map<String, Object?>? envelope;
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
    cloud.routes['GET /v1/journal-key'] = (_) => envelope == null
        ? error(404, 'not_found')
        : json(200, {'data': envelope});
    cloud.routes['PUT /v1/journal-key'] = (c) {
      envelope = {...c.body!, 'revision': 1}..remove('expectedRevision');
      return json(200, {'data': envelope});
    };
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      cloudApi: cloud.api,
    );
    await _signIn(tester);
    await _openAccount(tester);
    expect(find.byKey(const Key('diary-consent')), findsNothing);
    await _tap(tester, find.byKey(const Key('sync-consent')));
    await _tap(tester, find.byKey(const Key('sync-consent-confirm')));
    await _tap(tester, find.byKey(const Key('diary-consent')));
    await _tap(tester, find.byKey(const Key('diary-consent-confirm')));
    expect(session.consents!.granted('diary_sync'), isTrue);

    await _tap(tester, find.byKey(const Key('diary-set')));
    await tester.enterText(find.byKey(const Key('diary-pass')), 'short');
    await tester.enterText(find.byKey(const Key('diary-pass-repeat')), 'short');
    await _tap(tester, find.byKey(const Key('diary-pass-ok')));
    expect(find.text('The passphrase is too short.'), findsOneWidget);
    const pass = 'a long journal passphrase';
    await tester.enterText(find.byKey(const Key('diary-pass')), pass);
    await tester.enterText(
      find.byKey(const Key('diary-pass-repeat')),
      '$pass!',
    );
    await _tap(tester, find.byKey(const Key('diary-pass-ok')));
    expect(find.text('The passphrases do not match.'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('diary-pass-repeat')), pass);
    await _tap(tester, find.byKey(const Key('diary-pass-ok')));
    for (
      var i = 0;
      i < 20 && find.byKey(const Key('diary-ready')).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pumpAndSettle();
    }
    final put = cloud.to('/v1/journal-key').where((c) => c.method == 'PUT');
    expect(put, hasLength(1));
    expect(put.single.body!['expectedRevision'], 0);
    expect(put.single.body.toString(), isNot(contains(pass)));
    expect(find.byKey(const Key('diary-ready')), findsOneWidget);
  });

  testWidgets('U19 guest import: only after an explicit category choice', (
    tester,
  ) async {
    final cloud = _cloud();
    var committed = false;
    Map<String, Object?>? imported;
    cloud.routes['POST /v1/consents'] = (_) => json(200, {
      'data': {'id': 'k', 'revision': 1},
    });
    cloud.routes['POST /v1/me/import/preview'] = (c) {
      imported = (c.body!['records']! as List).single as Map<String, Object?>;
      return json(200, {
        'data': {
          'previewId': '00000000-0000-4000-8000-0000000000d1',
          'expiresAt': '2026-12-01T05:15:00Z',
          'conflictingEnrollment': false,
          'selectionHash': 'a' * 64,
        },
      });
    };
    cloud.routes['POST /v1/me/import/commit'] = (_) {
      committed = true;
      return json(200, {
        'data': {'ok': true},
      });
    };
    cloud.routes['POST /v1/sync'] = (_) => json(200, {
      'data': {
        'cursor': committed ? 'c2' : 'c1',
        'hasMore': false,
        'resetRequired': false,
        'results': [],
        'changes': [
          if (committed && imported != null)
            {
              'entityId': imported!['localId'],
              'kind': 'checkIn',
              'revision': 1,
              'tombstone': false,
              'payload': imported!['payload'],
            },
        ],
      },
    });
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      cloudApi: cloud.api,
    );
    session.reviews!.recordCheckIn(
      'perceived_tension',
      3,
      date: session.today,
      timezone: 'Asia/Almaty',
    );
    await _signIn(tester);
    expect(session.workspaceKind, 'account');
    await _openAccount(tester);
    expect(
      find.byKey(const Key('import-open')),
      findsNothing,
      reason: 'no import offer before the sync consent',
    );
    await _tap(tester, find.byKey(const Key('sync-consent')));
    await _tap(tester, find.byKey(const Key('sync-consent-confirm')));
    await _tap(tester, find.byKey(const Key('import-open')));
    expect(find.text('Check-ins (1)'), findsOneWidget);
    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('import-confirm')),
    );
    expect(confirm.onPressed, isNull, reason: 'nothing chosen yet');
    expect(cloud.to('/v1/me/import/preview'), isEmpty);
    await _tap(tester, find.byKey(const Key('import-checkIns')));
    await _tap(tester, find.byKey(const Key('import-confirm')));
    expect(imported!['category'], 'checkIns');
    expect((imported!['payload']! as Map)['value'], 3);
    expect(cloud.to('/v1/me/import/commit'), hasLength(1));
    expect(find.text('Entries brought: 1.'), findsOneWidget);
    // Arrived through sync into the account workspace; nothing left to offer.
    expect(session.database!.db.select('SELECT * FROM check_in'), hasLength(1));
    expect(find.byKey(const Key('import-open')), findsNothing);
  });

  testWidgets('cloud export: step-up code, then one download', (tester) async {
    final cloud = _cloud();
    const job = '00000000-0000-4000-8000-0000000000f1';
    var recent = false;
    var status = 'pending';
    cloud.routes['POST /v1/me/export'] = (_) => recent
        ? json(200, {
            'data': {'id': job, 'status': 'pending'},
          })
        : error(403, 'recent_auth_required');
    cloud.routes['GET /v1/me/export/$job'] = (_) => json(200, {
      'data': {'id': job, 'status': status},
    });
    cloud.routes['POST /v1/me/export/$job/download'] = (_) => json(200, {
      'data': {'downloadToken': 't' * 43, 'expiresAt': '2026-12-01T05:10:00Z'},
    });
    cloud.routes['POST /v1/me/export/$job/redeem'] = (_) => http.Response.bytes(
      [80, 75, 5, 6],
      200,
      headers: {'content-type': 'application/zip'},
    );
    final saved = <String, List<int>>{};
    CloudDataSection.sinkOverride = (name, bytes) async => saved[name] = bytes;
    addTearDown(() => CloudDataSection.sinkOverride = null);
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      cloudApi: cloud.api,
    );
    await _signIn(tester);
    await _openAccount(tester);
    final firstRefresh = await tester.runAsync(
      () => session.credentials!.read(session.database!.workspaceId),
    );

    // The server wants recent authentication: a step-up code for this
    // session, then the same request. No new sign-in, no new tokens.
    cloud.routes['POST /v1/auth/step-up/challenge'] = (_) => json(200, {
      'data': {
        'challengeId': '00000000-0000-4000-8000-0000000000c9',
        'expiresAt': '2026-12-01T05:10:00Z',
      },
    });
    var wrong = true;
    cloud.routes['POST /v1/auth/step-up/verify'] = (_) {
      if (wrong) {
        wrong = false;
        return error(409, 'invalid_code');
      }
      recent = true;
      return json(200, {
        'data': {'recentAuthAt': '2026-12-01T05:01:00Z'},
      });
    };
    await _tap(tester, find.byKey(const Key('cloud-export')));
    expect(find.byKey(const Key('reauth-email')), findsNothing);
    await _tap(tester, find.byKey(const Key('reauth-send')));
    await tester.enterText(find.byKey(const Key('reauth-code')), '000000');
    await _tap(tester, find.byKey(const Key('reauth-verify')));
    expect(find.byKey(const Key('reauth-error')), findsOneWidget);
    expect(cloud.to('/v1/me/export'), hasLength(1));
    await tester.enterText(find.byKey(const Key('reauth-code')), '654321');
    await _tap(tester, find.byKey(const Key('reauth-verify')));
    expect(cloud.to('/v1/auth/step-up/verify').last.body, {
      'challengeId': '00000000-0000-4000-8000-0000000000c9',
      'code': '654321',
    });
    expect(cloud.to('/v1/me/export'), hasLength(2));
    expect(
      cloud
          .to('/v1/me/export')
          .map((c) => c.headers['idempotency-key'])
          .toSet(),
      hasLength(1),
      reason: 'same intent, same key',
    );
    final kept = await tester.runAsync(
      () => session.credentials!.read(session.database!.workspaceId),
    );
    expect(kept!.refreshToken, firstRefresh!.refreshToken);
    expect(cloud.to('/v1/auth/logout'), isEmpty, reason: 'session continues');
    expect(cloud.to('/v1/auth/verify'), hasLength(1), reason: 'sign-in only');
    expect(find.text('The export is being prepared.'), findsOneWidget);

    await _tap(tester, find.byKey(const Key('cloud-export-check')));
    expect(find.byKey(const Key('cloud-export-download')), findsNothing);
    status = 'completed';
    await _tap(tester, find.byKey(const Key('cloud-export-check')));
    await _tap(tester, find.byKey(const Key('cloud-export-download')));
    expect(saved.values.single, [80, 75, 5, 6]);
    expect(saved.keys.single, startsWith('mindfriend-cloud-export-'));
    expect(cloud.to('/v1/me/export/$job/redeem').single.body, {
      'downloadToken': 't' * 43,
    });
    expect(find.text('The export was downloaded.'), findsOneWidget);
  });

  testWidgets('account deletion: typed confirmation, then back to guest', (
    tester,
  ) async {
    final cloud = _cloud();
    cloud.routes['DELETE /v1/me'] = (_) => json(200, {
      'data': {
        'id': '00000000-0000-4000-8000-0000000000f2',
        'status': 'pending',
      },
    });
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      cloudApi: cloud.api,
    );
    final guest = session.database!.workspaceId;
    await _signIn(tester);
    await _openAccount(tester);
    final account = session.database!.workspaceId;
    await _tap(tester, find.byKey(const Key('account-delete')));
    FilledButton confirm() => tester.widget<FilledButton>(
      find.byKey(const Key('account-delete-confirm')),
    );
    expect(confirm().onPressed, isNull);
    await tester.enterText(
      find.byKey(const Key('account-delete-word')),
      'delete',
    );
    await tester.pumpAndSettle();
    expect(confirm().onPressed, isNotNull);
    await _tap(tester, find.byKey(const Key('account-delete-confirm')));
    expect(cloud.to('/v1/me').single.method, 'DELETE');
    expect(session.database!.workspaceId, guest);
    expect(
      await tester.runAsync(() => session.credentials!.read(account)),
      isNull,
    );
    final kept = await tester.runAsync(() => session.manager.registry.load());
    expect(
      kept!.workspaces.map((w) => w.id),
      contains(account),
      reason: 'local copy kept unless chosen',
    );
  });
}
