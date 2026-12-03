import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../data/journal/journal_cipher.dart';
import '../data/journal/journal_repository.dart';
import 'journal_key.dart';

/// End-to-end encrypted journal sync (ADR-29, doc 46 Journal sync).
///
/// Entries are stored on this device under the local journal key (ADR-28).
/// For upload they are decrypted locally and encrypted again under the
/// account journal key; the server only sees id, revision, key version and
/// ciphertext. Nothing here logs or sends journal text in the clear.
class JournalSync {
  JournalSync(
    this._db, {
    required this._journal,
    required this._keyring,
    Uuid? uuid,
  }) : _uuid = uuid ?? const Uuid();

  static const entity = 'journal_entry';

  final Database _db;
  final JournalRepository? Function() _journal;
  final JournalKeyring? _keyring;
  final Uuid _uuid;
  AccountJournalKey? _key;

  /// Journal travels only with both purposes (doc 46 Outbox routing).
  bool get granted => _granted('sync') && _granted('diary_sync');

  bool _granted(String purpose) {
    final r = _db.select(
      'SELECT granted FROM consent WHERE purpose = ? ORDER BY revision DESC LIMIT 1',
      [purpose],
    );
    return r.isNotEmpty && r.first['granted'] == 1;
  }

  /// Loads the account key before a pass (the keystore is async).
  Future<void> prepare() async => _key = await _keyring?.current();

  /// Entries written before the grant stay local unless explicitly
  /// included (doc 28: no retroactive upload).
  static void baseline(Database db) => db.execute(
    'INSERT OR IGNORE INTO sync_shadow SELECT ?, id, revision, 0, NULL FROM journal_entry',
    [entity],
  );

  /// Entries a grant with "include existing" would upload.
  static int pendingExisting(Database db) =>
      db.select(
            'SELECT count(*) n FROM journal_entry e WHERE NOT EXISTS '
            '(SELECT 1 FROM sync_shadow s WHERE s.entity = ? AND s.id = e.id)',
            [entity],
          ).first['n']
          as int;

  /// diary_sync revoked: queued journal operations are dropped at once.
  static void dropQueued(Database db) =>
      db.execute('DELETE FROM outbox WHERE entity = ?', [entity]);

  /// After a key change: entries the cloud holds under an older key are
  /// sent again under the current one.
  static void requeueOlder(Database db, int version) => db.execute(
    'UPDATE sync_shadow SET local_revision = 0 WHERE entity = ? AND server_revision > 0 '
    "AND coalesce(json_extract(remote_payload, '\$.keyVersion'), 0) < ?",
    [entity, version],
  );

  int collect() {
    final key = _key;
    final repo = _journal();
    if (!granted || key == null || repo == null || !repo.available) return 0;
    var queued = 0;
    final rows = _db.select(
      'SELECT e.id, e.revision, s.server_revision AS s_server FROM journal_entry e '
      'LEFT JOIN sync_shadow s ON s.entity = ? AND s.id = e.id '
      'WHERE (s.id IS NULL OR e.revision > s.local_revision) '
      "AND NOT EXISTS (SELECT 1 FROM outbox o WHERE o.entity = ? AND json_extract(o.payload, '\$.entityId') = e.id)",
      [entity, entity],
    );
    for (final r in rows) {
      final id = r['id'] as String;
      final body = repo.plainFor(id);
      if (body == null) continue; // Unreadable entries never leave.
      _queue(id, (r['s_server'] as int?) ?? 0, {
        'entityId': id,
        'localRevision': r['revision'],
        'payload': {
          'ciphertext': base64Encode(_seal(key, id, body)),
          'keyVersion': key.version,
        },
      });
      queued++;
    }
    // Explicit deletions of entries the server holds.
    for (final t in _db.select(
      'SELECT t.id, s.server_revision FROM tombstone t JOIN sync_shadow s '
      'ON s.entity = t.entity AND s.id = t.id WHERE t.entity = ? AND s.server_revision > 0 '
      "AND NOT EXISTS (SELECT 1 FROM outbox o WHERE o.entity = ? AND json_extract(o.payload, '\$.entityId') = t.id)",
      [entity, entity],
    )) {
      _queue(t['id'] as String, t['server_revision'] as int, {
        'entityId': t['id'],
        'delete': true,
        'payload': <String, Object?>{},
      });
      queued++;
    }
    return queued;
  }

  void _queue(String id, int base, Map<String, Object?> payload) => _db.execute(
    'INSERT INTO outbox(operation_id, entity, base_revision, payload, purpose, status) '
    "VALUES (?, ?, ?, ?, 'sync', 'pending')",
    [_uuid.v4(), entity, base, jsonEncode(payload)],
  );

