import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/cloud/cloud_auth.dart';
import 'package:mindfriend/cloud/credentials.dart';
import 'package:mindfriend/cloud/sync_engine.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/program_repository.dart';
import 'package:mindfriend/data/review_repository.dart';
import 'package:mindfriend/data/workspace/key_store.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/fixtures.dart';
import '../data/db_test_utils.dart';
import 'fake_cloud.dart';

const _zone = 'Asia/Almaty';
final _day = LocalDate(2026, 11, 30);
const _device = '00000000-0000-4000-8000-0000000000d1';

/// Server stand-in that applies uploads with incrementing revisions and
/// serves a scripted feed.
class _Server {
  int revision = 0;
  String cursor = 'c0';
  final feed = <Map<String, Object?>>[];
  final statusFor = <String, String>{};
  bool reset = false;
  final snapshotPages = <List<Map<String, Object?>>>[];
  final bodies = <Map<String, Object?>>[];

  late final FakeCloud cloud = FakeCloud({
    'POST /v1/auth/refresh': (_) => json(200, tokens()),
    'POST /v1/consents': (c) => json(200, {
      'data': {'id': 'k', 'revision': ++revision},
    }),
    'POST /v1/sync': (c) {
      bodies.add(c.body!);
      if (reset) {
        reset = false;
        return json(200, {
          'data': {
            'cursor': 'reset',
            'hasMore': false,
            'resetRequired': true,
            'results': [],
            'changes': [],
          },
        });
      }
      final results = [
        for (final ch
            in (c.body!['changes']! as List).cast<Map<String, Object?>>())
          {
            'operationId': ch['operationId'],
            'status': statusFor[ch['entityId']] ?? 'applied',
            'revision': (statusFor[ch['entityId']] ?? 'applied') == 'applied'
                ? ++revision
                : null,
          },
      ];
      final changes = [...feed];
      feed.clear();
      cursor = 'c${int.parse(cursor.substring(1)) + 1}';
      return json(200, {
        'data': {
          'cursor': cursor,
          'hasMore': false,
          'resetRequired': false,
          'results': results,
          'changes': changes,
        },
      });
    },
    'POST /v1/sync/snapshot': (c) {
      final page = snapshotPages.removeAt(0);
      return json(200, {
        'data': {
          'snapshotId': 's',
          'nextPageToken': snapshotPages.isEmpty ? null : 'next',
          'cursor': 'snap',
          'changes': page,
          'expiresAt': '2026-12-02T00:00:00Z',
          'consentRevision': 1,
        },
      });
    },
  });

  List<Map<String, Object?>> lastChanges() =>
      (bodies.last['changes']! as List).cast<Map<String, Object?>>();
}

Map<String, Object?> _remoteCheckIn(
  String id,
  int revision, {
  int value = 3,
  String date = '2026-11-30',
  bool tombstone = false,
}) => {
  'entityId': id,
  'kind': 'checkIn',
  'revision': revision,
  'tombstone': tombstone,
  'payload': tombstone
      ? null
      : {
          'date': date,
          'measure': 'perceived_tension',
          'value': value,
          'timezone': _zone,
        },
};

