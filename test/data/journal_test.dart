import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/engine/task_transitions.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/journal/journal_cipher.dart';
import 'package:mindfriend/data/journal/journal_repository.dart';
import 'package:mindfriend/data/program_repository.dart';
import 'package:mindfriend/data/review_repository.dart';
import 'package:mindfriend/data/workspace/key_store.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/fixtures.dart';
import 'db_test_utils.dart';

const _zone = 'Asia/Almaty';
final _today = LocalDate(2026, 12, 1);
const _marker = 'SYNTHETIC-NOTE-7f3a';

Uint8List _key(int seed) => Uint8List.fromList(List.filled(32, seed));

/// Every text value in every table, to prove plaintext lives nowhere else.
List<String> _allText(Database db) => [
  for (final t in db.select(
    "SELECT name FROM sqlite_master WHERE type = 'table'",
  ))
    for (final row in db.select('SELECT * FROM "${t['name']}"'))
      for (final v in row.values)
        if (v is String) v else if (v is Uint8List) latin1.decode(v),
];

void main() {
  group('JournalCipher', () {
    final aad = Uint8List.fromList(utf8.encode('row-1'));

    test('round trip; ciphertext differs per call and hides the text', () {
      final c = JournalCipher(_key(1));
      final plain = Uint8List.fromList(utf8.encode(_marker));
      final a = c.encrypt(plain, aad);
      final b = c.encrypt(plain, aad);
      expect(a, isNot(equals(b)));
      expect(latin1.decode(a).contains(_marker), isFalse);
      expect(utf8.decode(c.decrypt(a, aad)), _marker);
    });

    test('wrong key, tampering or another row binding fail closed', () {
      final c = JournalCipher(_key(1));
      final data = c.encrypt(Uint8List.fromList(utf8.encode('x')), aad);
      expect(
        () => JournalCipher(_key(2)).decrypt(data, aad),
        throwsA(isA<JournalDecryptError>()),
      );
      final tampered = Uint8List.fromList(data)..[20] ^= 1;
      expect(
        () => c.decrypt(tampered, aad),
        throwsA(isA<JournalDecryptError>()),
      );
      expect(
        () => c.decrypt(data, Uint8List.fromList(utf8.encode('row-2'))),
        throwsA(isA<JournalDecryptError>()),
      );
      expect(
        () => c.decrypt(Uint8List(3), aad),
        throwsA(isA<JournalDecryptError>()),
      );
    });
  });

  group('JournalRepository', () {
    late WorkspaceManager manager;
    late InMemoryKeyStore keys;
    late LocalDatabase ws;
    late JournalRepository journal;
    late ProgramRepository programs;

    setUp(() async {
      location(_zone);
      keys = InMemoryKeyStore();
      manager = testManager(keys: keys);
      ws = await manager.createGuest();
      journal = JournalRepository(ws.db, key: ws.journalKey, now: () => 1);
      programs = ProgramRepository(
        ws.db,
        catalog: loadCatalog(),
        now: () => DateTime.utc(2026, 12, 1, 5).millisecondsSinceEpoch,
        publicBuild: false,
      )..installCatalog();
    });
    tearDown(() => manager.close());

    OccurrenceView task() {
      programs.enroll(
        programId: 'P02',
        withBaseline: false,
        today: _today,
        timezone: _zone,
      );
      programs.generateToday(today: _today);
      return programs.occurrencesOn(_today).single;
    }

    test('new workspace gets a separate 32-byte journal key', () {
      expect(ws.journalKey, hasLength(32));
      expect(ws.journalKey, isNot(equals(keys.keys[ws.workspaceId])));
    });

    test('add, edit with revision, delete with tombstone', () {
      final id = journal.add('  $_marker  ', date: _today);
      var e = journal.list().single;
      expect(e.text, _marker);
      expect(e.kind, JournalKind.journal);
      expect(e.localDate, _today);
      journal.update(id, 'changed', expectedRevision: 1);
      expect(
        () => journal.update(id, 'again', expectedRevision: 1),
        throwsA(isA<JournalStale>()),
      );
      e = journal.list().single;
      expect([e.text, e.revision], ['changed', 2]);
      journal.delete(id, expectedRevision: 2);
      expect(journal.list(), isEmpty);
      expect(
        ws.db
            .select(
              "SELECT revision FROM tombstone WHERE entity='journal_entry'",
            )
            .single['revision'],
        3,
      );
    });

    test('empty text is not stored', () {
      expect(() => journal.add('   ', date: _today), throwsArgumentError);
      expect(ws.db.select('SELECT * FROM journal_entry'), isEmpty);
    });

    test('ART-01 done without text creates no journal row', () {
      final o = task();
      programs.tasks.apply(
        operationId: 'a',
        occurrenceId: o.id,
        type: TaskEventType.done,
        expectedRevision: o.revision,
      );
      expect(ws.db.select('SELECT * FROM journal_entry'), isEmpty);
    });

    test('ART-02/SEC11 artifact text exists only as ciphertext', () {
      final o = task();
      programs.tasks.apply(
        operationId: 'a',
        occurrenceId: o.id,
        type: TaskEventType.done,
        expectedRevision: o.revision,
      );
      journal.add(_marker, date: _today, occurrenceId: o.id);
      expect(journal.artifactFor(o.id)!.text, _marker);
      expect(journal.artifactFor(o.id)!.kind, JournalKind.taskArtifact);
      expect(_allText(ws.db).where((t) => t.contains(_marker)), isEmpty);
    });

    test('ART-03 no journal sync: nothing queued in outbox', () {
      final o = task();
      journal.add('note', date: _today);
      journal.add('artifact', date: _today, occurrenceId: o.id);
      expect(ws.db.select('SELECT * FROM outbox'), isEmpty);
    });

    test('ART-04 removing the task keeps its artifact', () {
      final o = task();
      journal.add('kept', date: _today, occurrenceId: o.id);
      programs.tasks.apply(
        operationId: 'c',
        occurrenceId: o.id,
        type: TaskEventType.cancelled,
        expectedRevision: o.revision,
      );
      expect(journal.artifactFor(o.id)!.text, 'kept');
    });

    test('a row copied to another id cannot be read', () {
      final id = journal.add('secret', date: _today);
      ws.db.execute(
        "INSERT INTO journal_entry(id, ciphertext, key_version, revision, kind) "
        "SELECT 'copy', ciphertext, key_version, 1, kind FROM journal_entry WHERE id = ?",
        [id],
      );
      final copy = journal.list().firstWhere((e) => e.id == 'copy');
      expect(copy.readable, isFalse);
    });

    test('MET-01 unknown observation metric rejected', () {
      final reviews = ReviewRepository(ws.db, programs: programs, now: () => 1);
      expect(
        () => reviews.recordObservation(
          'heart_rate',
          1,
          date: _today,
          timezone: _zone,
        ),
        throwsArgumentError,
      );
    });
  });

  group('journal key lifecycle', () {
    test('key survives restart', () async {
      final dir = tempDir();
      final keys = InMemoryKeyStore();
      final m1 = testManager(dir: dir, keys: keys);
      final ws = await m1.createGuest();
      final key = ws.journalKey;
      JournalRepository(ws.db, key: key, now: () => 1).add('x', date: _today);
      m1.close();
      final m2 = testManager(dir: dir, keys: keys);
      final opened = await m2.openCurrent() as Opened;
      expect(opened.database.journalKey, key);
      final j = JournalRepository(
        opened.database.db,
        key: opened.database.journalKey,
        now: () => 1,
      );
      expect(j.list().single.text, 'x');
      m2.close();
    });

    test('lost key with entries → locked, entries kept, no new key', () async {
      final dir = tempDir();
      final keys = InMemoryKeyStore();
      final m1 = testManager(dir: dir, keys: keys);
      final ws = await m1.createGuest();
      JournalRepository(
        ws.db,
        key: ws.journalKey,
        now: () => 1,
      ).add('x', date: _today);
      m1.close();
      keys.keys.remove(WorkspaceManager.journalKeyId(ws.workspaceId));

      final m2 = testManager(dir: dir, keys: keys);
      final opened = await m2.openCurrent() as Opened;
      expect(opened.database.journalKey, isNull);
      expect(
        keys.keys.containsKey(WorkspaceManager.journalKeyId(ws.workspaceId)),
        isFalse,
      );
      final j = JournalRepository(opened.database.db, key: null, now: () => 1);
      expect(j.available, isFalse);
      expect(j.list().single.readable, isFalse);
      expect(() => j.add('y', date: _today), throwsA(isA<JournalLocked>()));
      expect(
        opened.database.db.select('SELECT * FROM journal_entry'),
        hasLength(1),
      );
      m2.close();
    });
  });
}