  /// Wire change of one outbox row; null while the journal is not granted.
  Map<String, Object?>? prepareChange(Row r, Map<String, Object?> p) {
    if (!granted) return null;
    return {
      'operationId': r['operation_id'],
      'entityId': p['entityId'],
      'baseRevision': r['base_revision'],
      'kind': p['delete'] == true ? 'journalDelete' : 'journalEntry',
      'payload': p['payload'],
    };
  }

  void result(Row row, Map<String, Object?> r) {
    final opId = row['operation_id'] as String;
    final p = (jsonDecode(row['payload'] as String) as Map)
        .cast<String, Object?>();
    final id = p['entityId']! as String;
    final delete = p['delete'] == true;
    final code = r['code'] as String?;
    _db.execute('DELETE FROM outbox WHERE operation_id = ?', [opId]);
    switch (r['status']) {
      case 'applied' || 'duplicate':
        final revision = (r['revision']! as num).toInt();
        if (delete) {
          _forget(id);
          return;
        }
        final kv = ((p['payload']! as Map)['keyVersion']! as num).toInt();
        _db.execute(
          'INSERT INTO sync_shadow(entity, id, local_revision, server_revision, remote_payload) '
          'VALUES (?, ?, ?, ?, ?) ON CONFLICT(entity, id) DO UPDATE SET '
          'local_revision = max(local_revision, excluded.local_revision), '
          'server_revision = excluded.server_revision, remote_payload = excluded.remote_payload',
          [
            entity,
            id,
            p['localRevision'],
            revision,
            jsonEncode({'keyVersion': kv}),
          ],
        );
      case 'consent_revoked':
        dropQueued(_db);
      case 'conflict' when delete:
        if (code == 'stale_revision' && r['revision'] != null) {
          // An explicit deletion wins over a concurrent edit elsewhere.
          _queue(id, (r['revision']! as num).toInt(), p);
        } else {
          _forget(id); // Already deleted or never stored.
        }
      case 'conflict':
        // Both variants are kept: this edit becomes a new entry, the
        // original id follows the server (doc 46, JRN-SYNC-05).
        _journal()?.fork(id);
        if (code == 'deleted') {
          _journal()?.removeSynced(id);
          _forget(id);
          return;
        }
        final held = _shadow(id);
        final remote = held?['remote_payload'] as String?;
        final heldPayload = remote == null
            ? null
            : (jsonDecode(remote) as Map).cast<String, Object?>();
        if (heldPayload?['ciphertext'] is String) {
          _accept(
            id,
            held!['server_revision'] as int,
            heldPayload!['ciphertext']! as String,
            (heldPayload['keyVersion']! as num).toInt(),
          );
        } else {
          // The feed of this pass brings the server version; until then
          // the original keeps its text and is not sent again.
          final local = _db.select(
            'SELECT revision FROM journal_entry WHERE id = ?',
            [id],
          );
          _db.execute(
            'UPDATE sync_shadow SET local_revision = ? WHERE entity = ? AND id = ?',
            [local.isEmpty ? 0 : local.first['revision'], entity, id],
          );
        }
      default:
        // invalid: kept on this device only, not retried.
        final local = _db.select(
          'SELECT revision FROM journal_entry WHERE id = ?',
          [id],
        );
        if (local.isNotEmpty) {
          _db.execute(
            'INSERT INTO sync_shadow VALUES (?, ?, ?, 0, NULL) '
            'ON CONFLICT(entity, id) DO UPDATE SET local_revision = excluded.local_revision',
            [entity, id, local.first['revision']],
          );
        }
    }
  }

  /// A `journalEntry` feed change.
  void applyRemote(Map<String, Object?> c) {
    final id = c['entityId']! as String;
    final revision = (c['revision']! as num).toInt();
    final shadow = _shadow(id);
    final known = (shadow?['server_revision'] as int?) ?? 0;
    // Older revision (SYNC-07) or the echo of this device's own upload.
    if (known > revision || (known == revision && c['tombstone'] != true)) {
      return;
    }
    if (c['tombstone'] == true) {
      // Deleted elsewhere: an unsent edit here survives as a new entry.
      if (_hasUnsentEdit(id)) {
        _journal()?.fork(id);
        _db.execute(
          "DELETE FROM outbox WHERE entity = ? AND json_extract(payload, '\$.entityId') = ?",
          [entity, id],
        );
      }
      _journal()?.removeSynced(id);
      _forget(id);
      return;
    }
    final p = (c['payload']! as Map).cast<String, Object?>();
    final ciphertext = p['ciphertext']! as String;
    final kv = (p['keyVersion']! as num).toInt();
    if (_hasUnsentEdit(id)) {
      // Held for the conflict outcome of the unsent edit.
      _db.execute(
        'INSERT INTO sync_shadow(entity, id, local_revision, server_revision, remote_payload) '
        'VALUES (?, ?, 0, ?, ?) ON CONFLICT(entity, id) DO UPDATE SET '
        'server_revision = excluded.server_revision, remote_payload = excluded.remote_payload',
        [
          entity,
          id,
          revision,
          jsonEncode({'ciphertext': ciphertext, 'keyVersion': kv}),
        ],
      );
      return;
    }
    _accept(id, revision, ciphertext, kv);
  }

