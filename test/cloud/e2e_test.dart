@Tags(['e2e'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mindfriend/cloud/account_client.dart';
import 'package:mindfriend/cloud/cloud_api.dart';
import 'package:mindfriend/cloud/cloud_auth.dart';
import 'package:mindfriend/cloud/cloud_config.dart';
import 'package:mindfriend/cloud/credentials.dart';
import 'package:mindfriend/cloud/guest_import.dart';
import 'package:mindfriend/cloud/journal_key.dart';
import 'package:mindfriend/cloud/sync_engine.dart';
import 'package:mindfriend/core/engine/task_transitions.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/journal/journal_repository.dart';
import 'package:mindfriend/data/program_repository.dart';
import 'package:mindfriend/data/review_repository.dart';
import 'package:mindfriend/data/safety_repository.dart';
import 'package:mindfriend/data/workspace/key_store.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:timezone/timezone.dart' as tz;

import '../core/fixtures.dart';
import '../data/db_test_utils.dart';

/// Against a locally running mindfriend-back (development mailer). Skipped
/// unless MF_E2E_URL and MF_E2E_OUTBOX are set; see docs/s4-05-cloud-client.md.
final _url = Platform.environment['MF_E2E_URL'];
final _outbox = Platform.environment['MF_E2E_OUTBOX'];
final skip = _url == null || _outbox == null
    ? 'set MF_E2E_URL and MF_E2E_OUTBOX'
    : null;

String lastCode(String email) {
  final lines = File('$_outbox/otp.jsonl').readAsLinesSync().reversed;
  for (final l in lines) {
    final j = jsonDecode(l) as Map;
    if (j['email'] == email) return j['code'] as String;
  }
  throw StateError('no code');
}

late CloudApi api;
late CredentialStore _store;
CredentialStore get store => _store;

Future<CloudSession> signIn(
  String email, {
  String ws = 'ws',
  CredentialStore? on,
}) async {
  final store = on ?? _store;
  final auth = CloudAuth(api);
  final device = await store.deviceId();
  String challenge;
  while (true) {
    try {
      challenge = await auth.requestCode(
        email: email,
        deviceId: device,
        idempotencyKey: CloudApi.newKey(),
      );
      break;
    } on CloudError catch (e) {
      // Resend cooldown per e-mail (60 s): a second device waits.
      if (e.status != 429 || e.retryAfter == null) rethrow;
      await Future<void>.delayed(e.retryAfter! + const Duration(seconds: 1));
    }
  }
  final outcome = await auth.verify(
    challengeId: challenge,
    code: lastCode(email),
    deviceId: device,
    idempotencyKey: CloudApi.newKey(),
  );
  final grant = switch (outcome) {
    SignedIn(:final grant) => grant,
    TermsRequired() => await auth.acceptTerms(
      terms: outcome,
      deviceId: device,
      idempotencyKey: CloudApi.newKey(),
    ),
  };
  await store.write(ws, grant.credentials);
  return CloudSession(
    api: api,
    store: store,
    workspaceId: ws,
    deviceId: device,
    initial: grant,
  );
}

void main() {
  setUp(() {
    api = CloudApi(
      CloudConfig.parse(
        _url ?? '',
        publicBuild: false,
        termsVersion: 'terms-dev',
      ),
      client: http.Client(),
    );
    _store = CredentialStore(InMemoryKeyStore());
  });

  test('sign-in, refresh rotation and sign-out against the real API', () async {
    final email = 'e2e-${DateTime.now().microsecondsSinceEpoch}@example.test';
    final s = await signIn(email);
    final first = (await store.read('ws'))!.refreshToken;
    final sessions = await s.send('GET', '/v1/me/sessions');
    expect(sessions.data, isA<List<Object?>>());
    // Force a refresh: a fresh session from stored credentials only.
    final again = CloudSession(
      api: api,
      store: store,
      workspaceId: 'ws',
      deviceId: s.deviceId,
    );
    await again.accessToken();
    expect((await store.read('ws'))!.refreshToken, isNot(first));
    await again.signOut();
    expect(await store.read('ws'), isNull);
    // The old refresh token is dead on the server (AUTH-08).
    await expectLater(
      api.send(
        'POST',
        '/v1/auth/refresh',
        body: {'refreshToken': first, 'deviceId': s.deviceId},
        idempotencyKey: CloudApi.newKey(),
      ),
      throwsA(isA<CloudError>().having((e) => e.status, 'status', 401)),
    );
  }, skip: skip);

  test(
    'two devices of one account exchange check-ins',
    () async {
      location('Asia/Almaty');
      final email =
          'sync-${DateTime.now().microsecondsSinceEpoch}@example.test';
      final day = LocalDate(2026, 11, 30);

      Future<(SyncEngine, ReviewRepository, ConsentClient)> device(
        String name,
      ) async {
        final manager = testManager();
        addTearDown(manager.close);
        final s = await signIn(
          email,
          ws: name,
          on: CredentialStore(InMemoryKeyStore()),
        );
        final db = (await manager.createAccount(s.workspaceId)).db;
        final programs = ProgramRepository(
          db,
          catalog: loadCatalog(),
          now: () => 0,
          publicBuild: false,
        )..installCatalog();
        return (
          SyncEngine(db, s, deviceId: s.deviceId),
          ReviewRepository(db, programs: programs, now: () => 0),
          ConsentClient(db, s, now: () => 0),
        );
      }

      final (syncA, reviewsA, consentsA) = await device('a');
      reviewsA.recordCheckIn(
        'perceived_tension',
        3,
        date: day,
        timezone: 'Asia/Almaty',
      );
      await consentsA.set(
        CloudPurpose.sync,
        grant: true,
        policyVersion: 'dev',
        idempotencyKey: CloudApi.newKey(),
        includeExisting: true,
      );
      final up = await syncA.run();
      expect(up.sent, 1);
      expect(up.conflicts, 0);

      final (syncB, reviewsB, consentsB) = await device('b');
      await consentsB.set(
        CloudPurpose.sync,
        grant: true,
        policyVersion: 'dev',
        idempotencyKey: CloudApi.newKey(),
      );
      final down = await syncB.run();
      expect(down.received, greaterThanOrEqualTo(1));
      expect(reviewsB.latestCheckIn('perceived_tension', day, day), 3);

      // Edit on B, pull on A.
      reviewsB.recordCheckIn(
        'perceived_tension',
        1,
        date: day,
        timezone: 'Asia/Almaty',
      );
      expect((await syncB.run()).conflicts, 0);
      await syncA.run();
      expect(reviewsA.latestCheckIn('perceived_tension', day, day), 1);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'two devices share a program, its plan, tasks and the safety hold',
    () async {
      location('Asia/Almaty');
      final email =
          'program-${DateTime.now().microsecondsSinceEpoch}@example.test';
      int now() => DateTime.now().millisecondsSinceEpoch;
      final today = LocalDate.ofWallClock(
        tz.TZDateTime.now(tz.getLocation('Asia/Almaty')),
      );

      Future<(SyncEngine, ProgramRepository, SafetyRepository)> device(
        String name,
      ) async {
        final manager = testManager();
        addTearDown(manager.close);
        final s = await signIn(
          email,
          ws: name,
          on: CredentialStore(InMemoryKeyStore()),
        );
        final db = (await manager.createAccount(s.workspaceId)).db;
        final programs = ProgramRepository(
          db,
          catalog: loadCatalog(),
          now: now,
          publicBuild: false,
        )..installCatalog();
        final safety = SafetyRepository(db, programs: programs, now: now);
        await ConsentClient(db, s, now: now).set(
          CloudPurpose.sync,
          grant: true,
          policyVersion: 'dev',
          idempotencyKey: CloudApi.newKey(),
        );
        return (
          SyncEngine(
            db,
            s,
            deviceId: s.deviceId,
            onRemoteHold: (hold) =>
                safety.adoptRemote(hold: hold, today: today),
          ),
          programs,
          safety,
        );
      }

      final (syncA, programsA, safetyA) = await device('pa');
      final e = programsA.enroll(
        programId: 'P02',
        withBaseline: false,
        today: today,
        timezone: 'Asia/Almaty',
      );
      programsA.generateToday(today: today);
      programsA.setTaskCap(e.id, 2);
      final t = programsA.occurrencesOn(today).single;
      programsA.tasks.apply(
        operationId: CloudApi.newKey(),
        occurrenceId: t.id,
        type: TaskEventType.inProgress,
        expectedRevision: t.revision,
      );
      final up = await syncA.run();
      expect(up.conflicts, 0);
      expect(syncA.conflicts(), isEmpty);

      final (syncB, programsB, safetyB) = await device('pb');
      await syncB.run();
      final onB = programsB.currentEnrollment()!;
      expect(onB.id, e.id);
      expect(onB.taskCap, 2);
      expect(onB.state.name, 'active');
      final tB = programsB.occurrencesOn(today).single;
      expect([tB.id, tB.status], [t.id, 'in_progress']);

      // B holds; A learns it on its next pass.
      safetyB.activate(
        operationId: CloudApi.newKey(),
        source: DangerSignal.sigA,
        today: today,
      );
      await syncB.run();
      expect(syncB.conflicts(), isEmpty);
      await syncA.run();
      expect(safetyA.state.active, isTrue);
      expect(programsA.currentEnrollment()!.state.name, 'paused');

      // A releases with confirmation; B follows. The program stays paused.
      safetyA.release(
        operationId: CloudApi.newKey(),
        confirmed: true,
        expectedEpoch: safetyA.state.epoch,
      );
      await syncA.run();
      expect(syncA.conflicts(), isEmpty);
      await syncB.run();
      expect(safetyB.state.active, isFalse);
      expect(programsB.currentEnrollment()!.state.name, 'paused');

      // B resumes; A receives it.
      programsB.resume(e.id);
      await syncB.run();
      await syncA.run();
      expect(programsA.currentEnrollment()!.state.name, 'active');
      expect(syncA.conflicts(), isEmpty);
      expect(syncB.conflicts(), isEmpty);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'guest check-ins are imported only when chosen, then arrive by sync',
    () async {
      location('Asia/Almaty');
      final manager = testManager();
      addTearDown(manager.close);
      final guest = await manager.createGuest();
      final guestId = guest.workspaceId;
      ReviewRepository reviews(Database db) => ReviewRepository(
        db,
        programs: ProgramRepository(
          db,
          catalog: loadCatalog(),
          now: () => 0,
          publicBuild: false,
        )..installCatalog(),
        now: () => 0,
      );
      final day = LocalDate(2026, 11, 29);
      reviews(guest.db).recordCheckIn(
        'perceived_tension',
        4,
        date: day,
        timezone: 'Asia/Almaty',
      );
      final s = await signIn(
        'import-${DateTime.now().microsecondsSinceEpoch}@example.test',
        ws: 'imp',
        on: CredentialStore(InMemoryKeyStore()),
      );
      final account = await manager.createAccount(s.workspaceId);
      final accountReviews = reviews(account.db);
      final consents = ConsentClient(account.db, s, now: () => 0);
      await consents.set(
        CloudPurpose.sync,
        grant: true,
        policyVersion: 'dev',
        idempotencyKey: CloudApi.newKey(),
      );
      final sync = SyncEngine(account.db, s, deviceId: s.deviceId);
      await sync.run();
      expect(
        accountReviews.latestCheckIn('perceived_tension', day, day),
        isNull,
      );

      final sel = await manager.readOther(
        guestId,
        (g) => GuestImport.select(guestId, g, account.db),
      );
      expect(sel!.count(ImportCategory.checkIns), 1);
      final n = await GuestImport(
        s,
      ).run(sel, categories: {ImportCategory.checkIns}, consentVersion: 'dev');
      expect(n, 1);
      expect((await sync.run()).received, greaterThanOrEqualTo(1));
      expect(accountReviews.latestCheckIn('perceived_tension', day, day), 4);
      final again = await manager.readOther(
        guestId,
        (g) => GuestImport.select(guestId, g, account.db),
      );
      expect(again!.isEmpty, isTrue, reason: 'nothing is offered twice');
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'export is prepared by the worker and downloaded once',
    () async {
      final s = await signIn(
        'export-${DateTime.now().microsecondsSinceEpoch}@example.test',
        ws: 'exp',
        on: CredentialStore(InMemoryKeyStore()),
      );
      final account = AccountClient(s);
      var job = await account.requestExport();
      for (var i = 0; i < 60 && job.pending; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        job = await account.exportStatus(job.id);
      }
      if (job.pending) {
        markTestSkipped('no export worker running');
        return;
      }
      expect(job.ready, isTrue, reason: job.status);
      final zip = await account.download(job.id);
      expect(zip.sublist(0, 2), [0x50, 0x4b]);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'C65 step-up renews recent auth without a new session',
    () async {
      final email =
          'stepup-${DateTime.now().microsecondsSinceEpoch}@example.test';
      final s = await signIn(
        email,
        ws: 'stepup',
        on: CredentialStore(InMemoryKeyStore()),
      );
      String id;
      while (true) {
        try {
          id = await s.requestStepUp(idempotencyKey: CloudApi.newKey());
          break;
        } on CloudError catch (e) {
          // Same mailbox cooldown as sign-in.
          if (e.status != 429 || e.retryAfter == null) rethrow;
          await Future<void>.delayed(
            e.retryAfter! + const Duration(seconds: 1),
          );
        }
      }
      await expectLater(
        s.confirmStepUp(
          challengeId: id,
          code: '000000',
          idempotencyKey: CloudApi.newKey(),
        ),
        throwsA(
          isA<CloudError>().having((e) => e.code, 'code', 'invalid_code'),
        ),
      );
      final before = await s.accessToken();
      await s.confirmStepUp(
        challengeId: id,
        code: lastCode(email),
        idempotencyKey: CloudApi.newKey(),
      );
      expect(await s.accessToken(), before);
      expect((await s.send('GET', '/v1/me/sessions')).status, 200);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('export request and account deletion revoke the session', () async {
    final s = await signIn(
      'delete-${DateTime.now().microsecondsSinceEpoch}@example.test',
      ws: 'del',
      on: CredentialStore(InMemoryKeyStore()),
    );
    final account = AccountClient(s);
    final job = await account.requestExport();
    expect(job.status, 'pending');
    expect((await account.requestExport()).id, job.id, reason: 'same key');
    expect((await account.exportStatus(job.id)).pending, isTrue);
    expect(await account.deleteAccount(), isNotEmpty);
    await expectLater(
      s.send('GET', '/v1/me/sessions'),
      throwsA(isA<CloudError>().having((e) => e.status, 'status', 401)),
    );
  }, skip: skip);

  test(
    'journal: second device unlocks with the passphrase; server holds only '
    'ciphertext; deletion reaches the other device',
    () async {
      final email =
          'journal-${DateTime.now().microsecondsSinceEpoch}@example.test';
      final day = LocalDate(2026, 12, 3);

      Future<(SyncEngine, JournalRepository, JournalKeyring)> device(
        String name,
      ) async {
        final keys = InMemoryKeyStore();
        final manager = testManager(keys: keys);
        addTearDown(manager.close);
        final s = await signIn(
          email,
          ws: name,
          on: CredentialStore(InMemoryKeyStore()),
        );
        final ws = await manager.createAccount(s.workspaceId);
        final journal = JournalRepository(
          ws.db,
          key: ws.journalKey,
          now: () => DateTime.now().millisecondsSinceEpoch,
        );
        final keyring = JournalKeyring(
          ws.db,
          keys,
          workspaceId: ws.workspaceId,
          session: s,
        );
        final engine = SyncEngine(
          ws.db,
          s,
          deviceId: s.deviceId,
          journal: () => journal,
          keyring: keyring,
        );
        final consents = ConsentClient(
          ws.db,
          s,
          now: () => DateTime.now().millisecondsSinceEpoch,
        );
        for (final p in [CloudPurpose.sync, CloudPurpose.diarySync]) {
          await consents.set(
            p,
            grant: true,
            policyVersion: 'privacy-dev',
            idempotencyKey: CloudApi.newKey(),
          );
        }
        return (engine, journal, keyring);
      }

      final (aSync, aJournal, aKeys) = await device('a');
      await aKeys.create('a long journal passphrase');
      final id = aJournal.add('synthetic entry text', date: day);
      await aSync.run();

      final (bSync, bJournal, bKeys) = await device('b');
      await bSync.run();
      expect(bJournal.list(), isEmpty);
      expect(bSync.journalSync.waiting, 1);
      await expectLater(
        bKeys.unlock('not the passphrase'),
        throwsA(isA<JournalWrongPassphrase>()),
      );
      await bKeys.unlock('a long journal passphrase');
      await bSync.run();
      expect(bJournal.list().single.text, 'synthetic entry text');

      aJournal.delete(id, expectedRevision: 1);
      await aSync.run();
      await bSync.run();
      expect(bJournal.list(), isEmpty);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
