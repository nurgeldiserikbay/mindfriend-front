import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:uuid/uuid.dart';

import '../core/engine/progress.dart';
import '../core/engine/scheduler.dart';
import '../core/engine/weekly_review.dart';
import '../core/time/local_date.dart';
import '../core/time/zoned_time.dart';
import 'db/tx.dart';
import 'program_repository.dart';

/// Check-in measures (doc 52). Weekly measures feed the review (doc 54).
const programMeasures = {
  'P01': 'perceived_control',
  'P02': 'perceived_difficulty',
  'P03': 'perceived_fatigue',
  'P04': 'perceived_rest',
  'P05': 'perceived_tension',
};
const weeklyMeasures = ['perceived_burden', 'wellbeing_change'];

/// Manual daily observation per program (doc 52). P05 has none.
const programObservationMetrics = {
  'P01': 'screen_minutes',
  'P02': 'tasks_started',
  'P03': 'focus_intervals',
  'P04': 'routine_events',
};

class StaleProposal implements Exception {
  StaleProposal(this.reason);

  /// revision | expired | status | hold | enrollment
  final String reason;
}

class ProposalView {
  const ProposalView({
    required this.id,
    required this.enrollmentId,
    required this.baseRevision,
    required this.reasons,
    required this.patch,
    required this.expiresAt,
    required this.status,
  });

  final String id;
  final String enrollmentId;
  final int baseRevision;
  final List<ReasonCode> reasons;
  final ProposalPatch patch;
  final int expiresAt;
  final String status;
}

/// Check-ins, manual observations, progress and weekly review (docs 23, 44,
/// 52, 54). Never infers check-ins or safety from data (doc 44 Inputs).
class ReviewRepository {
  ReviewRepository(
    this._db, {
    required this.programs,
    required this.now,
    Uuid? uuid,
  }) : _uuid = uuid ?? const Uuid();

  final Database _db;
  final ProgramRepository programs;
  final int Function() now;
  final Uuid _uuid;

  /// Days between weekly reviews (doc 23).
  static const reviewIntervalDays = 7;

  // ---- check-ins -------------------------------------------------------

  /// Records or corrects (same measure + date → revision + 1, WR-05) a 0–4
  /// answer. Absence is never stored as zero.
  void recordCheckIn(
    String measure,
    int value, {
    required LocalDate date,
    required String timezone,
  }) {
    if (value < 0 || value > 4) throw RangeError.range(value, 0, 4, 'value');
    _db.transaction(() {
      final existing = _db.select(
        'SELECT id FROM check_in WHERE measure = ? AND local_date = ?',
        [measure, date.toString()],
      );
      if (existing.isEmpty) {
        _db.execute(
          'INSERT INTO check_in(timezone, id, measure, value, local_date, revision) VALUES (?, ?, ?, ?, ?, 1)',
          [timezone, _uuid.v4(), measure, value, date.toString()],
        );
      } else {
        _db.execute(
          'UPDATE check_in SET value = ?, timezone = ?, revision = revision + 1 WHERE id = ?',
          [value, timezone, existing.first['id']],
        );
      }
    });
  }

  /// Latest effective answer in [from, to] (inclusive), or null (unknown).
  int? latestCheckIn(String measure, LocalDate from, LocalDate to) {
    final rows = _db.select(
      'SELECT value FROM check_in WHERE measure = ? AND local_date BETWEEN ? AND ? '
      'ORDER BY local_date DESC, revision DESC LIMIT 1',
      [measure, from.toString(), to.toString()],
    );
    return rows.isEmpty ? null : (rows.first['value'] as num).toInt();
  }

  // ---- observations ----------------------------------------------------

  static String manualScope(String metric) => 'manual:$metric';

  /// Manual observation (FR-03). [value] null means "don't know" → missing
  /// coverage, never zero (BR-18). Screen minutes are bounded by the real
  /// local day length (OBS-04, DST aware).
  void recordObservation(
    String metric,
    double? value, {
    required LocalDate date,
    required String timezone,
  }) {
    if (!programObservationMetrics.containsValue(metric)) {
      throw ArgumentError.value(metric, 'metric', 'unknown metric'); // MET-01
    }
    if (value != null) {
      if (value < 0) throw RangeError('negative observation');
      if (metric == 'screen_minutes') {
        final max = localDayMinutes(tz.getLocation(timezone), date);
        if (value > max) throw RangeError('exceeds local day length $max');
      } else if (value != value.roundToDouble() || value > 1000) {
        throw RangeError('count must be an integer 0..1000');
      }
    }
    _db.transaction(() {
      final scope = manualScope(metric);
      final existing = _db.select(
        "SELECT id FROM observation WHERE metric = ? AND source = 'manual' AND scope_hash = ? AND local_date = ?",
        [metric, scope, date.toString()],
      );
      final coverage = value == null ? 'missing' : 'full';
      if (existing.isEmpty) {
        _db.execute(
          'INSERT INTO observation(timezone, id, source, metric, scope_hash, local_date, coverage, value, revision) '
          "VALUES (?, ?, 'manual', ?, ?, ?, ?, ?, 1)",
          [
            timezone,
            _uuid.v4(),
            metric,
            scope,
            date.toString(),
            coverage,
            value,
          ],
        );
      } else {
        _db.execute(
          'UPDATE observation SET coverage = ?, value = ?, timezone = ?, revision = revision + 1 WHERE id = ?',
          [coverage, value, timezone, existing.first['id']],
        );
      }
    });
  }

