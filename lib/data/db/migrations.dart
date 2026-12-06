import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'schema_v1.g.dart';

/// A forward-only, transactional schema migration (doc 28 Migration).
class Migration {
  const Migration(this.version, this.name, this.sql);

  final int version;
  final String name;
  final String sql;

  String get checksum => sha256.convert(utf8.encode(sql)).toString();
}

/// App-only tables that are not part of the shared contract. Kept separate
/// so contract drift is visible in review.
const String _appTablesV1 = r'''
CREATE TABLE app_setting(key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at INTEGER NOT NULL);
''';

/// Plan settings the engine needs (doc 23 inputs: stage, cap 0..3,
/// availability, quiet hours, baseline start). Not in the shared contract yet;
/// tracked as a contract gap for doc 36.
const String _planTablesV2 = r'''
CREATE TABLE enrollment_plan(
  enrollment_id TEXT PRIMARY KEY REFERENCES enrollment(id),
  stage TEXT NOT NULL CHECK(stage IN ('selection','practice','consolidation','maintenance')),
  task_cap INTEGER NOT NULL CHECK(task_cap BETWEEN 0 AND 3),
  available_start INTEGER NOT NULL CHECK(available_start BETWEEN 0 AND 1439),
  available_end INTEGER NOT NULL CHECK(available_end BETWEEN 1 AND 1440 AND available_end > available_start),
  quiet_start INTEGER NOT NULL CHECK(quiet_start BETWEEN 0 AND 1439),
  quiet_end INTEGER NOT NULL CHECK(quiet_end BETWEEN 0 AND 1439),
  start_local_date TEXT NOT NULL,
  baseline_start_local_date TEXT,
  revision INTEGER NOT NULL CHECK(revision > 0)
);
CREATE TABLE enrollment_transition(
  id TEXT PRIMARY KEY,
  enrollment_id TEXT NOT NULL REFERENCES enrollment(id),
  kind TEXT NOT NULL,
  from_value TEXT,
  to_value TEXT NOT NULL,
  occurred_at INTEGER NOT NULL
);
CREATE INDEX occurrence_enrollment_date ON task_occurrence(enrollment_id, local_date);
''';

/// Resume target after pause (doc 20: resume to prior state).
const String _pauseV3 = r'''
ALTER TABLE enrollment_plan ADD COLUMN paused_from TEXT CHECK(paused_from IS NULL OR paused_from IN ('baseline','active','maintenance'));
''';

/// Local safety hold operations (docs 45, 54): idempotency for activation
/// and release, plus a minimal history. No narrative or free text is stored.
const String _safetyV4 = r'''
CREATE TABLE safety_operation(
  operation_id TEXT PRIMARY KEY,
  action TEXT NOT NULL CHECK(action IN ('activate','release')),
  source TEXT CHECK(source IS NULL OR source IN ('sig_a','sig_b')),
  hold_epoch INTEGER NOT NULL CHECK(hold_epoch >= 0),
  occurred_at INTEGER NOT NULL
);
''';

/// Reminder-mode restriction windows (doc 25). The shared `restriction_rule`
/// lacks schedule, timezone and the end-reminder choice (contract gap C29);
/// they live in `schedule` JSON. Rule reminders have their own job table
/// because `notification_job` references task occurrences.
const String _restrictionsV5 = r'''
ALTER TABLE restriction_rule ADD COLUMN schedule TEXT;
CREATE TABLE rule_reminder_job(
  id TEXT PRIMARY KEY,
  rule_id TEXT NOT NULL REFERENCES restriction_rule(id),
  revision INTEGER NOT NULL,
  scheduled_at INTEGER NOT NULL,
  status TEXT NOT NULL CHECK(status IN ('pending','scheduled','cancelled','failed'))
);
''';

/// Last accepted signed catalog release (S5-02c): rollback protection.
/// Gap C59: not in the shared SQLite draft.
const String _catalogV6 = r'''
CREATE TABLE catalog_state(
  singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
  sequence INTEGER NOT NULL CHECK(sequence > 0),
  key_id TEXT NOT NULL,
  issued_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  applied_at INTEGER NOT NULL
);
''';

/// Cloud sync bookkeeping (S4-05b): per entity, the local revision last
/// reconciled with the server, the server revision, and the last server
/// payload (kept to resolve a conflict). Not in the shared SQLite draft.
const String _syncV7 = r'''
CREATE TABLE sync_shadow(
  entity TEXT NOT NULL CHECK(entity IN ('observation','check_in')),
  id TEXT NOT NULL,
  local_revision INTEGER NOT NULL CHECK(local_revision >= 0),
  server_revision INTEGER NOT NULL CHECK(server_revision >= 0),
  remote_payload TEXT,
  PRIMARY KEY(entity, id)
);
''';

