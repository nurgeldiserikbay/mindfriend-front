import 'package:flutter_test/flutter_test.dart' hide completion;
import 'package:mindfriend/core/catalog/catalog.dart';
import 'package:mindfriend/core/engine/progress.dart';
import 'package:mindfriend/core/engine/weekly_review.dart';
import 'package:mindfriend/core/time/local_date.dart';

final _d0 = LocalDate(2026, 11, 1);

DailyObservation _obs(
  int day,
  double? v, {
  String coverage = 'full',
  String source = 'manual',
  String scope = 's',
}) => DailyObservation(
  date: _d0.addDays(day),
  coverage: v == null ? 'missing' : coverage,
  value: v,
  source: source,
  scopeHash: scope,
);

ReviewInput _review({
  bool hold = false,
  Burden burden = Burden.low,
  Wellbeing wellbeing = Wellbeing.same,
  bool easier = false,
  int cap = 2,
  bool stageComplete = false,
  bool coverage = true,
}) => ReviewInput(
  safetyHold: hold,
  burden: burden,
  wellbeing: wellbeing,
  userPrefersEasier: easier,
  taskCap: cap,
  stage: Stage.practice,
  stageComplete: stageComplete,
  coverageAdequate: coverage,
);

void main() {
  group('completion', () {
    test('ENG-07 2 done, 1 skipped, 1 cancelled → 2/3', () {
      final s = completion(const [
        TaskOutcome(status: 'done', windowEnded: true),
        TaskOutcome(status: 'done', windowEnded: false),
        TaskOutcome(status: 'skipped', windowEnded: true),
        TaskOutcome(status: 'cancelled', windowEnded: true),
      ]);
      expect(s.done, 2);
      expect(s.ended, 3);
      expect(s.rate, closeTo(2 / 3, 1e-9));
    });

    test('ENG-08 nothing ended → null, not 0', () {
      expect(
        completion(const [TaskOutcome(status: 'planned', windowEnded: false)])
            .rate,
        isNull,
      );
    });

    test('expired planned task counts in the denominator', () {
      final s = completion(const [
        TaskOutcome(status: 'planned', windowEnded: true),
      ]);
      expect(s.rate, 0);
    });
  });

  group('observation comparison', () {
    List<DailyObservation> week(int offset, double v, {int full = 7}) => [
      for (var i = 0; i < 7; i++) _obs(offset + i, i < full ? v : null),
    ];

    test('ENG-10 three observed days → no comparison', () {
      final r = compareWindows(
        baseline: week(0, 100),
        baselineStart: _d0,
        current: week(14, 80, full: 3),
        currentStart: _d0.addDays(14),
      );
      expect(r, isA<InsufficientData>());
      expect((r as InsufficientData).current.missingDays, 4);
    });

    test('ENG-09 baseline zero → absolute difference only', () {
      final r = compareWindows(
        baseline: week(0, 0),
        baselineStart: _d0,
        current: week(14, 3),
        currentStart: _d0.addDays(14),
      ) as Compared;
      expect(r.absoluteDifference, 3);
      expect(r.percentChange, isNull);
    });

    test('percent change when both windows have ≥4 full days', () {
      final r = compareWindows(
        baseline: week(0, 100, full: 4),
        baselineStart: _d0,
        current: week(14, 80, full: 4),
        currentStart: _d0.addDays(14),
      ) as Compared;
      expect(r.percentChange, closeTo(-20, 1e-9));
    });

    test('BR-T18/MET-06 missing is never zero; partial excluded from mean', () {
      final s = summarizeWindow([
        _obs(0, 10),
        _obs(1, null),
        _obs(2, 1000, coverage: 'partial'),
      ], _d0);
      expect(s.mean, 10);
      expect(s.partialDays, 1);
      expect(s.missingDays, 5);
    });

    test('OBS-06/MET-07 different source or scope is never compared', () {
      final b = week(0, 100);
      final c = [for (var i = 0; i < 7; i++) _obs(14 + i, 80, source: 'os')];
      expect(
        compareWindows(
          baseline: b,
          baselineStart: _d0,
          current: c,
          currentStart: _d0.addDays(14),
        ),
        isA<IncomparableSeries>(),
      );
      final c2 = [for (var i = 0; i < 7; i++) _obs(14 + i, 80, scope: 'other')];
      expect(
        compareWindows(
          baseline: b,
          baselineStart: _d0,
          current: c2,
          currentStart: _d0.addDays(14),
        ),
        isA<IncomparableSeries>(),
      );
    });
  });

  group('weekly review (44, 54)', () {
    test('mapping per doc 54', () {
      expect(
        [for (var v = 0; v <= 4; v++) burdenFrom(v)],
        [Burden.low, Burden.low, Burden.medium, Burden.high, Burden.high],
      );
      expect(
        [for (var v = 0; v <= 4; v++) wellbeingFrom(v)],
        [
          Wellbeing.worse,
          Wellbeing.worse,
          Wellbeing.same,
          Wellbeing.better,
          Wellbeing.better,
        ],
      );
      expect(burdenFrom(null), Burden.unknown);
      expect(() => burdenFrom(5), throwsRangeError);
    });

    test('WR-01 burden 3 → reduce (cap 2) or pause (cap 1)', () {
      final d = decideReview(_review(burden: burdenFrom(3)));
      expect(d.reasons, [ReasonCode.highBurden]);
      expect(d.patch.action, ProposalAction.reduceCap);
      expect(d.patch.newCap, 1);
      expect(
        decideReview(_review(burden: Burden.high, cap: 1)).patch.action,
        ProposalAction.pause,
      );
    });

    test(
      'WR-02/ENG-11/PER-03 worse wellbeing with stage ready still reduces',
      () {
        final d = decideReview(
          _review(wellbeing: wellbeingFrom(1), stageComplete: true),
        );
        expect(d.reasons, [ReasonCode.worseWellbeing]);
        expect(d.patch.action, ProposalAction.reduceCap);
      },
    );

    test('WR-03/PER-02 no answers → keep, no escalation', () {
      final d = decideReview(
        _review(
          burden: Burden.unknown,
          wellbeing: Wellbeing.unknown,
          stageComplete: true,
        ),
      );
      expect(d.patch.action, ProposalAction.keep);
      expect(d.reasons, [ReasonCode.unknownInput]);
    });

    test('low coverage → keep', () {
      expect(decideReview(_review(coverage: false)).reasons, [
        ReasonCode.lowCoverage,
      ]);
    });

    test('hold → keep only, no escalation', () {
      final d = decideReview(_review(hold: true, stageComplete: true));
      expect(d.reasons, [ReasonCode.safetyHold]);
      expect(d.patch.action, ProposalAction.keep);
    });

    test('explicit easier preference → reduce', () {
      expect(decideReview(_review(easier: true)).reasons, [
        ReasonCode.userEasier,
      ]);
    });

    test('stage ready with known good inputs → advance proposal (needs acceptance)', () {
      final d = decideReview(_review(stageComplete: true));
      expect(d.patch.action, ProposalAction.advanceStage);
      expect(d.patch.toStage, Stage.consolidation);
    });

    test('no decision ever raises the cap', () {
      for (final b in Burden.values) {
        for (final w in Wellbeing.values) {
          for (final cap in [0, 1, 2, 3]) {
            final p = decideReview(_review(burden: b, wellbeing: w, cap: cap))
                .patch;
            expect(p.newCap == null || p.newCap! < cap, isTrue);
          }
        }
      }
    });
  });
}
