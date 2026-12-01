import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/catalog/catalog.dart';
import 'package:mindfriend/core/engine/scheduler.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/core/time/zoned_time.dart';

import 'fixtures.dart';

final _catalog = loadCatalog();
final _p02 = _catalog.program('P02')!;
final _today = LocalDate(2026, 12, 1);

DailyWindows _windows({int start = 18 * 60, int end = 21 * 60}) => DailyWindows(
  availableStart: start,
  availableEnd: end,
  quietStart: PlanDefaults.quietStartMinute,
  quietEnd: PlanDefaults.quietEndMinute,
);

SchedulerInput _input({
  EnrollmentState state = EnrollmentState.active,
  Stage stage = Stage.selection,
  bool hold = false,
  int cap = 1,
  bool contentUsable = true,
  DailyWindows? windows,
  String zone = 'Asia/Almaty',
  LocalDate? today,
  List<ExistingOccurrence> existing = const [],
  bool publicBuild = false,
}) => SchedulerInput(
  program: _p02,
  state: state,
  stage: stage,
  safetyHold: hold,
  taskCap: cap,
  contentUsable: contentUsable,
  windows: windows ?? _windows(),
  location: location(zone),
  today: today ?? _today,
  existing: existing,
  publicBuild: publicBuild,
);

ExistingOccurrence _occ(
  String card,
  LocalDate date, {
  int seq = 1,
  String status = 'planned',
}) => ExistingOccurrence(
  cardId: card,
  sequence: seq,
  localDate: date,
  status: status,
);

NoTaskReason? _reason(SchedulerResult r) => r is NoNewTask ? r.reason : null;
PlannedOccurrence _planned(SchedulerResult r) => (r as NewTask).occurrence;

