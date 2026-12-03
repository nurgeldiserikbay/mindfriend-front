import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../data/db/tx.dart';
import 'cloud_api.dart';
import '../data/journal/journal_repository.dart';
import 'cloud_auth.dart';
import 'journal_key.dart';
import 'journal_sync.dart';
import 'program_sync.dart';

/// Cloud purposes the user grants separately (doc 16, 27).
abstract final class CloudPurpose {
  static const sync = 'sync';
  static const diarySync = 'diary_sync';
}

/// Local entity name ↔ SyncChange kind (doc 46). Journal entries travel
/// end-to-end encrypted through [JournalSync] (ADR-29).
const _kinds = {'observation': 'observation', 'check_in': 'checkIn'};
const _entities = {'observation': 'observation', 'checkIn': 'check_in'};

class SyncSummary {
  const SyncSummary({
    required this.sent,
    required this.received,
    required this.conflicts,
    required this.reset,
  });

  final int sent;
  final int received;
  final int conflicts;
  final bool reset;
}

/// An outbox entry the server did not accept; local data is kept until the
/// user chooses (SYNC-08/10: no silent overwrite).
class SyncConflict {
  const SyncConflict({
    required this.operationId,
    required this.entity,
    required this.entityId,
    required this.local,
    required this.remote,
  });

  final String operationId;
  final String entity;
  final String entityId;
  final Map<String, Object?> local;

  /// Last server version, null if the server has none (rejected as invalid).
  final Map<String, Object?>? remote;
}

/// Consent changes go through the dedicated endpoint and are recorded
/// locally only after the server acknowledged them (doc 46).
class ConsentClient {
  ConsentClient(this._db, this._session, {required this.now});

  final Database _db;
  final CloudSession _session;
  final int Function() now;

  bool granted(String purpose) {
    final r = _db.select(
      'SELECT granted FROM consent WHERE purpose = ? ORDER BY revision DESC LIMIT 1',
      [purpose],
    );
    return r.isNotEmpty && r.first['granted'] == 1;
  }

  /// [includeExisting] false: entries recorded before the grant are not
  /// uploaded (doc 28: no retroactive upload without explicit selection).
  Future<void> set(
    String purpose, {
    required bool grant,
    required String policyVersion,
    required String idempotencyKey,
    bool includeExisting = false,
  }) async {
    final r = await _session.send(
      'POST',
      '/v1/consents',
      body: {
        'purpose': purpose,
        'version': policyVersion,
        'decision': grant ? 'grant' : 'revoke',
      },
      idempotencyKey: idempotencyKey,
    );
    final revision = (r.map['revision']! as num).toInt();
    _db.transaction(() {
      _db.execute(
        'INSERT OR REPLACE INTO consent(purpose, revision, granted, policy_version, recorded_at) '
        'VALUES (?, ?, ?, ?, ?)',
        [purpose, revision, grant ? 1 : 0, policyVersion, now()],
      );
      if (purpose == CloudPurpose.sync && !grant) {
        // L08/SYNC-03: revocation removes queued uploads; local data stays.
        _db.execute("DELETE FROM outbox WHERE purpose = 'sync'");
      }
      if (purpose == CloudPurpose.sync && grant && !includeExisting) {
        SyncEngine._baseline(_db);
        ProgramSync.baseline(_db);
      }
      if (purpose == CloudPurpose.diarySync && !grant) {
        JournalSync.dropQueued(_db);
      }
      if (purpose == CloudPurpose.diarySync && grant && !includeExisting) {
        JournalSync.baseline(_db);
      }
    });
  }

  /// Journal entries a diary_sync grant with "include existing" would
  /// upload.
  int pendingJournal() => JournalSync.pendingExisting(_db);

  /// Entries that a grant with [includeExisting] would upload.
  int pendingExisting() {
    var n = 0;
    for (final entity in _kinds.keys) {
      n +=
          _db.select(
                'SELECT count(*) n FROM $entity e WHERE NOT EXISTS '
                '(SELECT 1 FROM sync_shadow s WHERE s.entity = ? AND s.id = e.id)',
                [entity],
              ).first['n']
              as int;
    }
    return n;
  }
}

