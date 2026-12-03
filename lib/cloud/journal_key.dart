import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:sqlite3/sqlite3.dart';

import '../data/journal/journal_cipher.dart';
import '../data/workspace/key_store.dart';
import 'cloud_api.dart';
import 'cloud_auth.dart';

/// Argon2id parameters of the passphrase-derived wrapping key (ADR-29).
/// They travel in the envelope so they can be raised later.
class JournalKdfParams {
  const JournalKdfParams({
    required this.salt,
    this.memoryKiB = 19456,
    this.iterations = 2,
    this.parallelism = 1,
  });

  final Uint8List salt;
  final int memoryKiB;
  final int iterations;
  final int parallelism;

  Map<String, Object?> toJson() => {
    'alg': 'argon2id',
    'salt': base64Encode(salt),
    'memoryKiB': memoryKiB,
    'iterations': iterations,
    'parallelism': parallelism,
  };

  static JournalKdfParams fromJson(Map<String, Object?> j) {
    if (j['alg'] != 'argon2id') throw const FormatException('kdf');
    return JournalKdfParams(
      salt: base64Decode(j['salt']! as String),
      memoryKiB: (j['memoryKiB']! as num).toInt(),
      iterations: (j['iterations']! as num).toInt(),
      parallelism: (j['parallelism']! as num).toInt(),
    );
  }
}

/// Derives the 32-byte wrapping key from the passphrase.
typedef JournalKdf = Future<Uint8List> Function(
  String passphrase,
  JournalKdfParams params,
);

Future<Uint8List> argon2idKdf(String passphrase, JournalKdfParams p) async {
  final kdf = Argon2id(
    memory: p.memoryKiB,
    iterations: p.iterations,
    parallelism: p.parallelism,
    hashLength: 32,
  );
  final key = await kdf.deriveKey(
    secretKey: SecretKey(utf8.encode(passphrase)),
    nonce: p.salt,
  );
  return Uint8List.fromList(await key.extractBytes());
}

/// The account journal key held on this device.
class AccountJournalKey {
  const AccountJournalKey(this.version, this.bytes);

  final int version;
  final Uint8List bytes;
}

enum JournalKeyState {
  /// No key on the server yet: this device can create one.
  none,

  /// The server has a key (or a newer one) this device does not hold.
  locked,

  /// This device holds the current key.
  ready,
}

class JournalPassphraseTooShort implements Exception {
  const JournalPassphraseTooShort();
}

class JournalWrongPassphrase implements Exception {
  const JournalWrongPassphrase();
}

/// Too many wrong passphrases in a row; try again after [wait].
class JournalUnlockThrottled implements Exception {
  const JournalUnlockThrottled(this.wait);
  final Duration wait;
}

/// ADR-29 key handling: create, unlock, change and reset the account journal
/// key. The passphrase is never stored or sent; the server only ever sees
/// the wrapped key. The unwrapped key lives in the OS keystore.
class JournalKeyring {
  JournalKeyring(
    this._db,
    this._keys, {
    required this.workspaceId,
    this._session,
    JournalKdf? kdf,
    Random? random,
    int Function()? now,
  }) : _kdf = kdf ?? argon2idKdf,
       _random = random ?? Random.secure(),
       _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const minPassphrase = 10;

  final Database _db;
  final KeyStore _keys;
  final String workspaceId;
  final CloudSession? _session;
  final JournalKdf _kdf;
  final Random _random;
  final int Function() _now;
  int _failures = 0;
  int _blockedUntil = 0;

  static String keyId(String workspaceId) => '$workspaceId.journal-sync';

  /// The key this device holds, if any.
  Future<AccountJournalKey?> current() async {
    final row = _db.select('SELECT key_version FROM journal_sync_key');
    if (row.isEmpty) return null;
    final bytes = await _keys.read(keyId(workspaceId));
    if (bytes == null || bytes.length != 32) return null;
    return AccountJournalKey(row.first['key_version'] as int, bytes);
  }

  Future<JournalKeyState> state() async {
    final remote = await fetch();
    if (remote == null) return JournalKeyState.none;
    final mine = await current();
    return mine != null && mine.version == remote.keyVersion
        ? JournalKeyState.ready
        : JournalKeyState.locked;
  }