  List<DailyObservation> observations(
    String metric,
    LocalDate from,
    LocalDate to,
  ) => [
    for (final r in _db.select(
      "SELECT local_date, coverage, value, source, scope_hash FROM observation "
      "WHERE metric = ? AND local_date BETWEEN ? AND ? ORDER BY local_date",
      [metric, from.toString(), to.toString()],
    ))
      DailyObservation(
        date: LocalDate.parse(r['local_date'] as String),
        coverage: r['coverage'] as String,
        value: (r['value'] as num?)?.toDouble(),
        source: r['source'] as String,
        scopeHash: r['scope_hash'] as String,
      ),
  ];

  // ---- progress --------------------------------------------------------

  CompletionSummary completionFor(EnrollmentView e) {
    final location = tz.getLocation(e.timezone);
    return completion([
      for (final o in programs.occurrences(e.id))
        TaskOutcome(
          status: o.status,
          windowEnded: programs.tasks.windowEnded(o, location),
        ),
    ]);
  }

  /// Baseline window vs the last 7 days. Requires a baseline start.
  Comparison? observationComparison(
    EnrollmentView e,
    String metric,
    LocalDate today,
  ) {
    final baselineStart = e.baselineStartLocalDate;
    if (baselineStart == null) return null; // BR-T04: no comparative claims
    final currentStart = today.addDays(-6);
    if (!currentStart.isAfter(baselineStart.addDays(6)))
      return null; // windows overlap
    return compareWindows(
      baseline: observations(metric, baselineStart, baselineStart.addDays(6)),
      baselineStart: baselineStart,
      current: observations(metric, currentStart, today),
      currentStart: currentStart,
    );
  }

  // ---- weekly review ---------------------------------------------------

  LocalDate? _lastReviewDate(String enrollmentId) {
    final rows = _db.select(
      "SELECT max(occurred_at) t FROM enrollment_transition WHERE enrollment_id = ? AND kind = 'review'",
      [enrollmentId],
    );
    final t = rows.first['t'] as int?;
    if (t == null) return null;
    final e = programs.enrollment(enrollmentId)!;
    return localDateOf(tz.getLocation(e.timezone), t);
  }

  /// Review is offered after 7 local dates from start or the previous
  /// review (doc 23). Optional: ignoring it changes nothing (BR-T07).
  bool reviewDue(EnrollmentView e, LocalDate today) {
    if (e.state != EnrollmentState.active &&
        e.state != EnrollmentState.maintenance) {
      return false;
    }
    final from = _lastReviewDate(e.id) ?? e.startLocalDate;
    return today.daysSince(from) >= reviewIntervalDays &&
        pendingProposal(e.id) == null;
  }

  ReviewDecision decide(
    EnrollmentView e,
    LocalDate today, {
    bool userPrefersEasier = false,
  }) {
    final from = today.addDays(-(reviewIntervalDays - 1));
    final burden = burdenFrom(latestCheckIn('perceived_burden', from, today));
    final wellbeing = wellbeingFrom(
      latestCheckIn('wellbeing_change', from, today),
    );
    final program = programs.catalog.program(e.programId)!;
    final offered = {for (final o in programs.occurrences(e.id)) o.cardId};
    final stageComplete = program
        .cardsIn(e.stage)
        .every((c) => offered.contains(c.id));
    final anyCheckIn = _db.select(
      'SELECT 1 FROM check_in WHERE local_date BETWEEN ? AND ? LIMIT 1',
      [from.toString(), today.toString()],
    ).isNotEmpty;
    final anyEnded = completionFor(e).ended > 0;
    return decideReview(
      ReviewInput(
        safetyHold: programs.safetyHold,
        burden: burden,
        wellbeing: wellbeing,
        userPrefersEasier: userPrefersEasier,
        taskCap: e.taskCap,
        stage: e.stage,
        stageComplete: stageComplete,
        coverageAdequate: anyCheckIn || anyEnded,
      ),
    );
  }

  int planRevision(String enrollmentId) =>
      _db.select(
            'SELECT revision FROM enrollment_plan WHERE enrollment_id = ?',
            [enrollmentId],
          ).single['revision']
          as int;