/// Two-way sync of an account workspace (doc 46). Local edits are found by
/// revision against [sync_shadow], queued in the outbox with a stable
/// operation id, sent in batches; server changes are applied in the same
/// transaction as the results and the cursor (SYNC-06).
class SyncEngine {
  SyncEngine(
    this._db,
    this._session, {
    required this.deviceId,
    Uuid? uuid,
    this.batch = 100,
    RemoteHold? onRemoteHold,
    JournalRepository? Function()? journal,
    JournalKeyring? keyring,
  }) : _uuid = uuid ?? const Uuid() {
    journalSync = JournalSync(
      _db,
      journal: journal ?? () => null,
      keyring: keyring,
      uuid: _uuid,
    );
    _program = ProgramSync(
      _db,
      _session,
      uuid: _uuid,
      onRemoteHold: onRemoteHold,
    );
  }

  final Database _db;
  final CloudSession _session;
  final String deviceId;
  final int batch;
  final Uuid _uuid;
  late final ProgramSync _program;

  /// End-to-end encrypted journal entries (ADR-29).
  late final JournalSync journalSync;

  bool get _granted {
    final r = _db.select(
      "SELECT granted FROM consent WHERE purpose = 'sync' ORDER BY revision DESC LIMIT 1",
    );
    return r.isNotEmpty && r.first['granted'] == 1;
  }

  /// Marks every current entry as already reconciled at server revision 0,
  /// so only later edits are uploaded.
  static void _baseline(Database db) {
    for (final entity in _kinds.keys) {
      db.execute(
        'INSERT INTO sync_shadow(entity, id, local_revision, server_revision, remote_payload) '
        'SELECT ?, id, revision, 0, NULL FROM $entity e WHERE NOT EXISTS '
        '(SELECT 1 FROM sync_shadow s WHERE s.entity = ? AND s.id = e.id)',
        [entity, entity],
      );
    }
  }

  /// Queues local edits not yet in the outbox.
  int collect() {
    var queued = 0;
    _db.transaction(() {
      for (final entity in _kinds.keys) {
        final rows = _db.select(
          'SELECT e.*, s.local_revision AS s_local, s.server_revision AS s_server '
          'FROM $entity e LEFT JOIN sync_shadow s ON s.entity = ? AND s.id = e.id '
          'WHERE (s.id IS NULL OR e.revision > s.local_revision) '
          "AND NOT EXISTS (SELECT 1 FROM outbox o WHERE o.entity = ? AND json_extract(o.payload, '\$.entityId') = e.id)",
          [entity, entity],
        );
        for (final r in rows) {
          _db.execute(
            'INSERT INTO outbox(operation_id, entity, base_revision, payload, purpose, status) '
            "VALUES (?, ?, ?, ?, 'sync', 'pending')",
            [
              _uuid.v4(),
              entity,
              (r['s_server'] as int?) ?? 0,
              jsonEncode({
                'entityId': r['id'],
                'localRevision': r['revision'],
                'payload': syncWire(entity, r),
              }),
            ],
          );
          queued++;
        }
      }
      queued += _program.collect();
      queued += journalSync.collect();
    });
    return queued;
  }

