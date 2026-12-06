import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../core/catalog/signed_release.dart';
import '../core/time/local_date.dart';
import 'db/tx.dart';
import 'task_repository.dart';

class CatalogApplied {
  const CatalogApplied({
    required this.sequence,
    required this.revokedPackages,
    required this.cancelledTasks,
  });

  final int sequence;
  final int revokedPackages;
  final int cancelledTasks;
}

/// Applies a verified signed release to the local workspace (ADR-14):
/// newer sequence only, revocations are permanent, and planned tasks of
/// affected programs from today on are cancelled on discovery (ENG-14,
/// UX18). A content key revoked by an accepted release never signs again
/// (INF07). Remote content is not installed yet: packages carry verified
/// card bodies (C60), but installing them waits for pinned production keys,
/// so packages stay the bundled ones.
class CatalogRepository {
  CatalogRepository(this._db, {required this.now, Uuid? uuid})
    : _uuid = uuid ?? const Uuid();

  final Database _db;
  final int Function() now;
  final Uuid _uuid;

  int? get lastSequence {
    final r = _db.select(
      'SELECT sequence FROM catalog_state WHERE singleton = 1',
    );
    return r.isEmpty ? null : r.first['sequence'] as int;
  }

  Set<String> get revokedKeyIds => {
    for (final r in _db.select('SELECT key_id FROM catalog_revoked_key'))
      r['key_id'] as String,
  };

  CatalogApplied apply(CatalogRelease release, {required LocalDate today}) {
    if (release.expiresAt.millisecondsSinceEpoch <= now()) {
      throw const ReleaseRejected('expired_release');
    }
    return _db.transaction(() {
      if (revokedKeyIds.contains(release.keyId)) {
        throw const ReleaseRejected('revoked_key');
      }
      final last = lastSequence;
      if (last != null && release.sequence <= last) {
        throw const ReleaseRejected('stale_sequence');
      }
      var revoked = 0;
      var cancelled = 0;
      final tasks = TaskRepository(_db, now: now);
      for (final r in release.revocations) {
        final rows = _db.select(
          'SELECT program_id, version, locale FROM content_package '
          'WHERE program_id = ? AND locale = ? AND (version = ? OR hash = ?) AND revoked = 0',
          [r.programId, r.locale, '${r.version}', r.contentHash],
        );
        for (final p in rows) {
          _db.execute(
            'UPDATE content_package SET revoked = 1 WHERE program_id = ? AND version = ? AND locale = ?',
            [p['program_id'], p['version'], p['locale']],
          );
          revoked++;
          final enrollments = _db.select(
            'SELECT id FROM enrollment WHERE program_id = ? AND version = ? AND locale = ? '
            "AND state NOT IN ('stopped', 'completed')",
            [p['program_id'], p['version'], p['locale']],
          );
          for (final e in enrollments) {
            cancelled += tasks.cancelUpcoming(
              e['id'] as String,
              today,
              'content_revoked',
              _uuid.v4,
            );
          }
        }
      }
      for (final k in release.revokedKeyIds) {
        _db.execute(
          'INSERT INTO catalog_revoked_key(key_id, revoked_by_sequence, recorded_at) '
          'VALUES (?, ?, ?) ON CONFLICT(key_id) DO NOTHING',
          [k, release.sequence, now()],
        );
      }
      _db.execute(
        'INSERT INTO catalog_state(singleton, sequence, key_id, issued_at, expires_at, applied_at) '
        'VALUES (1, ?, ?, ?, ?, ?) ON CONFLICT(singleton) DO UPDATE SET '
        'sequence = excluded.sequence, key_id = excluded.key_id, issued_at = excluded.issued_at, '
        'expires_at = excluded.expires_at, applied_at = excluded.applied_at',
        [
          release.sequence,
          release.keyId,
          release.issuedAt.millisecondsSinceEpoch,
          release.expiresAt.millisecondsSinceEpoch,
          now(),
        ],
      );
      return CatalogApplied(
        sequence: release.sequence,
        revokedPackages: revoked,
        cancelledTasks: cancelled,
      );
    });
  }
}
