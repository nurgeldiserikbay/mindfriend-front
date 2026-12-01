import 'package:sqlite3/sqlite3.dart';

import 'migrations.dart';

enum MigrationFailure {
  /// Recorded checksum differs from the shipped migration.
  checksumMismatch,

  /// Database was written by a newer app version.
  futureSchema,

  /// A migration statement failed; the transaction was rolled back.
  statementFailed,

  /// foreign_key_check or integrity_check reported problems.
  integrityFailed,
}

class MigrationException implements Exception {
  MigrationException(this.failure, this.message, {this.version});

  final MigrationFailure failure;
  final String message;
  final int? version;

  @override
  String toString() =>
      'MigrationException(${failure.name}, v$version): $message';
}

/// Applies forward migrations, each in its own transaction, recording
/// checksums. On failure the database is left at the last good version and
/// nothing is deleted (doc 28: L04 interrupted migration).
class MigrationRunner {
  MigrationRunner(this.migrations, {required this.now});

  final List<Migration> migrations;
  final int Function() now;

  /// Returns the schema version after migration.
  int migrate(Database db) {
    db.execute('PRAGMA foreign_keys = ON');
    final applied = _appliedChecksums(db);
    final known = {for (final m in migrations) m.version: m};

    for (final entry in applied.entries) {
      final migration = known[entry.key];
      if (migration == null) {
        throw MigrationException(
          MigrationFailure.futureSchema,
          'database has schema version ${entry.key} unknown to this build',
          version: entry.key,
        );
      }
      if (migration.checksum != entry.value) {
        throw MigrationException(
          MigrationFailure.checksumMismatch,
          'recorded checksum differs for version ${entry.key}',
          version: entry.key,
        );
      }
    }

    var current = applied.keys.fold<int>(0, (a, b) => a > b ? a : b);
    for (final migration in migrations) {
      if (migration.version <= current) continue;
      _apply(db, migration);
      current = migration.version;
    }
    _checkIntegrity(db, current);
    return current;
  }

  void _apply(Database db, Migration migration) {
    db.execute('BEGIN IMMEDIATE');
    try {
      db.execute(migration.sql);
      db.execute(
        'INSERT INTO migration_history(version, checksum, applied_at) VALUES (?, ?, ?)',
        [migration.version, migration.checksum, now()],
      );
      final violations = db.select('PRAGMA foreign_key_check');
      if (violations.isNotEmpty) {
        throw MigrationException(
          MigrationFailure.integrityFailed,
          'foreign_key_check reported ${violations.length} rows',
          version: migration.version,
        );
      }
      db.execute('COMMIT');
    } on MigrationException {
      db.execute('ROLLBACK');
      rethrow;
    } on SqliteException catch (e) {
      db.execute('ROLLBACK');
      throw MigrationException(
        MigrationFailure.statementFailed,
        // Error text from SQLite contains no user data at this point.
        e.message,
        version: migration.version,
      );
    }
  }

  void _checkIntegrity(Database db, int version) {
    final result = db.select('PRAGMA integrity_check');
    if (result.length != 1 || result.first.values.first != 'ok') {
      throw MigrationException(
        MigrationFailure.integrityFailed,
        'integrity_check failed',
        version: version,
      );
    }
  }

  static Map<int, String> _appliedChecksums(Database db) {
    final exists = db.select(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'migration_history'",
    );
    if (exists.isEmpty) return const {};
    return {
      for (final row in db.select(
        'SELECT version, checksum FROM migration_history',
      ))
        row['version'] as int: row['checksum'] as String,
    };
  }
}
