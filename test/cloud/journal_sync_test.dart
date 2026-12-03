import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/cloud/cloud_auth.dart';
import 'package:mindfriend/cloud/credentials.dart';
import 'package:mindfriend/cloud/journal_key.dart';
import 'package:mindfriend/cloud/journal_sync.dart';
import 'package:mindfriend/cloud/sync_engine.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/journal/journal_cipher.dart';
import 'package:mindfriend/data/journal/journal_repository.dart';
import 'package:mindfriend/data/workspace/key_store.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';
import 'package:sqlite3/sqlite3.dart';

import '../data/db_test_utils.dart';
import 'fake_cloud.dart';

final _day = LocalDate(2026, 12, 1);
const _pass = 'correct horse battery';

/// Fast stand-in for Argon2id in tests; the real KDF has its own test.
Future<Uint8List> _fastKdf(String passphrase, JournalKdfParams p) async =>
    Uint8List.fromList(
      hash.sha256.convert([...utf8.encode(passphrase), ...p.salt]).bytes,
    );

/// Journal part of the server (synthetic): ciphertext only, revisions,
/// tombstones, key envelope and a shared feed.
class _Server {
  final entries = <String, Map<String, Object?>>{};
  final feed = <Map<String, Object?>>[];
  Map<String, Object?>? envelope;
  final sent = <Map<String, Object?>>[];

  late final FakeCloud cloud = FakeCloud({
    'POST /v1/auth/refresh': (_) => json(200, tokens()),
    'GET /v1/journal-key': (_) => envelope == null
        ? error(404, 'not_found')
        : json(200, {'data': envelope}),
    'PUT /v1/journal-key': (c) {
      final b = c.body!;
      final rev = (envelope?['revision'] as int?) ?? 0;
      if (b['expectedRevision'] != rev) return error(409, 'stale_revision');
      envelope = {
        'keyVersion': b['keyVersion'],
        'revision': rev + 1,
        'kdf': b['kdf'],
        'wrappedKey': b['wrappedKey'],
      };
      return json(200, {'data': envelope});
    },
    'POST /v1/sync': (c) {
      final results = <Map<String, Object?>>[];
      for (final ch
          in (c.body!['changes']! as List).cast<Map<String, Object?>>()) {
        sent.add(ch);
        results.add(_apply(ch));
      }
      final cursor = c.body!['cursor'] as String?;
      final from = cursor == null ? 0 : int.parse(cursor.substring(1));
      return json(200, {
        'data': {
          'cursor': 'c${feed.length}',
          'hasMore': false,
          'resetRequired': false,
          'results': results,
          'changes': feed.sublist(from),
        },
      });
    },
  });

  Map<String, Object?> _apply(Map<String, Object?> ch) {
    final id = ch['entityId']! as String;
    final cur = entries[id];
    final now = cur?['revision'] as int?;
    Map<String, Object?> r(String status, int? rev, [String? code]) => {
      'operationId': ch['operationId'],
      'status': status,
      'revision': rev,
      'code': ?code,
    };
    if (cur?['deleted'] == true) return r('conflict', now, 'deleted');
    final delete = ch['kind'] == 'journalDelete';
    if (delete && cur == null) return r('conflict', null, 'not_found');
    if ((now ?? 0) != ch['baseRevision']) {
      return r('conflict', now, 'stale_revision');
    }
    final rev = (now ?? 0) + 1;
    final p = (ch['payload']! as Map).cast<String, Object?>();
    entries[id] = delete
        ? {'revision': rev, 'deleted': true}
        : {'revision': rev, ...p};
    feed.add({
      'entityId': id,
      'kind': 'journalEntry',
      'revision': rev,
      'tombstone': delete,
      'payload': delete ? null : p,
    });
    return r('applied', rev);
  }

  /// A change from another device, written straight into the feed.
  void inject(String id, String ciphertext, int keyVersion) {
    final rev = ((entries[id]?['revision'] as int?) ?? 0) + 1;
    final p = {'ciphertext': ciphertext, 'keyVersion': keyVersion};
    entries[id] = {'revision': rev, ...p};
    feed.add({
      'entityId': id,
      'kind': 'journalEntry',
      'revision': rev,
      'tombstone': false,
      'payload': p,
    });
  }
}

class _Device {
  _Device(this.server, this.name);

  final _Server server;
  final String name;
  late final WorkspaceManager manager;
  late final Database db;
  late final JournalRepository journal;
  late final JournalKeyring keyring;
  late final SyncEngine engine;

