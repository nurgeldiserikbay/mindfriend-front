import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../db/migration_runner.dart';
import '../db/migrations.dart';
import 'key_store.dart';
import 'workspace_registry.dart';

/// An open, migrated, encrypted workspace database.
class LocalDatabase {
  LocalDatabase._(this.workspaceId, this.db, this.journalKey);

  final String workspaceId;
  final Database db;

  /// Separate key for journal field encryption (proposed ADR-28). Null when
  /// entries exist but the key is gone: the journal is locked, never reset.
  final Uint8List? journalKey;
  bool _closed = false;

  bool get isClosed => _closed;

  void close() {
    if (_closed) return;
    _closed = true;
    db.close();
  }
}

sealed class OpenResult {
  const OpenResult();
}

/// No workspace yet: first launch, onboarding required.
class NoWorkspace extends OpenResult {
  const NoWorkspace();
}

class Opened extends OpenResult {
  const Opened(this.database);
  final LocalDatabase database;
}

/// L05: database exists but its key is missing or wrong. Never reset.
class KeyUnavailable extends OpenResult {
  const KeyUnavailable(this.workspaceId);
  final String workspaceId;
}

/// Registry points at a database file that no longer exists. Never recreated
/// silently, because that would look like data loss to the user.
class DatabaseMissing extends OpenResult {
  const DatabaseMissing(this.workspaceId);
  final String workspaceId;
}

/// L04: migration failed; database left untouched at its last good version.
class MigrationFailed extends OpenResult {
  const MigrationFailed(this.workspaceId, this.error);
  final String workspaceId;
  final MigrationException error;
}

/// Owns local workspaces (doc 28 Local isolation): one encrypted database per
/// workspace, random UUID, key in OS keystore, at most one open at a time.
class WorkspaceManager {
  WorkspaceManager({
    required this.registry,
    required this.keyStore,
    int Function()? now,
    List<Migration>? migrations,
    Uuid? uuid,
  }) : now = now ?? (() => DateTime.now().toUtc().millisecondsSinceEpoch),
       migrations = migrations ?? appMigrations,
       _uuid = uuid ?? const Uuid();

  final WorkspaceRegistry registry;
  final KeyStore keyStore;
  final int Function() now;
  final List<Migration> migrations;
  final Uuid _uuid;

  LocalDatabase? _open;

  LocalDatabase? get current => _open;

  Future<OpenResult> openCurrent() async {
    final state = await registry.load();
    final id = state.current;
    if (id == null) return const NoWorkspace();
    return _openExisting(id);
  }

  /// Creates a guest workspace and makes it current. Closes any open one
  /// first so projections from another workspace cannot leak (L06).
  Future<LocalDatabase> createGuest() => _create('guest', null);

  /// Separate encrypted workspace for a cloud account (doc 28: one database
  /// per guest/account workspace). Guest data is never moved into it except
  /// by explicit import (doc 27 Guest import).
  Future<LocalDatabase> createAccount(String accountId) =>
      _create('account', accountId);

  /// The local workspace already bound to [accountId], if any.
  Future<WorkspaceEntry?> accountWorkspace(String accountId) async {
    final state = await registry.load();
    for (final w in state.workspaces) {
      if (w.kind == 'account' && w.accountId == accountId) return w;
    }
    return null;
  }

  Future<LocalDatabase> _create(String kind, String? accountId) async {
    close();
    final id = _uuid.v4();
    final key = generateDatabaseKey();
    await keyStore.write(id, key);
    final stored = await keyStore.read(id);
    if (stored == null) {
      throw StateError('key store did not persist the workspace key');
    }
    final db = _openEncrypted(id, stored);
    try {
      MigrationRunner(migrations, now: now).migrate(db);
      db.execute(
        'INSERT INTO workspace(id, kind, account_id, schema_version) VALUES (?, ?, ?, ?)',
        [id, kind, accountId, migrations.last.version],
      );
      db.execute(
        'INSERT INTO safety_control(id, disable_epoch, hold, hold_epoch, updated_at) VALUES (1, 0, 0, 0, ?)',
        [now()],
      );
      if (accountId != null) {
        db.execute(
          'INSERT INTO sync_state(id, cursor, account_id, last_success) VALUES (1, NULL, ?, NULL)',
          [accountId],
        );
      }
    } catch (_) {
      db.close();
      rethrow;
    }
    final journalKey = await _loadJournalKey(id, db);
    final state = await registry.load();
    await registry.save(
      RegistryState(
        current: id,
        workspaces: [
          ...state.workspaces,
          WorkspaceEntry(id: id, kind: kind, accountId: accountId),
        ],
      ),
    );
    return _open = LocalDatabase._(id, db, journalKey);
  }