  /// One sync pass: send queued changes, pull the feed until caught up.
  /// Nothing happens without the sync consent (SYNC-13, L07).
  Future<SyncSummary> run() async {
    if (!_granted) {
      return const SyncSummary(
        sent: 0,
        received: 0,
        conflicts: 0,
        reset: false,
      );
    }
    await journalSync.prepare();
    collect();
    // Restart: an interrupted send is retried with the same operation id.
    _db.execute(
      "UPDATE outbox SET status = 'pending' WHERE status = 'sending'",
    );
    var sent = 0, received = 0;
    var reset = false;
    // Safety hold first: other devices learn it before anything else.
    await _program.dispatchHolds();
    for (var round = 0; round < 50; round++) {
      final pending = <Row>[];
      final changes = <Map<String, Object?>>[];
      final enrollmentsInBatch = <String>{};
      final tasksInBatch = <String>{};
      for (final r in _db.select(
        "SELECT * FROM outbox WHERE purpose = 'sync' AND status = 'pending' "
        'ORDER BY rowid',
      )) {
        if (pending.length >= batch) break;
        final entity = r['entity'] as String;
        final Map<String, Object?>? change;
        if (entity == JournalSync.entity) {
          change = journalSync.prepareChange(r, _payload(r));
        } else if (ProgramEntity.all.contains(entity)) {
          change = _program.prepare(
            r,
            _payload(r),
            enrollmentsInBatch: enrollmentsInBatch,
            tasksInBatch: tasksInBatch,
          );
        } else {
          change = {
            'operationId': r['operation_id'],
            'entityId': _payload(r)['entityId'],
            'baseRevision': r['base_revision'],
            'kind': _kinds[entity],
            'payload': _payload(r)['payload'],
          };
        }
        if (change == null) continue; // Waits for what it depends on.
        pending.add(r);
        changes.add(change);
      }
      final ids = [for (final r in pending) r['operation_id'] as String];
      if (ids.isNotEmpty) {
        _db.execute(
          "UPDATE outbox SET status = 'sending' WHERE operation_id IN (${_marks(ids.length)})",
          ids,
        );
      }
      final CloudResponse res;
      try {
        res = await _session.send(
          'POST',
          '/v1/sync',
          body: {'cursor': _cursor(), 'deviceId': deviceId, 'changes': changes},
          idempotencyKey: _uuid.v4(),
        );
      } on CloudError catch (e) {
        _db.execute(
          "UPDATE outbox SET status = 'pending' WHERE status = 'sending'",
        );
        if (e.code == 'consent_required') {
          _db.execute("DELETE FROM outbox WHERE purpose = 'sync'");
        }
        rethrow;
      }
      final data = res.map;
      if (data['resetRequired'] == true) {
        _db.execute(
          "UPDATE outbox SET status = 'pending' WHERE status = 'sending'",
        );
        received += await _snapshot();
        reset = true;
        continue;
      }
      final remote = (data['changes']! as List).cast<Map<String, Object?>>();
      _db.transaction(() {
        for (final r
            in (data['results']! as List).cast<Map<String, Object?>>()) {
          _result(r);
        }
        for (final c in remote) {
          _applyRemote(c);
        }
        _setCursor(data['cursor']! as String);
      });
      sent += pending.length;
      received += remote.length;
      final more = data['hasMore'] == true;
      final left = _db
          .select(
            "SELECT 1 FROM outbox WHERE purpose = 'sync' AND status = 'pending' LIMIT 1",
          )
          .isNotEmpty;
      // Nothing was sendable: the rest waits for a later pass.
      if (!more && (!left || pending.isEmpty)) break;
    }
    // Received journal entries whose task or key arrived in this pass.
    _db.transaction(journalSync.drainInbox);
    // Holds of enrollments the server learned about in this pass.
    await _program.dispatchHolds();
    _db.execute('UPDATE sync_state SET last_success = ?', [
      DateTime.now().toUtc().millisecondsSinceEpoch,
    ]);
    return SyncSummary(
      sent: sent,
      received: received,
      conflicts: conflicts().length,
      reset: reset,
    );
  }

  List<SyncConflict> conflicts() => [
    for (final r in _db.select(
      "SELECT o.*, s.remote_payload FROM outbox o LEFT JOIN sync_shadow s "
      "ON s.entity = o.entity AND s.id = json_extract(o.payload, '\$.entityId') "
      "WHERE o.status = 'conflict' ORDER BY o.rowid",
    ))
      SyncConflict(
        operationId: r['operation_id'] as String,
        entity: r['entity'] as String,
        entityId: _payload(r)['entityId'] as String,
        local: (_payload(r)['payload'] as Map).cast<String, Object?>(),
        remote: ProgramEntity.all.contains(r['entity'])
            ? _program.remoteFor(
                r['entity'] as String,
                _payload(r)['entityId'] as String,
              )
            : r['remote_payload'] == null
            ? null
            : (jsonDecode(r['remote_payload'] as String) as Map)
                  .cast<String, Object?>(),
      ),
  ];