  Future<void> open({bool diary = true}) async {
    final keys = InMemoryKeyStore();
    manager = testManager(keys: keys);
    final ws = await manager.createAccount('acc');
    db = ws.db;
    journal = JournalRepository(db, key: ws.journalKey, now: () => 1000);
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
    final session = CloudSession(
      api: server.cloud.api,
      store: store,
      workspaceId: ws.workspaceId,
      deviceId: '00000000-0000-4000-8000-0000000000$name',
    );
    keyring = JournalKeyring(
      db,
      keys,
      workspaceId: ws.workspaceId,
      session: session,
      kdf: _fastKdf,
    );
    engine = SyncEngine(
      db,
      session,
      deviceId: session.deviceId,
      journal: () => journal,
      keyring: keyring,
    );
    consent('sync', true);
    if (diary) consent('diary_sync', true);
  }

  void consent(String purpose, bool granted) => db.execute(
    'INSERT INTO consent(purpose, revision, granted, policy_version, recorded_at) '
    "VALUES (?, coalesce((SELECT max(revision) FROM consent WHERE purpose = ?), 0) + 1, ?, 'p1', 1)",
    [purpose, purpose, granted ? 1 : 0],
  );

  List<String?> texts() =>
      [for (final e in journal.list()) e.text]
        ..sort((a, b) => (a ?? '').compareTo(b ?? ''));

  void close() => manager.close();
}