  Future<JournalKeyEnvelope?> fetch() async {
    try {
      final r = await _require().send('GET', '/v1/journal-key');
      return JournalKeyEnvelope.fromJson(r.map);
    } on CloudError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  /// First device: a new random key, wrapped with [passphrase].
  Future<AccountJournalKey> create(String passphrase) =>
      _store(passphrase, expectedRevision: 0, version: 1, key: _newKey());

  /// Another device: unwraps the server key with [passphrase].
  Future<AccountJournalKey> unlock(String passphrase) async {
    final now = _now();
    if (now < _blockedUntil) {
      throw JournalUnlockThrottled(Duration(milliseconds: _blockedUntil - now));
    }
    final env = await fetch();
    if (env == null) throw const CloudError(404, 'not_found');
    final kek = await _kdf(passphrase, env.kdf);
    final Uint8List key;
    try {
      key = JournalCipher(kek)
          .decrypt(env.wrappedKey, _wrapAad(env.keyVersion));
    } on JournalDecryptError {
      _failures++;
      // Growing delay after repeated failures: 2, 4, 8 ... up to 60 s.
      if (_failures >= 3) {
        _blockedUntil = now + min(60, 1 << (_failures - 2)) * 1000;
      }
      throw const JournalWrongPassphrase();
    }
    _failures = 0;
    return _save(AccountJournalKey(env.keyVersion, key));
  }

  /// Same key, new passphrase. This device must hold the current key.
  Future<AccountJournalKey> changePassphrase(String passphrase) async {
    final env = await fetch();
    final mine = await current();
    if (env == null || mine == null || mine.version != env.keyVersion) {
      throw const CloudError(409, 'stale_revision');
    }
    return _store(
      passphrase,
      expectedRevision: env.revision,
      version: env.keyVersion,
      key: mine.bytes,
    );
  }

  /// Forgotten passphrase: a new key (version + 1). Cloud entries under the
  /// old key stay unreadable until a device re-uploads them.
  Future<AccountJournalKey> reset(String passphrase) async {
    final env = await fetch();
    return _store(
      passphrase,
      expectedRevision: env?.revision ?? 0,
      version: (env?.keyVersion ?? 0) + 1,
      key: _newKey(),
    );
  }

  /// Explicit user action: purges the cloud copy of the journal. Entries on
  /// devices stay; this device stops tracking their cloud revisions.
  Future<void> deleteCloud() async {
    await _require().send(
      'DELETE',
      '/v1/journal',
      idempotencyKey: CloudApi.newKey(),
    );
    _db.execute("DELETE FROM sync_shadow WHERE entity = 'journal_entry'");
    _db.execute("DELETE FROM outbox WHERE entity = 'journal_entry'");
    _db.execute('DELETE FROM journal_inbox');
  }

  /// Forgets the key on this device (sign-out, workspace deletion).
  Future<void> forget() async {
    _db.execute('DELETE FROM journal_sync_key');
    await _keys.delete(keyId(workspaceId));
  }

  Future<AccountJournalKey> _store(
    String passphrase, {
    required int expectedRevision,
    required int version,
    required Uint8List key,
  }) async {
    if (passphrase.characters < minPassphrase) {
      throw const JournalPassphraseTooShort();
    }
    final params = JournalKdfParams(salt: _bytes(16));
    final kek = await _kdf(passphrase, params);
    final wrapped = JournalCipher(
      kek,
      random: _random,
    ).encrypt(key, _wrapAad(version));
    await _require().send(
      'PUT',
      '/v1/journal-key',
      body: {
        'expectedRevision': expectedRevision,
        'keyVersion': version,
        'kdf': params.toJson(),
        'wrappedKey': base64Encode(wrapped),
      },
      idempotencyKey: CloudApi.newKey(),
    );
    return _save(AccountJournalKey(version, key));
  }

  Future<AccountJournalKey> _save(AccountJournalKey k) async {
    await _keys.write(keyId(workspaceId), k.bytes);
    _db.execute('DELETE FROM journal_sync_key');
    _db.execute('INSERT INTO journal_sync_key(key_version) VALUES (?)', [
      k.version,
    ]);
    return k;
  }

  CloudSession _require() {
    final s = _session;
    if (s == null) throw const CloudError(0, 'offline');
    return s;
  }

  Uint8List _newKey() => _bytes(32);

  Uint8List _bytes(int n) =>
      Uint8List.fromList(List<int>.generate(n, (_) => _random.nextInt(256)));

  static Uint8List _wrapAad(int version) =>
      Uint8List.fromList(utf8.encode('mf-journal-key|v$version'));
}

extension on String {
  int get characters => runes.length;
}

/// `JournalKeyEnvelope` of the contract (doc 46 Journal sync).
class JournalKeyEnvelope {
  const JournalKeyEnvelope({
    required this.keyVersion,
    required this.revision,
    required this.kdf,
    required this.wrappedKey,
  });

  final int keyVersion;
  final int revision;
  final JournalKdfParams kdf;
  final Uint8List wrappedKey;

  static JournalKeyEnvelope fromJson(Map<String, Object?> j) =>
      JournalKeyEnvelope(
        keyVersion: (j['keyVersion']! as num).toInt(),
        revision: (j['revision']! as num).toInt(),
        kdf: JournalKdfParams.fromJson(
          (j['kdf']! as Map).cast<String, Object?>(),
        ),
        wrappedKey: base64Decode(j['wrappedKey']! as String),
      );
}
