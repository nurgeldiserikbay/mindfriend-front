import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/catalog/catalog.dart';
import 'package:mindfriend/core/engine/scheduler.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/program_repository.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';

import '../core/fixtures.dart';
import 'db_test_utils.dart';

final _today = LocalDate(2026, 12, 1);
const _zone = 'Asia/Almaty';

void main() {
  late WorkspaceManager manager;
  late ProgramRepository repo;
  const clock = 1764590400000;

  setUp(() async {
    location(_zone); // initialise tz data
    manager = testManager();
    final ws = await manager.createGuest();
    repo = ProgramRepository(
      ws.db,
      catalog: loadCatalog(),
      now: () => clock,
      publicBuild: false,
    );
    repo.installCatalog();
  });
  tearDown(() => manager.close());

  EnrollmentView enroll({bool baseline = false}) => repo.enroll(
    programId: 'P02',
    withBaseline: baseline,
    today: _today,
    timezone: _zone,
  );

  test(
    'catalog install is idempotent; changed bytes for same version rejected',
    () {
      repo.installCatalog();
      final db = manager.current!.db;
      expect(db.select('SELECT count(*) n FROM program_card').single['n'], 60);
      final tampered = ProgramRepository(
        db,
        catalog: ContentPackage.parse(
          loadCatalogText().replaceFirst('Выбрать одну значимую задачу', 'X'),
        ),
        now: () => clock,
        publicBuild: false,
      );
      expect(tampered.installCatalog, throwsA(isA<ContentConflict>()));
    },
  );

  test('U04 skip baseline → active with proposed defaults', () {
    final e = enroll();
    expect(e.state, EnrollmentState.active);
    expect(e.stage, Stage.selection);
    expect(e.taskCap, 1);
    expect(e.baselineStartLocalDate, isNull);
  });

  test('BR-T02 second enrollment never silently replaces the first', () {
    final first = enroll();
    expect(enroll, throwsA(isA<ExistingEnrollment>()));
    expect(repo.currentEnrollment()!.id, first.id);
  });

  test('HOLD-10 hold without program blocks new enrollment', () {
    manager.current!.db.execute(
      'UPDATE safety_control SET hold = 1, hold_epoch = 1',
    );
    expect(enroll, throwsA(isA<SafetyHoldActive>()));
    expect(repo.currentEnrollment(), isNull);
    expect(manager.current!.db.select('SELECT * FROM hold_outbox'), isEmpty);
  });

  test('invalid timezone rejected', () {
    expect(
      () => repo.enroll(
        programId: 'P02',
        withBaseline: false,
        today: _today,
        timezone: 'Mars/Base',
      ),
      throwsA(anything),
    );
  });

  test('ENG-02 repeated generation writes one occurrence', () {
    enroll();
    expect(repo.generateToday(today: _today), isA<NewTask>());
    expect(repo.generateToday(today: _today), isA<NoNewTask>());
    final list = repo.occurrencesOn(_today);
    expect(list, hasLength(1));
    expect(list.single.cardId, 'P02-T01');
    expect(list.single.intendedMinute, 18 * 60);
    expect(list.single.status, 'planned');
  });

  test('BR-T04 baseline: no tasks until the user explicitly starts them', () {
    final e = enroll(baseline: true);
    expect(e.baselineStartLocalDate, _today);
    expect(
      (repo.generateToday(today: _today.addDays(8)) as NoNewTask).reason,
      NoTaskReason.baselineObservationOnly,
    );
    repo.startTasks(e.id);
    expect(repo.generateToday(today: _today.addDays(8)), isA<NewTask>());
  });

  test(
    'stage advance requires explicit acceptance; maintenance switches state',
    () {
      final e = enroll();
      for (var i = 0; i < 3; i++) {
        repo.generateToday(today: _today.addDays(i));
      }
      expect(
        (repo.generateToday(today: _today.addDays(3)) as NoNewTask).reason,
        NoTaskReason.stageComplete,
      );
      repo.acceptNextStage(e.id);
      expect(
        (repo.generateToday(
          today: _today.addDays(3),
        ) as NewTask).occurrence.cardId,
        'P02-T04',
      );
      repo.acceptNextStage(e.id);
      repo.acceptNextStage(e.id);
      expect(repo.enrollment(e.id)!.state, EnrollmentState.maintenance);
      expect(() => repo.acceptNextStage(e.id), throwsStateError);
    },
  );

  test('BR-T21 revoked package and expired package generate nothing', () {
    enroll();
    final db = manager.current!.db;
    db.execute(
      "UPDATE content_package SET revoked = 1 WHERE program_id = 'P02'",
    );
    expect(
      (repo.generateToday(today: _today) as NoNewTask).reason,
      NoTaskReason.contentUnavailable,
    );
    db.execute(
      "UPDATE content_package SET revoked = 0, expires_at = ? WHERE program_id = 'P02'",
      [clock - 1],
    );
    expect(
      (repo.generateToday(today: _today) as NoNewTask).reason,
      NoTaskReason.contentUnavailable,
    );
  });

  test('PER-09 repeat beyond cap rejected and schedule unchanged', () {
    enroll();
    repo.generateToday(today: _today);
    expect(repo.repeatCard('P02-T01', today: _today), isNull);
    expect(repo.occurrencesOn(_today), hasLength(1));
  });

  test('transitions are recorded append-only', () {
    final e = enroll(baseline: true);
    repo.startTasks(e.id);
    final rows = manager.current!.db.select(
      "SELECT from_value, to_value FROM enrollment_transition WHERE enrollment_id = ? ORDER BY rowid",
      [e.id],
    );
    expect(rows.map((r) => '${r['from_value']}->${r['to_value']}'), [
      'null->baseline',
      'baseline->active',
    ]);
  });
}
