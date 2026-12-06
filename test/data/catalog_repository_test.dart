import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/catalog/signed_release.dart';
import 'package:mindfriend/core/engine/scheduler.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/catalog_repository.dart';
import 'package:mindfriend/data/program_repository.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';

import '../core/catalog_signing.dart';
import '../core/fixtures.dart';
import 'db_test_utils.dart';

final _today = LocalDate(2025, 12, 1);
const _zone = 'Asia/Almaty';
const _clock = 1764590400000; // 2025-12-01T12:00:00Z

void main() {
  late WorkspaceManager manager;
  late ProgramRepository programs;
  late CatalogRepository catalog;
  late TestSigner signer;
  late CatalogVerifier verifier;

  setUpAll(() async {
    signer = await TestSigner.create();
    verifier = CatalogVerifier({'k-1': signer.spki});
  });

  setUp(() async {
    location(_zone);
    manager = testManager();
    final ws = await manager.createGuest();
    programs = ProgramRepository(
      ws.db,
      catalog: loadCatalog(),
      now: () => _clock,
      publicBuild: false,
    );
    programs.installCatalog();
    catalog = CatalogRepository(ws.db, now: () => _clock);
  });
  tearDown(() => manager.close());

  Future<CatalogRelease> release(
    int seq, {
    List<Map<String, Object?>> revocations = const [],
    DateTime? expiresAt,
  }) async => verifier.verify(
    await signer.sign(
      releaseDoc(seq, revocations: revocations, expiresAt: expiresAt),
    ),
  );

  Map<String, Object?> revoke(String programId) {
    final row = manager.current!.db.select(
      'SELECT version, hash FROM content_package WHERE program_id = ?',
      [programId],
    ).first;
    return {
      'programId': programId,
      'locale': 'ru',
      'version': 1,
      'contentHash': row['hash'],
      'revokedAt': '2025-12-01T10:00:00.000Z',
    };
  }

  test(
    'ENG-14 revocation stops the program: planned tasks cancelled, no new ones',
    () async {
      final e = programs.enroll(
        programId: 'P02',
        withBaseline: false,
        today: _today,
        timezone: _zone,
      );
      programs.generateToday(today: _today);
      expect(programs.occurrencesOn(_today), hasLength(1));
      expect(programs.contentUsable(e.id), isTrue);

      final applied = catalog.apply(
        await release(1, revocations: [revoke('P02')]),
        today: _today,
      );
      expect(applied.revokedPackages, 1);
      expect(applied.cancelledTasks, 1);
      expect(programs.contentUsable(e.id), isFalse);
      expect(programs.occurrencesOn(_today).single.status, 'cancelled');
      final next = programs.generateToday(today: LocalDate(2025, 12, 2));
      expect(
        next,
        isA<NoNewTask>().having(
          (n) => n.reason,
          'reason',
          NoTaskReason.contentUnavailable,
        ),
      );
      // Other programs are untouched.
      final other = manager.current!.db.select(
        "SELECT count(*) n FROM content_package WHERE revoked = 1 AND program_id <> 'P02'",
      );
      expect(other.single['n'], 0);
    },
  );

  test('rollback protection and expiry', () async {
    catalog.apply(await release(5), today: _today);
    expect(catalog.lastSequence, 5);
    for (final seq in [5, 4]) {
      final r = await release(seq);
      expect(
        () => catalog.apply(r, today: _today),
        throwsA(
          isA<ReleaseRejected>().having(
            (e) => e.code,
            'code',
            'stale_sequence',
          ),
        ),
      );
    }
    final expired = await verifier.verify(
      await signer.sign(
        releaseDoc(
          6,
          issuedAt: DateTime.utc(2025, 11, 1),
          expiresAt: DateTime.utc(2025, 11, 30),
        ),
      ),
    );
    expect(
      () => catalog.apply(expired, today: _today),
      throwsA(
        isA<ReleaseRejected>().having((e) => e.code, 'code', 'expired_release'),
      ),
    );
    expect(catalog.lastSequence, 5);
  });

  test(
    'revocation is permanent: a later release without it does not restore',
    () async {
      catalog.apply(
        await release(1, revocations: [revoke('P02')]),
        today: _today,
      );
      catalog.apply(await release(2), today: _today);
      final row = manager.current!.db.select(
        "SELECT revoked FROM content_package WHERE program_id = 'P02'",
      );
      expect(row.single['revoked'], 1);
    },
  );

  test(
    'INF07 a key revoked by an accepted release never signs again',
    () async {
      final second = await TestSigner.create();
      final both = CatalogVerifier({'k-1': signer.spki, 'k-2': second.spki});
      final byK2 = await both.verify(
        await second.sign(
          releaseDoc(3, keyId: 'k-2', revokedKeyIds: ['k-1']),
          keyId: 'k-2',
        ),
      );
      expect(byK2.revokedKeyIds, ['k-1']);
      catalog.apply(byK2, today: _today);
      expect(catalog.revokedKeyIds, {'k-1'});
      // Even a higher sequence signed with the revoked key is refused.
      final byK1 = await both.verify(await signer.sign(releaseDoc(9)));
      expect(
        () => catalog.apply(byK1, today: _today),
        throwsA(
          isA<ReleaseRejected>().having((e) => e.code, 'code', 'revoked_key'),
        ),
      );
      expect(catalog.lastSequence, 3);
      // A later release that no longer lists the key does not un-revoke it.
      catalog.apply(
        await both.verify(
          await second.sign(releaseDoc(4, keyId: 'k-2'), keyId: 'k-2'),
        ),
        today: _today,
      );
      expect(catalog.revokedKeyIds, {'k-1'});
    },
  );
}