  /// Send the local version again on top of the server's current one.
  void keepMine(String operationId) {
    _db.transaction(() {
      final r = _db.select('SELECT * FROM outbox WHERE operation_id = ?', [
        operationId,
      ]);
      if (r.isEmpty) return;
      if (r.first['entity'] == ProgramEntity.event) {
        // An event keeps its own id as operation id (C45).
        _db.execute(
          "UPDATE outbox SET status = 'pending' WHERE operation_id = ?",
          [operationId],
        );
        return;
      }
      final p = _payload(r.first);
      final shadow = _shadow(
        r.first['entity'] as String,
        p['entityId'] as String,
      );
      _db.execute('DELETE FROM outbox WHERE operation_id = ?', [operationId]);
      _db.execute(
        'INSERT INTO outbox(operation_id, entity, base_revision, payload, purpose, status) '
        "VALUES (?, ?, ?, ?, 'sync', 'pending')",
        [
          _uuid.v4(),
          r.first['entity'],
          shadow?['server_revision'] ?? 0,
          r.first['payload'],
        ],
      );
    });
  }

  /// Drop the local edit and take the server version.
  void useCloud(String operationId) {
    _db.transaction(() {
      final r = _db.select('SELECT * FROM outbox WHERE operation_id = ?', [
        operationId,
      ]);
      if (r.isEmpty) return;
      final entity = r.first['entity'] as String;
      if (ProgramEntity.all.contains(entity)) {
        _program.useCloud(r.first);
        return;
      }
      final id = _payload(r.first)['entityId'] as String;
      _db.execute('DELETE FROM outbox WHERE operation_id = ?', [operationId]);
      final shadow = _shadow(entity, id);
      final remote = shadow?['remote_payload'] as String?;
      if (remote == null) {
        // The server has no version: the local entry stays local only.
        _db.execute(
          'INSERT OR REPLACE INTO sync_shadow(entity, id, local_revision, server_revision, remote_payload) '
          'SELECT ?, id, revision, 0, NULL FROM $entity WHERE id = ?',
          [entity, id],
        );
        return;
      }
      _write(
        entity,
        id,
        (jsonDecode(remote) as Map).cast<String, Object?>(),
        shadow!['server_revision'] as int,
        force: true,
      );
    });
  }

  // ---- internals -------------------------------------------------------

  void _result(Map<String, Object?> r) {
    final opId = r['operationId']! as String;
    final row = _db.select('SELECT * FROM outbox WHERE operation_id = ?', [
      opId,
    ]);
    if (row.isEmpty) return;
    final entity = row.first['entity'] as String;
    if (entity == JournalSync.entity) {
      journalSync.result(row.first, r);
      return;
    }
    if (ProgramEntity.all.contains(entity)) {
      _program.result(row.first, r);
      return;
    }
    final p = _payload(row.first);
    final id = p['entityId'] as String;
    switch (r['status']) {
      case 'applied' || 'duplicate':
        final revision = (r['revision']! as num).toInt();
        _db.execute('DELETE FROM outbox WHERE operation_id = ?', [opId]);
        _db.execute(
          'INSERT INTO sync_shadow(entity, id, local_revision, server_revision, remote_payload) '
          'VALUES (?, ?, ?, ?, ?) ON CONFLICT(entity, id) DO UPDATE SET '
          'local_revision = max(local_revision, excluded.local_revision), '
          'server_revision = excluded.server_revision, remote_payload = excluded.remote_payload',
          [entity, id, p['localRevision'], revision, jsonEncode(p['payload'])],
        );
      case 'consent_revoked':
        _db.execute("DELETE FROM outbox WHERE purpose = 'sync'");
      default:
        // conflict or invalid: keep the local data, ask the user.
        _db.execute(
          "UPDATE outbox SET status = 'conflict' WHERE operation_id = ?",
          [opId],
        );
    }
  }