void main() {
  late _Server server;
  late _Device a;
  late _Device b;

  setUp(() async {
    server = _Server();
    a = _Device(server, 'a1');
    b = _Device(server, 'b1');
    await a.open();
    await b.open();
  });
  tearDown(() {
    a.close();
    b.close();
  });

  test('JRN-SYNC-01/03 a second device unlocks with the passphrase and reads '
      'entries; the server never holds plaintext', () async {
    await a.keyring.create(_pass);
    a.journal.add('quiet morning walk', date: _day);
    await a.engine.run();
    final stored = server.entries.values.single;
    expect(stored['keyVersion'], 1);
    final blob = base64Decode(stored['ciphertext']! as String);
    expect(utf8.decode(blob, allowMalformed: true), isNot(contains('quiet')));
    expect(jsonEncode(server.envelope), isNot(contains(_pass)));

    await b.engine.run();
    expect(b.journal.list(), isEmpty, reason: 'no key yet');
    expect(b.engine.journalSync.waiting, 1);
    expect(await b.keyring.state(), JournalKeyState.locked);
    await b.keyring.unlock(_pass);
    expect(await b.keyring.state(), JournalKeyState.ready);
    await b.engine.run();
    expect(b.texts(), ['quiet morning walk']);
    expect(b.engine.journalSync.waiting, 0);
  });

  test('JRN-SYNC-02 a wrong passphrase reads and changes nothing; repeated '
      'failures slow down', () async {
    await a.keyring.create(_pass);
    a.journal.add('entry', date: _day);
    await a.engine.run();
    final before = jsonEncode(server.envelope);
    for (var i = 0; i < 3; i++) {
      await expectLater(
        b.keyring.unlock('wrong passphrase'),
        throwsA(isA<JournalWrongPassphrase>()),
      );
    }
    await expectLater(
      b.keyring.unlock(_pass),
      throwsA(isA<JournalUnlockThrottled>()),
    );
    expect(jsonEncode(server.envelope), before);
    await b.engine.run();
    expect(b.journal.list(), isEmpty);
    expect(await b.keyring.current(), isNull);
  });

  test('a passphrase shorter than 10 characters is refused', () async {
    await expectLater(
      a.keyring.create('short'),
      throwsA(isA<JournalPassphraseTooShort>()),
    );
    expect(server.envelope, isNull);
  });

  test('JRN-SYNC-04 ciphertext moved to another id does not open', () async {
    await a.keyring.create(_pass);
    final id = a.journal.add('mine', date: _day);
    await a.engine.run();
    await b.keyring.unlock(_pass);
    server.inject(
      '00000000-0000-4000-8000-0000000000f1',
      server.entries[id]!['ciphertext']! as String,
      1,
    );
    await b.engine.run();
    expect(b.texts(), ['mine']);
    expect(b.engine.journalSync.waiting, 1, reason: 'kept, never applied');
  });

  test('JRN-SYNC-05 edits on two devices keep both variants', () async {
    await a.keyring.create(_pass);
    final id = a.journal.add('first', date: _day);
    await a.engine.run();
    await b.keyring.unlock(_pass);
    await b.engine.run();
    a.journal.update(id, 'edited on a', expectedRevision: 1);
    await a.engine.run();
    final local = b.journal.list().single;
    b.journal.update(id, 'edited on b', expectedRevision: local.revision);
    await b.engine.run();
    await b.engine.run();
    expect(b.texts(), ['edited on a', 'edited on b']);
    await a.engine.run();
    expect(a.texts(), ['edited on a', 'edited on b']);
  });

  test(
    'JRN-SYNC-06 a deletion removes the entry on the other device',
    () async {
      await a.keyring.create(_pass);
      final id = a.journal.add('to delete', date: _day);
      await a.engine.run();
      await b.keyring.unlock(_pass);
      await b.engine.run();
      expect(b.texts(), ['to delete']);
      a.journal.delete(id, expectedRevision: 1);
      await a.engine.run();
      expect(server.sent.last['kind'], 'journalDelete');
      expect(server.entries[id]!['deleted'], true);
      await b.engine.run();
      expect(b.journal.list(), isEmpty);
      await b.engine.run();
      expect(server.entries[id]!['deleted'], true, reason: 'never revived');
    },
  );

  test('JRN-SYNC-07 entries from before the grant stay local unless '
      'included', () async {
    final c = _Device(server, 'c1');
    await c.open(diary: false);
    addTearDown(c.close);
    c.journal.add('before', date: _day);
    expect(JournalSync.pendingExisting(c.db), 1);
    JournalSync.baseline(c.db);
    c.consent('diary_sync', true);
    await c.keyring.create(_pass);
    await c.engine.run();
    expect(server.sent, isEmpty);
    c.journal.add('after', date: _day);
    await c.engine.run();
    expect(server.sent, hasLength(1));
  });

  test(
    'JRN-SYNC-08 diary_sync revoked: nothing travels, queue dropped',
    () async {
      await a.keyring.create(_pass);
      a.journal.add('one', date: _day);
      a.engine.collect();
      a.consent('diary_sync', false);
      JournalSync.dropQueued(a.db);
      await a.engine.run();
      expect(server.sent, isEmpty);
      expect(a.db.select('SELECT * FROM outbox'), isEmpty);
    },
  );

  test('JRN-SYNC-09/10 passphrase change keeps entries readable; a reset '
      'locks old cloud entries until re-uploaded', () async {
    await a.keyring.create(_pass);
    a.journal.add('kept', date: _day);
    await a.engine.run();
    await a.keyring.changePassphrase('another long passphrase');
    expect(server.envelope!['keyVersion'], 1);
    await b.keyring.unlock('another long passphrase');
    await b.engine.run();
    expect(b.texts(), ['kept']);

    // Forgotten passphrase on a: a new key, a re-uploads what it holds.
    final k2 = await a.keyring.reset('brand new passphrase');
    expect(k2.version, 2);
    JournalSync.requeueOlder(a.db, 2);
    await a.engine.run();
    expect(server.entries.values.single['keyVersion'], 2);
    expect(await b.keyring.state(), JournalKeyState.locked);
    await b.engine.run();
    expect(b.engine.journalSync.waiting, 1);
    await b.keyring.unlock('brand new passphrase');
    await b.engine.run();
    expect(b.texts(), ['kept']);
    expect(b.engine.journalSync.waiting, 0);
  });

  test('JRN-SYNC-11 a task artifact waits for its task', () async {
    await a.keyring.create(_pass);
    await b.keyring.unlock(_pass);
    final key = (await b.keyring.current())!;
    const id = '00000000-0000-4000-8000-0000000000f2';
    final body = SyncedJournalBody(
      kind: JournalKind.taskArtifact,
      occurrenceId: '00000000-0000-4000-8000-0000000000f3',
      localDate: _day,
      text: 'note',
      updatedAt: 1,
    );
    final ct = JournalCipher(key.bytes).encrypt(
      Uint8List.fromList(utf8.encode(jsonEncode(body.toJson()))),
      JournalSync.wireAad(id, 1),
    );
    server.inject(id, base64Encode(ct), 1);
    await b.engine.run();
    expect(b.journal.list(), isEmpty);
    expect(b.engine.journalSync.waiting, 1);
  });

  test('real Argon2id wraps and unwraps the key', () async {
    final params = JournalKdfParams(salt: Uint8List(16));
    final k1 = await argon2idKdf(_pass, params);
    final k2 = await argon2idKdf(_pass, params);
    expect(k1, hasLength(32));
    expect(k1, k2);
    expect(await argon2idKdf('$_pass!', params), isNot(k1));
  });
}
