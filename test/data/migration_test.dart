import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/data/db/migration_runner.dart';
import 'package:mindfriend/data/db/migrations.dart';
import 'package:sqlite3/sqlite3.dart';

int _now() => 1000;

Set<String> _tables(Database db) => {
  for (final r in db.select(
    "SELECT name FROM sqlite_master WHERE type = 'table'",
  ))
    r['name'] as String,
};

void main() {
  late Database db;
  setUp(() => db = sqlite3.openInMemory());
  tearDown(() => db.close());

  test('V1 creates every logical table from doc 28 / sqlite-draft', () {
    expect(
      MigrationRunner(appMigrations, now: _now).migrate(db),
      latestSchemaVersion,
    );
    expect(
      _tables(db),
      containsAll(<String>[
        'workspace',
        'enrollment',
        'goal',
        'content_package',
        'program_card',
        'task_occurrence',
        'task_event',
        'observation',
        'check_in',
        'journal_entry',
        'proposal',
        'consent',
        'restriction_rule',
        'safety_control',
        'safety_resource',
        'notification_job',
        'outbox',
        'hold_outbox',
        'sync_state',
        'tombstone',
        'migration_history',
        'snapshot_stage',
        'snapshot_stage_item',
        'app_setting',
      ]),
    );
    final history = db.select(
      'SELECT version, checksum FROM migration_history ORDER BY version',
    );
    expect(
      history.map((r) => r['checksum']),
      appMigrations.map((m) => m.checksum),
    );
  });

  test('re-running is a no-op', () {
    final runner = MigrationRunner(appMigrations, now: _now);
    runner.migrate(db);
    runner.migrate(db);
    expect(
      db.select('SELECT count(*) AS n FROM migration_history').single['n'],
      appMigrations.length,
    );
  });

  test('L04 interrupted migration rolls back and preserves data', () {
    MigrationRunner(appMigrations, now: _now).migrate(db);
    db.execute("INSERT INTO app_setting VALUES ('locale', 'kk', 1)");
    final broken = [
      ...appMigrations,
      Migration(latestSchemaVersion + 1, 'broken', '''
        CREATE TABLE added_in_v2(x INTEGER);
        INSERT INTO app_setting VALUES ('locale', 'en', 2);
      '''), // duplicate primary key fails after the CREATE
    ];
    expect(
      () => MigrationRunner(broken, now: _now).migrate(db),
      throwsA(
        isA<MigrationException>()
            .having(
              (e) => e.failure,
              'failure',
              MigrationFailure.statementFailed,
            )
            .having((e) => e.version, 'version', latestSchemaVersion + 1),
      ),
    );
    expect(_tables(db), isNot(contains('added_in_v2')));
    expect(
      db.select('SELECT max(version) AS v FROM migration_history').single['v'],
      latestSchemaVersion,
    );
    expect(
      db
          .select("SELECT value FROM app_setting WHERE key='locale'")
          .single['value'],
      'kk',
    );
  });

  test('checksum mismatch is detected and nothing is applied', () {
    MigrationRunner(appMigrations, now: _now).migrate(db);
    db.execute(
      "UPDATE migration_history SET checksum = 'tampered' WHERE version = 1",
    );
    expect(
      () => MigrationRunner(appMigrations, now: _now).migrate(db),
      throwsA(
        isA<MigrationException>().having(
          (e) => e.failure,
          'failure',
          MigrationFailure.checksumMismatch,
        ),
      ),
    );
  });

  test('database from a newer build is refused, not downgraded', () {
    MigrationRunner(appMigrations, now: _now).migrate(db);
    db.execute("INSERT INTO migration_history VALUES (99, 'x', 1)");
    expect(
      () => MigrationRunner(appMigrations, now: _now).migrate(db),
      throwsA(
        isA<MigrationException>().having(
          (e) => e.failure,
          'failure',
          MigrationFailure.futureSchema,
        ),
      ),
    );
  });

  group('contract constraints are enforced', () {
    setUp(() {
      MigrationRunner(appMigrations, now: _now).migrate(db);
      db.execute(
        "INSERT INTO content_package VALUES ('P01','0.1.0','ru','h','s',9999999999999,0)",
      );
    });

    void enroll(String id, String state) => db.execute(
      "INSERT INTO enrollment(id,program_id,version,locale,state,safety_hold,timezone,revision) "
      "VALUES (?, 'P01','0.1.0','ru', ?, 0, 'Asia/Almaty', 1)",
      [id, state],
    );

    test('foreign keys on: occurrence without enrollment rejected', () {
      expect(
        () => db.execute(
          "INSERT INTO task_occurrence(id,enrollment_id,card_id,program_id,version,locale,sequence,local_date,timezone,revision) "
          "VALUES ('o1','missing','P01-T01','P01','0.1.0','ru',1,'2026-12-01','Asia/Almaty',1)",
        ),
        throwsA(isA<SqliteException>()),
      );
    });

    test('C05/BR-02 one nonterminal enrollment, paused included', () {
      enroll('e1', 'paused');
      expect(() => enroll('e2', 'active'), throwsA(isA<SqliteException>()));
      enroll('e3', 'stopped');
    });

    test('WR-04 weekly review measures reject 5', () {
      expect(
        () => db.execute(
          "INSERT INTO check_in VALUES ('Asia/Almaty','c1','perceived_burden',5,'2026-12-01',1)",
        ),
        throwsA(isA<SqliteException>()),
      );
      db.execute(
        "INSERT INTO check_in VALUES ('Asia/Almaty','c2','wellbeing_change',4,'2026-12-01',1)",
      );
    });

    test('OBS-01/02 missing coverage iff null value', () {
      expect(
        () => db.execute(
          "INSERT INTO observation VALUES ('Asia/Almaty','o1','manual','tasks_started','s','2026-12-01','missing',3,1)",
        ),
        throwsA(isA<SqliteException>()),
      );
      expect(
        () => db.execute(
          "INSERT INTO observation VALUES ('Asia/Almaty','o2','manual','tasks_started','s','2026-12-01','full',NULL,1)",
        ),
        throwsA(isA<SqliteException>()),
      );
    });
  });
}