  /// Creates a pending proposal bound to the current plan revision. Expires
  /// at the next review (7 days) or on any plan edit (stale revision).
  ProposalView createProposal(EnrollmentView e, ReviewDecision decision) {
    final id = _uuid.v4();
    _db.transaction(() {
      _db.execute(
        "UPDATE proposal SET status = 'expired' WHERE enrollment_id = ? AND status = 'pending'",
        [e.id],
      );
      _db.execute(
        "INSERT INTO proposal(id, enrollment_id, base_revision, patch, expires_at, status) VALUES (?, ?, ?, ?, ?, 'pending')",
        [
          id,
          e.id,
          planRevision(e.id),
          jsonEncode({
            'reasons': [for (final r in decision.reasons) r.name],
            'patch': decision.patch.toJson(),
          }),
          now() + reviewIntervalDays * 24 * 60 * 60 * 1000,
        ],
      );
      _markReviewed(e.id);
    });
    return proposal(id)!;
  }

  ProposalView? proposal(String id) {
    final rows = _db.select('SELECT * FROM proposal WHERE id = ?', [id]);
    return rows.isEmpty ? null : _proposal(rows.first);
  }

  ProposalView? pendingProposal(String enrollmentId) {
    final rows = _db.select(
      "SELECT * FROM proposal WHERE enrollment_id = ? AND status = 'pending' AND expires_at > ?",
      [enrollmentId, now()],
    );
    return rows.isEmpty ? null : _proposal(rows.first);
  }

  /// Accept atomically rechecks revision, expiry and hold (doc 44); stale
  /// leaves the plan unchanged (ENG-12, BR-T08, UX22).
  void accept(String proposalId, {required LocalDate today}) {
    final current = proposal(proposalId);
    if (current != null &&
        current.status == 'pending' &&
        current.expiresAt <= now()) {
      // Persist expiry outside the accept transaction so the throw below
      // does not roll it back.
      _setStatus(current.id, 'expired');
      throw StaleProposal('expired');
    }
    _db.transaction(() {
      final p = proposal(proposalId);
      if (p == null || p.status != 'pending') throw StaleProposal('status');
      if (p.expiresAt <= now()) {
        _setStatus(p.id, 'expired');
        throw StaleProposal('expired');
      }
      if (planRevision(p.enrollmentId) != p.baseRevision)
        throw StaleProposal('revision');
      final e = programs.enrollment(p.enrollmentId);
      if (e == null || e.state.isTerminal) throw StaleProposal('enrollment');
      if (programs.safetyHold &&
          p.patch.action == ProposalAction.advanceStage) {
        throw StaleProposal('hold');
      }
      switch (p.patch.action) {
        case ProposalAction.keep:
          break;
        case ProposalAction.reduceCap:
          programs.setTaskCap(e.id, p.patch.newCap!);
        case ProposalAction.pause:
          if (e.state != EnrollmentState.paused)
            programs.pause(e.id, today: today);
        case ProposalAction.advanceStage:
          programs.acceptNextStage(e.id);
      }
      _setStatus(p.id, 'accepted');
    });
  }

  void reject(String proposalId) => _db.transaction(() {
    final p = proposal(proposalId);
    if (p == null || p.status != 'pending') throw StaleProposal('status');
    _setStatus(p.id, 'rejected');
  });

  void _setStatus(String id, String status) =>
      _db.execute('UPDATE proposal SET status = ? WHERE id = ?', [status, id]);

  void _markReviewed(String enrollmentId) => _db.execute(
    'INSERT INTO enrollment_transition(id, enrollment_id, kind, from_value, to_value, occurred_at) '
    "VALUES (?, ?, 'review', NULL, 'offered', ?)",
    [_uuid.v4(), enrollmentId, now()],
  );

  ProposalView _proposal(Row r) {
    final json = jsonDecode(r['patch'] as String) as Map<String, dynamic>;
    return ProposalView(
      id: r['id'] as String,
      enrollmentId: r['enrollment_id'] as String,
      baseRevision: r['base_revision'] as int,
      reasons: [
        for (final c in (json['reasons'] as List<dynamic>))
          ReasonCode.values.byName(c as String),
      ],
      patch: ProposalPatch.fromJson(json['patch'] as Map<String, dynamic>),
      expiresAt: r['expires_at'] as int,
      status: r['status'] as String,
    );
  }
}

/// Real local day length in minutes (23, 24 or 25 around DST).
int localDayMinutes(tz.Location location, LocalDate date) {
  final start =
      resolveLocalTime(location, date, 0) ??
      resolveLocalTime(location, date, 60)!;
  final next = date.addDays(1);
  final end =
      resolveLocalTime(location, next, 0) ??
      resolveLocalTime(location, next, 60)!;
  return (end.utcMillis - start.utcMillis) ~/ 60000;
}
