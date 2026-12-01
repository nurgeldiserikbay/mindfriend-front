import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../../core/time/local_date.dart';
import '../db/tx.dart';
import 'journal_cipher.dart';

enum JournalKind { journal, taskArtifact }

extension on JournalKind {
  String get db => this == JournalKind.journal ? 'journal' : 'task_artifact';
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