void main() {
  late WorkspaceManager manager;
  late Database db;
  late ReviewRepository reviews;
  late _Server server;
  late CloudSession session;
  late SyncEngine engine;
  late ConsentClient consents;

  setUp(() async {
    location(_zone);
    final keys = InMemoryKeyStore();
    manager = testManager(keys: keys);
    final ws = await manager.createAccount('acc');
    db = ws.db;
    final programs = ProgramRepository(
      db,
      catalog: loadCatalog(),
      now: () => 0,
      publicBuild: false,
    )..installCatalog();
    reviews = ReviewRepository(db, programs: programs, now: () => 0);
    server = _Server();
    final store = CredentialStore(keys);
    await store.write(
      ws.workspaceId,
      CloudCredentials(
        accountId: 'acc',
        sessionId: 's',
        refreshToken: 'r' * 40,
        absoluteExpiresAt: DateTime.utc(2030),
      ),
    );
    session = CloudSession(
      api: server.cloud.api,
      store: store,
      workspaceId: ws.workspaceId,
      deviceId: _device,
    );
    engine = SyncEngine(db, session, deviceId: _device);
    consents = ConsentClient(db, session, now: () => 0);
  });
  tearDown(() => manager.close());

  void checkIn(int value, {LocalDate? date}) => reviews.recordCheckIn(
    'perceived_tension',
    value,
    date: date ?? _day,
    timezone: _zone,
  );

  Future<void> grant({bool includeExisting = false}) => consents.set(
    CloudPurpose.sync,
    grant: true,
    policyVersion: 'p1',
    idempotencyKey: 'k-${DateTime.now().microsecondsSinceEpoch}',
    includeExisting: includeExisting,
  );

  test('SYNC-13 nothing is sent without the sync consent', () async {
    checkIn(2);
    final r = await engine.run();
    expect(r.sent, 0);
    expect(server.cloud.to('/v1/sync'), isEmpty);
  });

  test('grant without existing: only later entries are uploaded', () async {
    checkIn(2, date: LocalDate(2026, 11, 29));
    expect(consents.pendingExisting(), 1);
    await grant();
    expect(server.cloud.to('/v1/consents').single.body, {
      'purpose': 'sync',
      'version': 'p1',
      'decision': 'grant',
    });
    checkIn(3);
    await engine.run();
    final sent = server.lastChanges();
    expect(sent, hasLength(1));
    expect(sent.single['kind'], 'checkIn');
    expect(sent.single['baseRevision'], 0);
    expect(sent.single['payload'], {
      'date': '2026-11-30',
      'measure': 'perceived_tension',
      'value': 3,
      'timezone': _zone,
    });
  });

  test('upload, then an edit goes on top of the server revision', () async {
    checkIn(2);
    reviews.recordObservation(
      'screen_minutes',
      90,
      date: _day,
      timezone: _zone,
    );
    await grant(includeExisting: true);
    final first = await engine.run();
    expect(first.sent, 2);
    expect(db.select('SELECT * FROM outbox'), isEmpty);
    final obs = server.lastChanges().firstWhere(
      (c) => c['kind'] == 'observation',
    );
    expect(obs['payload'], {
      'metric': 'screen_minutes',
      'date': '2026-11-30',
      'source': 'manual',
      'coverageState': 'full',
      'value': 90.0,
      'scopeHash': 'manual:screen_minutes',
      'timezone': _zone,
    });

    await engine.run();
    expect(server.lastChanges(), isEmpty, reason: 'nothing changed');

    final serverRev = db
        .select(
          "SELECT server_revision FROM sync_shadow WHERE entity = 'check_in'",
        )
        .single['server_revision'];
    checkIn(4);
    await engine.run();
    expect(server.lastChanges().single['baseRevision'], serverRev);
  });

  test('remote changes: create, older revision ignored, tombstone', () async {
    await grant();
    server.feed.add(_remoteCheckIn('r-1', 5, value: 1));
    await engine.run();
    expect(reviews.latestCheckIn('perceived_tension', _day, _day), 1);
    expect(db.select('SELECT * FROM outbox'), isEmpty, reason: 'not echoed');

    server.feed.add(_remoteCheckIn('r-1', 4, value: 0));
    await engine.run();
    expect(reviews.latestCheckIn('perceived_tension', _day, _day), 1);

    server.feed.add(_remoteCheckIn('r-1', 6, tombstone: true));
    await engine.run();
    expect(reviews.latestCheckIn('perceived_tension', _day, _day), isNull);
    expect(db.select('SELECT * FROM sync_shadow'), isEmpty);
  });

  test(
    'another device\'s entry with the same day replaces a synced one',
    () async {
      checkIn(2);
      await grant(includeExisting: true);
      await engine.run();
      server.feed.add(_remoteCheckIn('other-device', 50, value: 4));
      await engine.run();
      final rows = db.select('SELECT id, value FROM check_in');
      expect(rows.single['id'], 'other-device');
      expect(rows.single['value'], 4);
    },
  );

  test('SYNC-08 conflict keeps local data; user chooses', () async {
    checkIn(2);
    await grant(includeExisting: true);
    final id = db.select('SELECT id FROM check_in').single['id'] as String;
    server.statusFor[id] = 'conflict';
    server.feed.add(_remoteCheckIn(id, 9, value: 0));
    await engine.run();
    expect(reviews.latestCheckIn('perceived_tension', _day, _day), 2);
    final c = engine.conflicts().single;
    expect(c.local['value'], 2);
    expect(c.remote!['value'], 0);

    // Keep mine: re-sent on top of server revision 9.
    server.statusFor.remove(id);
    engine.keepMine(c.operationId);
    await engine.run();
    final resent = server.lastChanges().single;
    expect(resent['baseRevision'], 9);
    expect((resent['payload']! as Map)['value'], 2);
    expect(engine.conflicts(), isEmpty);
  });

  test('use cloud version replaces the local edit', () async {
    checkIn(2);
    await grant(includeExisting: true);
    final id = db.select('SELECT id FROM check_in').single['id'] as String;
    server.statusFor[id] = 'conflict';
    server.feed.add(_remoteCheckIn(id, 9, value: 0));
    await engine.run();
    engine.useCloud(engine.conflicts().single.operationId);
    expect(reviews.latestCheckIn('perceived_tension', _day, _day), 0);
    expect(engine.conflicts(), isEmpty);
    server.statusFor.remove(id);
    await engine.run();
    expect(server.lastChanges(), isEmpty, reason: 'cloud version not echoed');
  });

  test('L08 revoking the consent drops queued uploads', () async {
    await grant();
    checkIn(2);
    engine.collect();
    expect(db.select('SELECT * FROM outbox'), hasLength(1));
    await consents.set(
      CloudPurpose.sync,
      grant: false,
      policyVersion: 'p1',
      idempotencyKey: 'rev',
    );
    expect(db.select('SELECT * FROM outbox'), isEmpty);
    expect(reviews.latestCheckIn('perceived_tension', _day, _day), 2);
    expect((await engine.run()).sent, 0);
  });

  test('SYNC-06 lost response: retried with the same operation ids', () async {
    checkIn(2);
    await grant(includeExisting: true);
    server.cloud.routes['POST /v1/sync'] = (_) => error(503, 'unavailable');
    await expectLater(engine.run(), throwsA(isA<Object>()));
    final firstOp =
        (server.cloud.to('/v1/sync').last.body!['changes']! as List).single
            as Map;
    expect(db.select('SELECT status FROM outbox').single['status'], 'pending');
    // The server is back: same operation id, then acknowledged.
    final s2 = _Server();
    server.cloud.routes['POST /v1/sync'] = s2.cloud.routes['POST /v1/sync']!;
    await engine.run();
    expect(s2.lastChanges().single['operationId'], firstOp['operationId']);
    expect(db.select('SELECT * FROM outbox'), isEmpty);
  });

  test(
    'SYNC-12 reset: snapshot replaces synced data, keeps local edits',
    () async {
      checkIn(2, date: LocalDate(2026, 11, 28));
      await grant(includeExisting: true);
      await engine.run();
      // A later local edit not yet sent.
      checkIn(1, date: LocalDate(2026, 11, 29));
      server.reset = true;
      server.snapshotPages
        ..add([_remoteCheckIn('srv-a', 3, value: 4, date: '2026-11-27')])
        ..add([_remoteCheckIn('srv-b', 4, value: 0, date: '2026-11-26')]);
      final r = await engine.run();
      expect(r.reset, isTrue);
      final dates = {
        for (final row in db.select('SELECT local_date, value FROM check_in'))
          row['local_date']: row['value'],
      };
      // 28th was synced but is gone on the server; 29th is a local edit.
      expect(dates, {'2026-11-27': 4, '2026-11-26': 0, '2026-11-29': 1});
      expect(
        db.select('SELECT cursor FROM sync_state').single['cursor'],
        isNot('reset'),
      );
      expect(
        server.lastChanges().single['payload'],
        containsPair('date', '2026-11-29'),
      );
    },
  );

  test('consent_revoked result clears the queue', () async {
    checkIn(2);
    await grant(includeExisting: true);
    final id = db.select('SELECT id FROM check_in').single['id'] as String;
    server.statusFor[id] = 'consent_revoked';
    await engine.run();
    expect(db.select('SELECT * FROM outbox'), isEmpty);
  });
}