  Future<OpenResult> switchTo(String workspaceId) async {
    close();
    final state = await registry.load();
    if (!state.workspaces.any((w) => w.id == workspaceId)) {
      throw ArgumentError.value(
        workspaceId,
        'workspaceId',
        'unknown workspace',
      );
    }
    await registry.save(
      RegistryState(current: workspaceId, workspaces: state.workspaces),
    );
    return _openExisting(workspaceId);
  }

  /// Runs [read] on another local workspace without making it current
  /// (explicit guest import, doc 27). Null when it cannot be opened.
  Future<T?> readOther<T>(
    String workspaceId,
    T Function(Database db) read,
  ) async {
    if (workspaceId == _open?.workspaceId) return read(_open!.db);
    if (!registry.databaseFile(workspaceId).existsSync()) return null;
    final key = await keyStore.read(workspaceId);
    if (key == null) return null;
    final Database db;
    try {
      db = _openEncrypted(workspaceId, key);
    } on SqliteException {
      return null;
    }
    try {
      return read(db);
    } finally {
      db.close();
    }
  }

  void close() {
    _open?.close();
    _open = null;
  }

  /// U17 local deletion: closes the workspace, removes its database files
  /// and keys and forgets it. Irreversible; the caller confirms first.
  /// For an account workspace this removes only the local copy; cloud data
  /// is deleted separately (account deletion).
  Future<void> deleteCurrent() async {
    final state = await registry.load();
    final id = state.current;
    if (id == null) return;
    close();
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      final f = File('${registry.databaseFile(id).path}$suffix');
      if (f.existsSync()) f.deleteSync();
    }
    await keyStore.delete(id);
    await keyStore.delete(journalKeyId(id));
    await keyStore.delete('$id.journal-sync');
    await keyStore.delete('$id.cloud');
    await registry.save(
      RegistryState(
        current: null,
        workspaces: [
          for (final w in state.workspaces)
            if (w.id != id) w,
        ],
      ),
    );
  }

  Future<OpenResult> _openExisting(String id) async {
    close();
    if (!registry.databaseFile(id).existsSync()) return DatabaseMissing(id);
    final key = await keyStore.read(id);
    if (key == null) return KeyUnavailable(id);
    final Database db;
    try {
      db = _openEncrypted(id, key);
    } on SqliteException {
      return KeyUnavailable(id);
    }
    try {
      MigrationRunner(migrations, now: now).migrate(db);
      db.execute('UPDATE workspace SET schema_version = ?', [
        migrations.last.version,
      ]);
    } on MigrationException catch (e) {
      db.close();
      return MigrationFailed(id, e);
    }
    final journalKey = await _loadJournalKey(id, db);
    return Opened(_open = LocalDatabase._(id, db, journalKey));
  }

  static String journalKeyId(String workspaceId) => '$workspaceId.journal';

  /// Creates the journal key only while the journal is empty, so a lost key
  /// can never make old entries look deleted (U14: no reset).
  Future<Uint8List?> _loadJournalKey(String id, Database db) async {
    final existing = await keyStore.read(journalKeyId(id));
    if (existing != null) return existing;
    final hasEntries = db
        .select('SELECT 1 FROM journal_entry LIMIT 1')
        .isNotEmpty;
    if (hasEntries) return null;
    await keyStore.write(journalKeyId(id), generateDatabaseKey());
    return keyStore.read(journalKeyId(id));
  }

  Database _openEncrypted(String id, Uint8List key) {
    final db = sqlite3.open(registry.databaseFile(id).path);
    try {
      final hex = key.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      db.execute("PRAGMA hexkey = '$hex'");
      // Fails with SQLITE_NOTADB if the key is wrong.
      db.select('SELECT count(*) FROM sqlite_master');
      db.execute('PRAGMA foreign_keys = ON');
      return db;
    } catch (_) {
      db.close();
      rethrow;
    }
  }
}
