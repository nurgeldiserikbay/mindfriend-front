import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/engine/progress.dart';
import 'package:mindfriend/core/engine/scheduler.dart';
import 'package:mindfriend/core/engine/task_transitions.dart';
import 'package:mindfriend/core/engine/weekly_review.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/program_repository.dart';
import 'package:mindfriend/data/review_repository.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';

import '../core/fixtures.dart';
import 'db_test_utils.dart';

const _zone = 'Asia/Almaty';
final _start = LocalDate(2026, 12, 1);
int _at(LocalDate d, [int hourUtc = 5]) =>
    DateTime.utc(d.year, d.month, d.day, hourUtc).millisecondsSinceEpoch;

void main() {
  late WorkspaceManager manager;
  late ProgramRepository programs;
  late ReviewRepository reviews;
  late int clock;

  setUp(() async {
    location(_zone);
    clock = _at(_start);
    manager = testManager();
    final ws = await manager.createGuest();
    programs = ProgramRepository(
      ws.db,
      catalog: loadCatalog(),
      now: () => clock,
      publicBuild: false,
    )..installCatalog();
    reviews = ReviewRepository(ws.db, programs: programs, now: () => clock);
  });
  tearDown(() => manager.close());

  EnrollmentView enroll({bool baseline = false, int cap = 2}) {
    final e = programs.enroll(
      programId: 'P02',
      withBaseline: baseline,
      today: _start,
      timezone: _zone,
    );
    programs.setTaskCap(e.id, cap);
    return programs.enrollment(e.id)!;
  }

  test('WR-04 check-in 5 rejected; WR-05 correction replaces by revision', () {
    expect(
      () => reviews.recordCheckIn(
        'perceived_burden',
        5,
        date: _start,
        timezone: _zone,
      ),
      throwsRangeError,
    );
    reviews.recordCheckIn('perceived_burden', 1, date: _start, timezone: _zone);
    reviews.recordCheckIn('perceived_burden', 4, date: _start, timezone: _zone);
    final rows = manager.current!.db.select(
      "SELECT value, revision FROM check_in WHERE measure = 'perceived_burden'",
    );
    expect(rows.single['value'], 4);
    expect(rows.single['revision'], 2);
    expect(
      reviews.latestCheckIn('perceived_burden', _start.addDays(-6), _start),
      4,
    );
  });

  test('MET-06/OBS-10 unknown observation stored as missing, not zero', () {
    reviews.recordObservation(
      'tasks_started',
      null,
      date: _start,
      timezone: _zone,
    );
    final row = manager.current!.db
        .select('SELECT coverage, value FROM observation')
        .single;
    expect(row['coverage'], 'missing');
    expect(row['value'], isNull);
  });

  test('OBS-03/04 bounds: negative and beyond DST day length rejected; MET-03 fractional count', () {
    expect(
      () => reviews.recordObservation(
        'screen_minutes',
        -1,
        date: _start,
        timezone: _zone,
      ),
      throwsRangeError,
    );
    // Europe/Berlin spring-forward day is 23h = 1380 min.
    location('Europe/Berlin');
    final dst = LocalDate(2026, 3, 29);
    expect(
      () => reviews.recordObservation(
        'screen_minutes',
        1381,
        date: dst,
        timezone: 'Europe/Berlin',
      ),
      throwsRangeError,
    );
    reviews.recordObservation(
      'screen_minutes',
      1380,
      date: dst,
      timezone: 'Europe/Berlin',
    );
    expect(
      () => reviews.recordObservation(
        'tasks_started',
        1.5,
        date: _start,
        timezone: _zone,
      ),
      throwsRangeError,
    );
  });

  test('BR-T04 no baseline → no comparison at all', () {
    final e = enroll();
    expect(
      reviews.observationComparison(e, 'tasks_started', _start.addDays(20)),
      isNull,
    );
  });

  test('baseline comparison from manual observations', () {
    final e = enroll(baseline: true);
    for (var i = 0; i < 7; i++) {
      reviews.recordObservation(
        'tasks_started',
        2,
        date: _start.addDays(i),
        timezone: _zone,
      );
      reviews.recordObservation(
        'tasks_started',
        i < 5 ? 3 : null,
        date: _start.addDays(14 + i),
        timezone: _zone,
      );
    }
    final r = reviews.observationComparison(
      e,
      'tasks_started',
      _start.addDays(20),
    ) as Compared;
    expect(r.absoluteDifference, 1);
    expect(r.percentChange, closeTo(50, 1e-9));
    expect(r.current.missingDays, 2);
  });

  test(
    'review due after 7 local dates; ignoring it changes nothing (BR-T07)',
    () {
      final e = enroll();
      expect(reviews.reviewDue(e, _start.addDays(6)), isFalse);
      expect(reviews.reviewDue(e, _start.addDays(7)), isTrue);
      final before = reviews.planRevision(e.id);
      clock = _at(_start.addDays(30));
      expect(reviews.planRevision(e.id), before);
      expect(programs.enrollment(e.id)!.taskCap, 2);
    },
  );

  test('WR-01 high burden proposal accepted reduces cap atomically', () {
    final e = enroll();
    clock = _at(_start.addDays(7));
    reviews.recordCheckIn(
      'perceived_burden',
      3,
      date: _start.addDays(7),
      timezone: _zone,
    );
    final decision = reviews.decide(e, _start.addDays(7));
    final p = reviews.createProposal(e, decision);
    expect(p.reasons, [ReasonCode.highBurden]);
    expect(
      reviews.reviewDue(programs.enrollment(e.id)!, _start.addDays(7)),
      isFalse,
    );
    reviews.accept(p.id, today: _start.addDays(7));
    expect(programs.enrollment(e.id)!.taskCap, 1);
    expect(reviews.proposal(p.id)!.status, 'accepted');
  });

  test('ENG-12/BR-T08/PER-10 stale proposal after plan edit → conflict, plan unchanged', () {
    final e = enroll();
    reviews.recordCheckIn('perceived_burden', 4, date: _start, timezone: _zone);
    final p = reviews.createProposal(e, reviews.decide(e, _start));
    programs.setTaskCap(e.id, 3); // user edit after proposal
    expect(
      () => reviews.accept(p.id, today: _start),
      throwsA(isA<StaleProposal>()),
    );
    expect(programs.enrollment(e.id)!.taskCap, 3);
    expect(reviews.proposal(p.id)!.status, 'pending');
  });

  test('expired proposal cannot be accepted', () {
    final e = enroll();
    final p = reviews.createProposal(e, reviews.decide(e, _start));
    clock = _at(_start.addDays(8));
    expect(
      () => reviews.accept(p.id, today: _start.addDays(8)),
      throwsA(isA<StaleProposal>()),
    );
    expect(reviews.proposal(p.id)!.status, 'expired');
  });

  test('reject leaves plan unchanged', () {
    final e = enroll();
    reviews.recordCheckIn('wellbeing_change', 0, date: _start, timezone: _zone);
    final p = reviews.createProposal(e, reviews.decide(e, _start));
    reviews.reject(p.id);
    expect(programs.enrollment(e.id)!.taskCap, 2);
    expect(programs.enrollment(e.id)!.state, EnrollmentState.active);
  });

  test('PER-14/SIG-04 low ratings never set hold; journal not an input', () {
    final e = enroll();
    reviews.recordCheckIn('wellbeing_change', 0, date: _start, timezone: _zone);
    reviews.recordCheckIn('perceived_burden', 4, date: _start, timezone: _zone);
    reviews.decide(e, _start);
    expect(programs.safetyHold, isFalse);
  });

  test('completion summary from real events', () {
    final e = enroll(cap: 1);
    programs.generateToday(today: _start);
    final o = programs.occurrencesOn(_start).single;
    programs.tasks.apply(
      operationId: 'x',
      occurrenceId: o.id,
      type: TaskEventType.done,
      expectedRevision: o.revision,
    );
    final s = reviews.completionFor(e);
    expect([s.done, s.ended], [1, 1]);
  });
}
