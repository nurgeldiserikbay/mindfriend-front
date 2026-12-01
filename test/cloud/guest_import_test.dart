import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/cloud/cloud_auth.dart';
import 'package:mindfriend/cloud/credentials.dart';
import 'package:mindfriend/cloud/guest_import.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/program_repository.dart';
import 'package:mindfriend/data/review_repository.dart';
import 'package:mindfriend/data/workspace/key_store.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/fixtures.dart';
import '../data/db_test_utils.dart';
import 'fake_cloud.dart';

const _zone = 'Asia/Almaty';

ReviewRepository _reviews(Database db) => ReviewRepository(
  db,
  programs: ProgramRepository(
    db,
    catalog: loadCatalog(),
    now: () => 0,
    publicBuild: false,
  )..installCatalog(),
  now: () => 0,
);

void main() {
  setUp(() => location(_zone));

  test('selection reads another workspace and skips what the account has', () async {
    final keys = InMemoryKeyStore();
    final manager = testManager(keys: keys);
    addTearDown(manager.close);
    final guest = await manager.createGuest();
    final guestId = guest.workspaceId;
    final g = _reviews(guest.db);
    for (var d = 1; d <= 3; d++) {
      g.recordCheckIn(
        'perceived_tension',
        d,
        date: LocalDate(2026, 11, d),
        timezone: _zone,
      );
    }
    final firstId = guest.db
        .select('SELECT id FROM check_in ORDER BY id')
        .first['id'];
    final account = await manager.createAccount('acc');
    // One entry already arrived in the account (an earlier attempt).
    final guestRow = await manager.readOther(
      guestId,
      (db) => db.select('SELECT * FROM check_in WHERE id = ?', [firstId]).first,
    );
    account.db.execute(
      'INSERT INTO check_in(${guestRow!.keys.join(',')}) VALUES (${List.filled(guestRow.length, '?').join(',')})',
      guestRow.values.toList(),
    );

    final sel = await manager.readOther(
      guestId,
      (db) => GuestImport.select(guestId, db, account.db),
    );
    expect(
      manager.current!.workspaceId,
      account.workspaceId,
      reason: 'reading the guest does not switch workspaces',
    );
    expect(sel!.count(ImportCategory.checkIns), 2);
    expect(sel.count(ImportCategory.observations), 0);
    final r = sel.records[ImportCategory.checkIns]!.first;
    expect(r['category'], 'checkIns');
    expect((r['payload']! as Map).keys, {
      'date',
      'measure',
      'value',
      'timezone',
    });
  });

  test('records go in chunks, each previewed then committed', () async {
    final previews = <Map<String, Object?>>[];
    final commits = <Map<String, Object?>>[];
    final cloud = FakeCloud({
      'POST /v1/auth/refresh': (_) => json(200, tokens()),
      'POST /v1/me/import/preview': (c) {
        previews.add(c.body!);
        expect(c.headers['idempotency-key'], isNotEmpty);
        return json(200, {
          'data': {
            'previewId':
                '00000000-0000-4000-8000-00000000000${previews.length}',
            'expiresAt': '2026-12-01T05:15:00Z',
            'conflictingEnrollment': false,
            'selectionHash': '${previews.length}' * 64,
          },
        });
      },
      'POST /v1/me/import/commit': (c) {
        commits.add(c.body!);
        return json(200, {
          'data': {'ok': true},
        });
      },
    });
    final keys = InMemoryKeyStore();
    final store = CredentialStore(keys);
    await store.write(
      'ws',
      CloudCredentials(
        accountId: 'acc',
        sessionId: 's',
        refreshToken: 'r' * 40,
        absoluteExpiresAt: DateTime.utc(2030),
      ),
    );
    final session = CloudSession(
      api: cloud.api,
      store: store,
      workspaceId: 'ws',
      deviceId: '00000000-0000-4000-8000-0000000000d1',
    );
    Map<String, Object?> rec(String c, int i) => {
      'category': c,
      'localId': '00000000-0000-4000-8000-00000000010$i',
      'payload': <String, Object?>{},
    };
    final sel = GuestImportSelection('00000000-0000-4000-8000-0000000000e1', {
      ImportCategory.checkIns: [for (var i = 0; i < 3; i++) rec('checkIns', i)],
      ImportCategory.observations: [rec('observations', 9)],
    });
    final n = await GuestImport(session, chunk: 2).run(
      sel,
      categories: {ImportCategory.checkIns},
      consentVersion: 'privacy-1',
    );
    expect(n, 3, reason: 'only the chosen category');
    expect(previews.map((p) => (p['records']! as List).length), [2, 1]);
    expect(previews.first['categories'], ['checkIns']);
    expect(previews.first['consentVersion'], 'privacy-1');
    expect(commits.map((c) => c['selectionHash']), ['1' * 64, '2' * 64]);
    expect(commits.every((c) => c['decision'] == 'noConflict'), isTrue);
  });
}