  /// Server change → local row, unless the user has an unsent or
  /// conflicting edit of the same entry (SYNC-12: never lose local edits).
  void _applyRemote(Map<String, Object?> c) {
    if (programRemote.containsKey(c['kind'])) {
      _program.applyRemote(c);
      return;
    }
    if (c['kind'] == 'journalEntry') {
      journalSync.applyRemote(c);
      return;
    }
    final entity = _entities[c['kind']];
    if (entity == null) return; // Kinds this client does not hold yet.
    final id = c['entityId']! as String;
    final revision = (c['revision']! as num).toInt();
    final shadow = _shadow(entity, id);
    if (shadow != null && (shadow['server_revision'] as int) > revision) {
      return; // SYNC-07: older revision ignored.
    }
    if (c['tombstone'] == true) {
      if (_hasLocalEdit(entity, id)) return;
      _db.execute('DELETE FROM $entity WHERE id = ?', [id]);
      _db.execute('DELETE FROM sync_shadow WHERE entity = ? AND id = ?', [
        entity,
        id,
      ]);
      return;
    }
    final payload = (c['payload']! as Map).cast<String, Object?>();
    _write(entity, id, payload, revision, force: false);
  }

  void _write(
    String entity,
    String id,
    Map<String, Object?> payload,
    int serverRevision, {
    required bool force,
  }) {
    final remoteJson = jsonEncode(payload);
    if (!force && _hasLocalEdit(entity, id)) {
      // Remember the server version for the conflict choice.
      _db.execute(
        'INSERT INTO sync_shadow(entity, id, local_revision, server_revision, remote_payload) '
        'VALUES (?, ?, 0, ?, ?) ON CONFLICT(entity, id) DO UPDATE SET '
        'server_revision = excluded.server_revision, remote_payload = excluded.remote_payload',
        [entity, id, serverRevision, remoteJson],
      );
      return;
    }
    // Same natural key under another id (another device created it first).
    final dup = _naturalDuplicate(entity, id, payload);
    if (dup != null) {
      if (!force && _hasLocalEdit(entity, dup)) return;
      _db.execute('DELETE FROM $entity WHERE id = ?', [dup]);
      _db.execute('DELETE FROM sync_shadow WHERE entity = ? AND id = ?', [
        entity,
        dup,
      ]);
      _db.execute(
        "DELETE FROM outbox WHERE entity = ? AND json_extract(payload, '\$.entityId') = ?",
        [entity, dup],
      );
    }
    final existing = _db.select('SELECT revision FROM $entity WHERE id = ?', [
      id,
    ]);
    final localRevision = existing.isEmpty
        ? 1
        : (existing.first['revision'] as int) + 1;
    switch (entity) {
      case 'observation':
        _db.execute(
          'INSERT OR REPLACE INTO observation(timezone, id, source, metric, scope_hash, local_date, coverage, value, revision) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            payload['timezone'],
            id,
            payload['source'],
            payload['metric'],
            payload['scopeHash'],
            payload['date'],
            payload['coverageState'],
            payload['value'],
            localRevision,
          ],
        );
      case 'check_in':
        _db.execute(
          'INSERT OR REPLACE INTO check_in(timezone, id, measure, value, local_date, revision) '
          'VALUES (?, ?, ?, ?, ?, ?)',
          [
            payload['timezone'],
            id,
            payload['measure'],
            payload['value'],
            payload['date'],
            localRevision,
          ],
        );
    }
    _db.execute(
      'INSERT OR REPLACE INTO sync_shadow(entity, id, local_revision, server_revision, remote_payload) '
      'VALUES (?, ?, ?, ?, ?)',
      [entity, id, localRevision, serverRevision, remoteJson],
    );
  }

  String? _naturalDuplicate(String entity, String id, Map<String, Object?> p) {
    final rows = switch (entity) {
      'observation' => _db.select(
        'SELECT id FROM observation WHERE metric = ? AND source = ? AND scope_hash = ? AND local_date = ? AND id <> ?',
        [p['metric'], p['source'], p['scopeHash'], p['date'], id],
      ),
      _ => _db.select(
        'SELECT id FROM check_in WHERE measure = ? AND local_date = ? AND id <> ?',
        [p['measure'], p['date'], id],
      ),
    };
    return rows.isEmpty ? null : rows.first['id'] as String;
  }

  bool _hasLocalEdit(String entity, String id) {
    final queued = _db.select(
      "SELECT 1 FROM outbox WHERE entity = ? AND json_extract(payload, '\$.entityId') = ? LIMIT 1",
      [entity, id],
    );
    if (queued.isNotEmpty) return true;
    final row = _db.select(
      'SELECT e.revision, s.local_revision FROM $entity e LEFT JOIN sync_shadow s '
      'ON s.entity = ? AND s.id = e.id WHERE e.id = ?',
      [entity, id],
    );
    if (row.isEmpty) return false;
    final local = row.first['local_revision'] as int?;
    return local == null || (row.first['revision'] as int) > local;
  }

  /// Reset (expired cursor): full server state in pages, staged, then
  /// applied at once; local unsent edits are preserved (SYNC-12).
  Future<int> _snapshot() async {
    String? token;
    final items = <Map<String, Object?>>[];
    String cursor;
    do {
      final r = await _session.send(
        'POST',
        '/v1/sync/snapshot',
        body: {'deviceId': deviceId, 'pageToken': token},
        idempotencyKey: _uuid.v4(),
      );
      final d = r.map;
      items.addAll((d['changes']! as List).cast<Map<String, Object?>>());
      token = d['nextPageToken'] as String?;
      cursor = d['cursor']! as String;
    } while (token != null);
    _db.transaction(() {
      final seen = <String>{};
      for (final c in items) {
        _applyRemote(c);
        final entity = _entities[c['kind']];
        if (entity != null) seen.add('$entity:${c['entityId']}');
      }
      // Previously synced entries the server no longer has.
      for (final s in _db.select('SELECT entity, id FROM sync_shadow')) {
        final entity = s['entity'] as String;
        final id = s['id'] as String;
        // Program history is kept; only observations and check-ins follow
        // the server's removals.
        // The journal is kept too: a snapshot without diary consent has no
        // journal at all, and deletions arrive as tombstones.
        if (ProgramEntity.all.contains(entity)) continue;
        if (entity == JournalSync.entity) continue;
        if (seen.contains('$entity:$id') || _hasLocalEdit(entity, id)) continue;
        if ((_shadow(entity, id)?['server_revision'] as int? ?? 0) == 0) {
          continue; // Baseline entries never reached the server.
        }
        _db.execute('DELETE FROM $entity WHERE id = ?', [id]);
        _db.execute('DELETE FROM sync_shadow WHERE entity = ? AND id = ?', [
          entity,
          id,
        ]);
      }
      _setCursor(cursor);
    });
    return items.length;
  }

  Map<String, Object?>? _shadow(String entity, String id) {
    final r = _db.select(
      'SELECT * FROM sync_shadow WHERE entity = ? AND id = ?',
      [entity, id],
    );
    return r.isEmpty ? null : {for (final k in r.first.keys) k: r.first[k]};
  }

  String? _cursor() =>
      _db.select('SELECT cursor FROM sync_state').firstOrNull?['cursor']
          as String?;

  void _setCursor(String cursor) =>
      _db.execute('UPDATE sync_state SET cursor = ?', [cursor]);

  static Map<String, Object?> _payload(Row r) =>
      (jsonDecode(r['payload'] as String) as Map).cast<String, Object?>();

  static String _marks(int n) => List.filled(n, '?').join(',');

  /// Wire payload (doc 46 Observation / CheckIn) of a local row.
  static Map<String, Object?> syncWire(String entity, Row r) =>
      switch (entity) {
        'observation' => {
          'metric': r['metric'],
          'date': r['local_date'],
          'source': r['source'],
          'coverageState': r['coverage'],
          'value': r['value'],
          'scopeHash': r['scope_hash'],
          'timezone': r['timezone'],
        },
        _ => {
          'date': r['local_date'],
          'measure': r['measure'],
          'value': (r['value'] as num).toInt(),
          'timezone': r['timezone'],
        },
      };
}
