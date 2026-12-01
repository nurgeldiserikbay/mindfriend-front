import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/engine/scheduler.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/program_repository.dart';
import 'package:mindfriend/data/review_repository.dart';
import 'package:mindfriend/data/safety_repository.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/fixtures.dart';
import 'db_test_utils.dart';

const _zone = 'Asia/Almaty';
final _today = LocalDate(2026, 12, 1);

void main() {
  late WorkspaceManager manager;
  late Database db;
  late ProgramRepository programs;
  late SafetyRepository safety;

  setUp(() async {
    location(_zone);
    manager = testManager();
    db = (await manager.createGuest()).db;
    int now() => DateTime.utc(2026, 12, 1, 5).millisecondsSinceEpoch;
    programs = ProgramRepository(
      db,
      catalog: loadCatalog(),
      now: now,
      publicBuild: false,
    )..installCatalog();
    safety = SafetyRepository(db, programs: programs, now: now);
  });
  tearDown(() => manager.close());

  EnrollmentView enrollWithTask() {
    final e = programs.enroll(
      programId: 'P02',
      withBaseline: false,
      today: _today,
      timezone: _zone,
    );
    programs.generateToday(today: _today);
    return e;
  }

  HoldState activate([String op = 'a1']) => safety.activate(
    operationId: op,
    source: DangerSignal.sigA,
    today: _today,
  );

  test('HOLD-01/HOLD-09 activation pauses program, cancels tasks, '
      'expires proposals, projects to enrollment', () {
    final e = enrollWithTask();
    final reviews = ReviewRepository(db, programs: programs, now: () => 1);
    final p = reviews.createProposal(e, reviews.decide(e, _today));
    final s = activate();
    expect([s.active, s.epoch], [true, 1]);
    final after = programs.enrollment(e.id)!;
    expect(after.state, EnrollmentState.paused);
    expect(programs.occurrencesOn(_today).single.status, 'cancelled');
    expect(reviews.proposal(p.id)!.status, 'expired');
    final row = db.select(
      'SELECT safety_hold, hold_epoch FROM enrollment WHERE id = ?',
      [e.id],
    ).single;
    expect([row['safety_hold'], row['hold_epoch']], [1, 1]);
    expect(
      db.select(
        "SELECT to_value FROM enrollment_transition WHERE kind = 'cause'",
      ),
      [
        {'to_value': 'paused_by_hold'},
      ],
    );
  });

  test('HOLD-02 exact retry changes nothing; a new signal bumps epoch', () {
    activate('same');
    activate('same');
    expect(safety.state.epoch, 1);
    activate('other');
    expect(safety.state.epoch, 2);
  });

  test('HOLD-03 release without confirmation rejected', () {
    activate();
    expect(
      () =>
          safety.release(operationId: 'r', confirmed: false, expectedEpoch: 1),
      throwsA(
        isA<ReleaseRejected>().having(
          (e) => e.reason,
          'reason',
          ReleaseRejection.confirmationRequired,
        ),
      ),
    );
    expect(safety.state.active, isTrue);
  });

  test('HOLD-04/UX23 release leaves program paused; resume is separate', () {
    final e = enrollWithTask();
    activate();
    expect(() => programs.resume(e.id), throwsA(isA<SafetyHoldActive>()));
    safety.release(operationId: 'r', confirmed: true, expectedEpoch: 1);
    expect(safety.state.active, isFalse);
    expect(programs.enrollment(e.id)!.state, EnrollmentState.paused);
    programs.resume(e.id);
    expect(programs.enrollment(e.id)!.state, EnrollmentState.active);
  });

  test('HOLD-05 activation after the user saw the screen wins', () {
    activate('first');
    final seen = safety.state.epoch;
    activate('second');
    expect(
      () => safety.release(
        operationId: 'r',
        confirmed: true,
        expectedEpoch: seen,
      ),
      throwsA(
        isA<ReleaseRejected>().having(
          (e) => e.reason,
          'reason',
          ReleaseRejection.staleEpoch,
        ),
      ),
    );
    expect(safety.state.active, isTrue);
  });

  test('HOLD-10 hold without a program blocks enrollment, nothing queued', () {
    activate();
    expect(
      () => programs.enroll(
        programId: 'P01',
        withBaseline: false,
        today: _today,
        timezone: _zone,
      ),
      throwsA(isA<SafetyHoldActive>()),
    );
    expect(db.select('SELECT * FROM hold_outbox'), isEmpty);
    expect(db.select('SELECT * FROM outbox'), isEmpty);
  });

  test('HOLD-12 stopping the program keeps the workspace hold', () {
    final e = enrollWithTask();
    activate();
    programs.stop(e.id, today: _today);
    expect(safety.state.active, isTrue);
    expect(programs.currentEnrollment(), isNull);
  });

  test('baseline program is paused too and resumes to baseline', () {
    final e = programs.enroll(
      programId: 'P01',
      withBaseline: true,
      today: _today,
      timezone: _zone,
    );
    activate();
    safety.release(operationId: 'r', confirmed: true, expectedEpoch: 1);
    programs.resume(e.id);
    expect(programs.enrollment(e.id)!.state, EnrollmentState.baseline);
  });

  test('release when not held is rejected', () {
    expect(
      () => safety.release(operationId: 'r', confirmed: true, expectedEpoch: 0),
      throwsA(isA<ReleaseRejected>()),
    );
  });

  test('history holds no free text', () {
    activate();
    final row = db.select('SELECT * FROM safety_operation').single;
    expect(row.keys.toSet(), {
      'operation_id',
      'action',
      'source',
      'hold_epoch',
      'occurred_at',
    });
    expect(row['source'], 'sig_a');
  });
}
