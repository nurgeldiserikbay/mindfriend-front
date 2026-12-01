import '../time/local_date.dart';

/// Minimal task view for progress (doc 23 Progress).
class TaskOutcome {
  const TaskOutcome({required this.status, required this.windowEnded});

  /// Projection status: planned, in_progress, done, skipped, cancelled.
  final String status;

  /// Derived expiry: window over (or unscheduled date passed).
  final bool windowEnded;
}

class CompletionSummary {
  const CompletionSummary({required this.done, required this.ended});

  final int done;

  /// Ended occurrences: done + skipped + expired; cancelled and future excluded.
  final int ended;

  /// Null when nothing has ended (ENG-08): "no data", never 0%.
  double? get rate => ended == 0 ? null : done / ended;
}

/// ENG-07/08: numerator done, denominator done+skipped+expired.
CompletionSummary completion(Iterable<TaskOutcome> tasks) {
  var done = 0;
  var ended = 0;
  for (final t in tasks) {
    switch (t.status) {
      case 'done':
        done++;
        ended++;
      case 'skipped':
        ended++;
      case 'cancelled':
        break;
      default:
        if (t.windowEnded) ended++; // expired
    }
  }
  return CompletionSummary(done: done, ended: ended);
}

/// One manual or OS observation for a local day.
class DailyObservation {
  const DailyObservation({
    required this.date,
    required this.coverage,
    required this.value,
    required this.source,
    required this.scopeHash,
  });

  final LocalDate date;

  /// full | partial | missing
  final String coverage;
  final double? value;
  final String source;
  final String scopeHash;
}

class WindowSummary {
  const WindowSummary({
    required this.fullDays,
    required this.partialDays,
    required this.missingDays,
    required this.mean,
  });

  final int fullDays;
  final int partialDays;
  final int missingDays;

  /// Mean over fully observed days only; null when none.
  final double? mean;
}

/// Proposed display-quality rule (doc 23), not a medical threshold.
const int minFullDaysForComparison = 4;

WindowSummary summarizeWindow(
  Iterable<DailyObservation> observations,
  LocalDate start, {
  int days = 7,
}) {
  final byDate = {for (final o in observations) o.date: o};
  var full = 0;
  var partial = 0;
  var missing = 0;
  var sum = 0.0;
  for (var i = 0; i < days; i++) {
    final o = byDate[start.addDays(i)];
    if (o == null || o.coverage == 'missing') {
      missing++;
    } else if (o.coverage == 'partial') {
      partial++;
    } else {
      full++;
      sum += o.value!;
    }
  }
  return WindowSummary(
    fullDays: full,
    partialDays: partial,
    missingDays: missing,
    mean: full == 0 ? null : sum / full,
  );
}

sealed class Comparison {
  const Comparison();
}

/// Not enough fully observed days in one of the windows (ENG-10, UX32).
class InsufficientData extends Comparison {
  const InsufficientData(this.baseline, this.current);
  final WindowSummary baseline;
  final WindowSummary current;
}

/// Sources or scopes differ (OBS-06, MET-07): never compared.
class IncomparableSeries extends Comparison {
  const IncomparableSeries();
}

class Compared extends Comparison {
  const Compared({
    required this.baseline,
    required this.current,
    required this.absoluteDifference,
    required this.percentChange,
  });

  final WindowSummary baseline;
  final WindowSummary current;
  final double absoluteDifference;

  /// Null when baseline mean is 0 (ENG-09): absolute difference only.
  final double? percentChange;
}

/// Baseline vs current comparison (doc 23 Progress). Inputs must be one
/// source and one scope; otherwise [IncomparableSeries].
Comparison compareWindows({
  required List<DailyObservation> baseline,
  required LocalDate baselineStart,
  required List<DailyObservation> current,
  required LocalDate currentStart,
}) {
  final all = [...baseline, ...current];
  if (all.map((o) => '${o.source}|${o.scopeHash}').toSet().length > 1) {
    return const IncomparableSeries();
  }
  final b = summarizeWindow(baseline, baselineStart);
  final c = summarizeWindow(current, currentStart);
  if (b.fullDays < minFullDaysForComparison ||
      c.fullDays < minFullDaysForComparison) {
    return InsufficientData(b, c);
  }
  final diff = c.mean! - b.mean!;
  return Compared(
    baseline: b,
    current: c,
    absoluteDifference: diff,
    percentChange: b.mean == 0 ? null : diff / b.mean! * 100,
  );
}