  /// Entries that could not land yet (no key, newer key, missing task).
  void drainInbox() {
    for (final r in _db.select('SELECT * FROM journal_inbox')) {
      _accept(
        r['id'] as String,
        r['revision'] as int,
        base64Encode(r['ciphertext'] as Uint8List),
        r['key_version'] as int,
      );
    }
  }

  /// Number of received entries waiting for the key or their task.
  int get waiting =>
      _db.select('SELECT count(*) n FROM journal_inbox').first['n'] as int;

  void _accept(String id, int revision, String ciphertext, int kv) {
    final body = _open(id, ciphertext, kv);
    final repo = _journal();
    final occurrence = body?.occurrenceId;
    final ready =
        body != null &&
        repo != null &&
        repo.available &&
        (occurrence == null ||
            _db.select('SELECT 1 FROM task_occurrence WHERE id = ?', [
              occurrence,
            ]).isNotEmpty);
    if (!ready) {
      _db.execute(
        'INSERT OR REPLACE INTO journal_inbox(id, revision, key_version, ciphertext) VALUES (?, ?, ?, ?)',
        [id, revision, kv, base64Decode(ciphertext)],
      );
      return;
    }
    final local = repo.putSynced(id, body);
    _db.execute('INSERT OR REPLACE INTO sync_shadow VALUES (?, ?, ?, ?, ?)', [
      entity,
      id,
      local,
      revision,
      jsonEncode({'keyVersion': kv}),
    ]);
    _db.execute('DELETE FROM journal_inbox WHERE id = ?', [id]);
  }

  SyncedJournalBody? _open(String id, String ciphertext, int kv) {
    final key = _key;
    if (key == null || key.version != kv) return null;
    try {
      final plain = JournalCipher(key.bytes)
          .decrypt(base64Decode(ciphertext), wireAad(id, kv));
      return SyncedJournalBody.fromJson(
        (jsonDecode(utf8.decode(plain)) as Map).cast<String, Object?>(),
      );
    } on JournalDecryptError {
      return null;
    } on FormatException {
      return null;
    }
  }

  static Uint8List _seal(
    AccountJournalKey key,
    String id,
    SyncedJournalBody body,
  ) => JournalCipher(key.bytes).encrypt(
    Uint8List.fromList(utf8.encode(jsonEncode(body.toJson()))),
    wireAad(id, key.version),
  );

  /// AAD of the wire ciphertext (doc 46): binds it to its id and key.
  static Uint8List wireAad(String id, int keyVersion) =>
      Uint8List.fromList(utf8.encode('mf-journal|$id|v$keyVersion'));

  bool _hasUnsentEdit(String id) {
    final queued = _db.select(
      "SELECT 1 FROM outbox WHERE entity = ? AND json_extract(payload, '\$.entityId') = ? "
      "AND json_extract(payload, '\$.delete') IS NULL LIMIT 1",
      [entity, id],
    );
    if (queued.isNotEmpty) return true;
    // Edited since the last reconciliation but not collected yet.
    return _db.select(
      'SELECT 1 FROM journal_entry e JOIN sync_shadow s ON s.entity = ? AND s.id = e.id '
      'WHERE e.id = ? AND e.revision > s.local_revision',
      [entity, id],
    ).isNotEmpty;
  }

  void _forget(String id) {
    _db.execute('DELETE FROM sync_shadow WHERE entity = ? AND id = ?', [
      entity,
      id,
    ]);
    _db.execute('DELETE FROM tombstone WHERE entity = ? AND id = ?', [
      entity,
      id,
    ]);
    _db.execute('DELETE FROM journal_inbox WHERE id = ?', [id]);
  }

  Map<String, Object?>? _shadow(String id) {
    final r = _db.select(
      'SELECT * FROM sync_shadow WHERE entity = ? AND id = ?',
      [entity, id],
    );
    return r.isEmpty ? null : {for (final k in r.first.keys) k: r.first[k]};
  }
}