/// Program sync (C24/C64): the outbox gains lifecycle transitions and the
/// shadow tracks enrollments, transitions, task creations and task events.
/// SQLite cannot change a CHECK, so both tables are rebuilt in order.
const String _programSyncV8 = r'''
CREATE TABLE outbox_v8(operation_id TEXT PRIMARY KEY, entity TEXT NOT NULL CHECK(entity IN ('goal','enrollment','enrollment_transition','task_create','task_event','observation','check_in','journal_entry')), base_revision INTEGER NOT NULL CHECK(base_revision>=0), payload TEXT NOT NULL, purpose TEXT NOT NULL, status TEXT NOT NULL CHECK(status IN ('pending','sending','conflict')));
INSERT INTO outbox_v8 SELECT operation_id, entity, base_revision, payload, purpose, status FROM outbox ORDER BY rowid;
DROP TABLE outbox;
ALTER TABLE outbox_v8 RENAME TO outbox;
CREATE TABLE sync_shadow_v8(
  entity TEXT NOT NULL CHECK(entity IN ('observation','check_in','enrollment','enrollment_transition','task_create','task_event')),
  id TEXT NOT NULL,
  local_revision INTEGER NOT NULL CHECK(local_revision >= 0),
  server_revision INTEGER NOT NULL CHECK(server_revision >= 0),
  remote_payload TEXT,
  PRIMARY KEY(entity, id)
);
INSERT INTO sync_shadow_v8 SELECT * FROM sync_shadow;
DROP TABLE sync_shadow;
ALTER TABLE sync_shadow_v8 RENAME TO sync_shadow;
''';

/// Journal sync (ADR-29): the shadow tracks journal entries; the account
/// journal key version this device holds (the key is in the OS keystore);
/// received entries waiting for the key or their task.
const String _journalSyncV9 = r'''
CREATE TABLE sync_shadow_v9(
  entity TEXT NOT NULL CHECK(entity IN ('observation','check_in','enrollment','enrollment_transition','task_create','task_event','journal_entry')),
  id TEXT NOT NULL,
  local_revision INTEGER NOT NULL CHECK(local_revision >= 0),
  server_revision INTEGER NOT NULL CHECK(server_revision >= 0),
  remote_payload TEXT,
  PRIMARY KEY(entity, id)
);
INSERT INTO sync_shadow_v9 SELECT * FROM sync_shadow;
DROP TABLE sync_shadow;
ALTER TABLE sync_shadow_v9 RENAME TO sync_shadow;
CREATE TABLE journal_sync_key(key_version INTEGER NOT NULL CHECK(key_version > 0));
CREATE TABLE journal_inbox(
  id TEXT PRIMARY KEY,
  revision INTEGER NOT NULL CHECK(revision > 0),
  key_version INTEGER NOT NULL CHECK(key_version > 0),
  ciphertext BLOB NOT NULL
);
''';

/// Content keys revoked by an accepted signed release (INF07, ADR-30): a
/// release signed with one of them is refused for good, whatever its
/// sequence. Not in the shared SQLite draft (gap C59).
const String _revokedKeysV10 = r'''
CREATE TABLE catalog_revoked_key(
  key_id TEXT PRIMARY KEY,
  revoked_by_sequence INTEGER NOT NULL CHECK(revoked_by_sequence > 0),
  recorded_at INTEGER NOT NULL
);
''';

/// Ordered list of all migrations. Never edit an entry after release; append.
final List<Migration> appMigrations = List.unmodifiable([
  const Migration(
    1,
    'reference schema + app settings',
    '$schemaV1ReferenceSql\n$_appTablesV1',
  ),
  const Migration(2, 'enrollment plan and transitions', _planTablesV2),
  const Migration(3, 'pause resume target', _pauseV3),
  const Migration(4, 'safety hold operations', _safetyV4),
  const Migration(5, 'restriction schedules', _restrictionsV5),
  const Migration(6, 'signed catalog state', _catalogV6),
  const Migration(7, 'sync shadow', _syncV7),
  const Migration(8, 'program sync', _programSyncV8),
  const Migration(9, 'journal sync', _journalSyncV9),
  const Migration(10, 'revoked content keys', _revokedKeysV10),
]);

int get latestSchemaVersion => appMigrations.last.version;
