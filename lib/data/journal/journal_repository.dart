import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../../core/time/local_date.dart';
import '../db/tx.dart';
import 'journal_cipher.dart';

enum JournalKind { journal, taskArtifact }

extension JournalKindDb on JournalKind {
  String get db => this == JournalKind.journal ? 'journal' : 'task_artifact';
}

/// Plain content of one entry as it travels inside the account journal
/// ciphertext (ADR-29). Never logged or sent in the clear.
class SyncedJournalBody {
  const SyncedJournalBody({
    required this.kind,
    required this.occurrenceId,
    required this.localDate,
    required this.text,
    required this.updatedAt,
  });

  final JournalKind kind;
  final String? occurrenceId;
  final LocalDate localDate;
  final String text;
  final int updatedAt;

  Map<String, Object?> toJson() => {
    'kind': kind == JournalKind.journal ? 'journal' : 'task_artifact',
    'occurrenceId': occurrenceId,
    'localDate': '$localDate',
    'text': text,
    'updatedAt': updatedAt,
  };

  static SyncedJournalBody? fromJson(Map<String, Object?> j) {
    final kind = switch (j['kind']) {
      'journal' => JournalKind.journal,
      'task_artifact' => JournalKind.taskArtifact,
      _ => null,
    };
    final text = j['text'];
    final date = j['localDate'];
    final occurrence = j['occurrenceId'];
    if (kind == null || text is! String || date is! String) return null;
    if ((kind == JournalKind.taskArtifact) != (occurrence is String)) {
      return null;
    }
    final LocalDate localDate;
    try {
      localDate = LocalDate.parse(date);
    } on FormatException {
      return null;
    }
    return SyncedJournalBody(
      kind: kind,
      occurrenceId: occurrence as String?,
      localDate: localDate,
      text: text,
      updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class JournalLocked implements Exception {
  const JournalLocked();
}

class JournalStale implements Exception {
  const JournalStale();
}

class JournalEntryView {
  const JournalEntryView({
    required this.id,
    required this.kind,
    required this.occurrenceId,
    required this.revision,
    required this.text,
    required this.localDate,
    required this.updatedAt,
  });

  final String id;
  final JournalKind kind;
  final String? occurrenceId;
  final int revision;

  /// Null when the row cannot be decrypted. It is shown as unreadable and
  /// never deleted automatically.
  final String? text;
  final LocalDate? localDate;
  final int? updatedAt;

  bool get readable => text != null;
}

/// Local journal and task artifacts (docs 22, 26, 28). Text exists only
/// inside `journal_entry.ciphertext`; nothing here writes to task_event,
/// outbox or logs (ART-02, SEC11). No sync before S4 and without
/// diary_sync consent (ART-03).
class JournalRepository {
  JournalRepository(
    this._db, {
    required Uint8List? key,
    required this.now,
    Uuid? uuid,
  }) : _cipher = key == null ? null : JournalCipher(key),
       _uuid = uuid ?? const Uuid();

  static const keyVersion = 1;
  static const maxLength = 4000;

  final Database _db;
  final JournalCipher? _cipher;
  final int Function() now;
  final Uuid _uuid;

  bool get available => _cipher != null;

  String add(String text, {required LocalDate date, String? occurrenceId}) {
    final cipher = _require();
    final clean = _validate(text);
    final id = _uuid.v4();
    final kind = occurrenceId == null
        ? JournalKind.journal
        : JournalKind.taskArtifact;
    _db.execute(
      'INSERT INTO journal_entry(id, ciphertext, key_version, revision, occurrence_id, kind) VALUES (?, ?, ?, 1, ?, ?)',
      [
        id,
        cipher.encrypt(
          _encode(clean, date),
          _aad(id, kind.db, occurrenceId, keyVersion),
        ),
        keyVersion,
        occurrenceId,
        kind.db,
      ],
    );
    return id;
  }

  void update(String id, String text, {required int expectedRevision}) {
    final cipher = _require();
    final clean = _validate(text);
    _db.transaction(() {
      final row = _row(id);
      if (row == null || row['revision'] != expectedRevision) {
        throw const JournalStale();
      }
      final current = _decode(row);
      final kind = row['kind'] as String;
      final occurrence = row['occurrence_id'] as String?;
      _db.execute(
        'UPDATE journal_entry SET ciphertext = ?, key_version = ?, revision = revision + 1 WHERE id = ?',
        [
          cipher.encrypt(
            _encode(clean, current.localDate ?? LocalDate(1970, 1, 1)),
            _aad(id, kind, occurrence, keyVersion),
          ),
          keyVersion,
          id,
        ],
      );
    });
  }

  /// Explicit user deletion only. Leaves a tombstone for later sync (doc 26).
  void delete(String id, {required int expectedRevision}) {
    _db.transaction(() {
      final row = _row(id);
      if (row == null || row['revision'] != expectedRevision) {
        throw const JournalStale();
      }
      _db.execute('DELETE FROM journal_entry WHERE id = ?', [id]);
      _db.execute(
        "INSERT OR REPLACE INTO tombstone(entity, id, revision, deleted_at) VALUES ('journal_entry', ?, ?, ?)",
        [id, expectedRevision + 1, now()],
      );
    });
  }

  List<JournalEntryView> list({JournalKind? kind}) {
    final rows = kind == null
        ? _db.select('SELECT * FROM journal_entry')
        : _db.select('SELECT * FROM journal_entry WHERE kind = ?', [kind.db]);
    final entries = [for (final r in rows) _decode(r)];
    entries.sort((a, b) => (b.updatedAt ?? 0).compareTo(a.updatedAt ?? 0));
    return entries;
  }

  JournalEntryView? artifactFor(String occurrenceId) {
    final rows = _db.select(
      "SELECT * FROM journal_entry WHERE kind = 'task_artifact' AND occurrence_id = ? ORDER BY rowid DESC LIMIT 1",
      [occurrenceId],
    );
    return rows.isEmpty ? null : _decode(rows.first);
  }

  /// Plain body of one entry for re-encryption under the account journal
  /// key (ADR-29); null when locked or unreadable. Never logged.
  SyncedJournalBody? plainFor(String id) {
    final row = _row(id);
    if (row == null) return null;
    final view = _decode(row);
    if (view.text == null) return null;
    return SyncedJournalBody(
      kind: view.kind,
      occurrenceId: view.occurrenceId,
      localDate: view.localDate!,
      text: view.text!,
      updatedAt: view.updatedAt ?? 0,
    );
  }

  /// Stores an entry received from another device under the local key.
  /// Returns the new local revision.
  int putSynced(String id, SyncedJournalBody body) {
    final cipher = _require();
    final kind = body.kind.db;
    final existing = _row(id);
    final revision = existing == null ? 1 : (existing['revision'] as int) + 1;
    final plain = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'text': body.text,
          'local_date': '${body.localDate}',
          'updated_at': body.updatedAt,
        }),
      ),
    );
    _db.execute(
      'INSERT OR REPLACE INTO journal_entry(id, ciphertext, key_version, revision, occurrence_id, kind) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        id,
        cipher.encrypt(plain, _aad(id, kind, body.occurrenceId, keyVersion)),
        keyVersion,
        revision,
        body.occurrenceId,
        kind,
      ],
    );
    return revision;
  }

  /// Copies an entry to a new id (both variants kept after a sync
  /// conflict). Returns the new id, or null when it cannot be read.
  String? fork(String id) {
    final body = plainFor(id);
    if (body == null) return null;
    final copy = _uuid.v4();
    putSynced(copy, body);
    return copy;
  }

  /// Removes an entry deleted on another device; no local tombstone.
  void removeSynced(String id) =>
      _db.execute('DELETE FROM journal_entry WHERE id = ?', [id]);

  JournalCipher _require() {
    final cipher = _cipher;
    if (cipher == null) throw const JournalLocked();
    return cipher;
  }

  String _validate(String text) {
    final clean = text.trim();
    if (clean.isEmpty) throw ArgumentError.value('', 'text', 'empty');
    if (clean.length > maxLength) {
      throw RangeError.range(clean.length, 1, maxLength, 'text');
    }
    return clean;
  }

  Row? _row(String id) {
    final rows = _db.select('SELECT * FROM journal_entry WHERE id = ?', [id]);
    return rows.isEmpty ? null : rows.first;
  }

  Uint8List _encode(String text, LocalDate date) => Uint8List.fromList(
    utf8.encode(
      jsonEncode({'text': text, 'local_date': '$date', 'updated_at': now()}),
    ),
  );

  JournalEntryView _decode(Row r) {
    final id = r['id'] as String;
    final kindDb = r['kind'] as String;
    final occurrence = r['occurrence_id'] as String?;
    final kind = kindDb == 'journal'
        ? JournalKind.journal
        : JournalKind.taskArtifact;
    Map<String, dynamic>? body;
    final cipher = _cipher;
    if (cipher != null) {
      try {
        body = jsonDecode(
          utf8.decode(
            cipher.decrypt(
              r['ciphertext'] as Uint8List,
              _aad(id, kindDb, occurrence, r['key_version'] as int),
            ),
          ),
        ) as Map<String, dynamic>;
      } on JournalDecryptError {
        body = null;
      } on FormatException {
        body = null;
      }
    }
    return JournalEntryView(
      id: id,
      kind: kind,
      occurrenceId: occurrence,
      revision: r['revision'] as int,
      text: body?['text'] as String?,
      localDate: body == null
          ? null
          : LocalDate.parse(body['local_date'] as String),
      updatedAt: body?['updated_at'] as int?,
    );
  }

  static Uint8List _aad(
    String id,
    String kind,
    String? occurrenceId,
    int keyVersion,
  ) => Uint8List.fromList(
    utf8.encode('mf.journal|$id|$kind|${occurrenceId ?? ''}|$keyVersion'),
  );
}