void main() {
  test('catalog: 5 programs × 12 cards, all draft, stages 3/4/3/2', () {
    expect(_catalog.programs.map((p) => p.id), [
      'P01',
      'P02',
      'P03',
      'P04',
      'P05',
    ]);
    for (final p in _catalog.programs) {
      expect(p.cards, hasLength(12));
      expect(
        p.cards.every((c) => c.reviewStatus == ReviewStatus.draft),
        isTrue,
      );
      expect([for (final s in Stage.values) p.cardsIn(s).length], [3, 4, 3, 2]);
    }
    expect(_p02.card('P02-T06')!.durationMax, 5);
  });

  test('first card of the stage is offered in the first allowed window', () {
    final p = _planned(planToday(_input()));
    expect(p.cardId, 'P02-T01');
    expect(p.sequence, 1);
    expect(p.localDate, _today);
    expect(p.intendedMinute, 18 * 60);
    expect(p.offsetMinutes, 300); // Asia/Almaty UTC+5 since 2024
    expect(p.windowEndUtc! - p.windowStartUtc!, 3 * 60 * 60 * 1000);
  });

  test('ENG-01/PER-05 cap 0 produces no task', () {
    expect(_reason(planToday(_input(cap: 0))), NoTaskReason.capZero);
  });

  test('ENG-02 second call on the same date produces nothing', () {
    final first = _planned(planToday(_input()));
    final again = planToday(
      _input(existing: [_occ(first.cardId, _today)], cap: 3),
    );
    expect(_reason(again), NoTaskReason.alreadyGeneratedToday);
  });

  test(
    'next day offers the next unoffered card; no backfill of missed days',
    () {
      final r = planToday(
        _input(
          today: _today.addDays(5),
          existing: [_occ('P02-T01', _today, status: 'skipped')],
        ),
      );
      final p = _planned(r);
      expect(p.cardId, 'P02-T02');
      expect(p.localDate, _today.addDays(5));
    },
  );

  test(
    'ENG-03/PER-07 stage boundary without acceptance gives no next-stage card',
    () {
      final existing = [
        for (var i = 1; i <= 3; i++)
          _occ('P02-T0$i', _today.addDays(i - 4), status: 'done'),
      ];
      expect(
        _reason(planToday(_input(existing: existing))),
        NoTaskReason.stageComplete,
      );
      final accepted = _planned(
        planToday(_input(existing: existing, stage: Stage.practice)),
      );
      expect(accepted.cardId, 'P02-T04');
    },
  );

  test(
    'after card 12 no new cards (maintenance end, open product question)',
    () {
      final existing = [
        for (final c in _p02.cards)
          _occ(c.id, _today.addDays(-20 + c.number), status: 'done'),
      ];
      final r = planToday(
        _input(
          existing: existing,
          stage: Stage.maintenance,
          state: EnrollmentState.maintenance,
        ),
      );
      expect(_reason(r), NoTaskReason.programCardsExhausted);
    },
  );

  test('ENG-04 DST gap outside permitted window → unscheduled', () {
    // Europe/Berlin 2026-03-29: 02:00–03:00 does not exist.
    final r = planToday(
      _input(
        zone: 'Europe/Berlin',
        today: LocalDate(2026, 3, 29),
        windows: DailyWindows(
          availableStart: 120,
          availableEnd: 180,
          quietStart: 0,
          quietEnd: 0,
        ),
      ),
    );
    final p = _planned(r);
    expect(p.isUnscheduled, isTrue);
    expect(p.windowStartUtc, isNull);
  });

  test('DST gap inside window → first valid instant in window', () {
    final r = planToday(
      _input(
        zone: 'Europe/Berlin',
        today: LocalDate(2026, 3, 29),
        windows: DailyWindows(
          availableStart: 150,
          availableEnd: 240,
          quietStart: 0,
          quietEnd: 0,
        ),
      ),
    );
    final p = _planned(r);
    expect(p.intendedMinute, 180); // 03:00 CEST
    expect(p.offsetMinutes, 120);
  });

  test('ENG-05 DST overlap → one occurrence at the earlier offset', () {
    final berlin = location('Europe/Berlin');
    final day = LocalDate(2026, 10, 25); // 02:00–03:00 occurs twice
    final resolved = resolveLocalTime(berlin, day, 150)!;
    expect(resolved.offsetMinutes, 120, reason: 'earlier instant is CEST');
    final p = _planned(
      planToday(
        _input(
          zone: 'Europe/Berlin',
          today: day,
          windows: DailyWindows(
            availableStart: 150,
            availableEnd: 170,
            quietStart: 0,
            quietEnd: 0,
          ),
        ),
      ),
    );
    expect(p.windowStartUtc, resolved.utcMillis);
  });

  test(
    'PER-08 no availability outside quiet hours → unscheduled optional task',
    () {
      final p = _planned(
        planToday(
          _input(
            windows: _windows(start: 23 * 60, end: 24 * 60),
          ),
        ),
      );
      expect(p.isUnscheduled, isTrue);
    },
  );

  test('HOLD-11/PER-04 hold blocks new tasks even with cap 3', () {
    expect(
      _reason(planToday(_input(hold: true, cap: 3))),
      NoTaskReason.safetyHold,
    );
  });

  test('BR-13/ENG-06 paused, stopped, completed, draft: no tasks', () {
    for (final s in [
      EnrollmentState.paused,
      EnrollmentState.stopped,
      EnrollmentState.completed,
      EnrollmentState.draft,
    ]) {
      expect(
        _reason(planToday(_input(state: s))),
        NoTaskReason.notActive,
        reason: s.name,
      );
    }
  });

  test('BR-04 baseline: observation only', () {
    expect(
      _reason(planToday(_input(state: EnrollmentState.baseline))),
      NoTaskReason.baselineObservationOnly,
    );
  });

  test('PER-06/BR-21 revoked or expired content: no new card', () {
    expect(
      _reason(planToday(_input(contentUsable: false))),
      NoTaskReason.contentUnavailable,
    );
  });

  test('public build never offers draft cards (doc 22 publication gate)', () {
    expect(
      _reason(planToday(_input(publicBuild: true))),
      NoTaskReason.contentUnavailable,
    );
  });

  test('PER-09 repeat counts toward cap; excess rejected', () {
    final existing = [_occ('P02-T01', _today)];
    expect(planRepeat(_input(existing: existing, cap: 1), 'P02-T01'), isNull);
    final repeat = planRepeat(_input(existing: existing, cap: 2), 'P02-T01')!;
    expect(repeat.sequence, 2);
    expect(
      planRepeat(_input(existing: existing, cap: 2), 'P02-T05'),
      isNull,
      reason: 'not offered yet',
    );
  });

  test(
    'cancelled occurrence frees cap but not the one-new-card-per-day rule',
    () {
      final r = planToday(
        _input(
          existing: [_occ('P02-T01', _today, status: 'cancelled')],
          cap: 1,
        ),
      );
      expect(_reason(r), NoTaskReason.alreadyGeneratedToday);
    },
  );

  test('ENG-15 clock rollback does not regenerate completed card', () {
    final r = planToday(
      _input(
        today: _today.addDays(-3),
        existing: [_occ('P02-T01', _today, status: 'done')],
      ),
    );
    expect(_planned(r).cardId, 'P02-T02');
  });

  test('PER-13 same input → same output', () {
    final a = _planned(planToday(_input()));
    final b = _planned(planToday(_input()));
    expect(
      [a.cardId, a.windowStartUtc, a.offsetMinutes],
      [b.cardId, b.windowStartUtc, b.offsetMinutes],
    );
  });

  test('quiet hours crossing midnight are respected', () {
    final w = DailyWindows(
      availableStart: 6 * 60,
      availableEnd: 10 * 60,
      quietStart: 22 * 60,
      quietEnd: 8 * 60,
    );
    expect(w.firstAllowedSegment(), (8 * 60, 10 * 60));
  });
}
