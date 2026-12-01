import 'package:timezone/timezone.dart' as tz;

import '../catalog/catalog.dart';
import '../time/local_date.dart';
import '../time/zoned_time.dart';

/// Enrollment lifecycle (doc 20, 03). Safety hold is orthogonal (doc 54).
enum EnrollmentState {
  draft,
  baseline,
  active,
  maintenance,
  paused,
  completed,
  stopped;

  bool get isTerminal => this == completed || this == stopped;
  bool get isNonterminal =>
      this == baseline ||
      this == active ||
      this == maintenance ||
      this == paused;
}

/// Proposed product defaults (doc 20, 44). Hypotheses, not clinical limits.
abstract final class PlanDefaults {
  static const int taskCap = 1;
  static const int maxTaskCap = 3;
  static const int baselineDays = 7;
  static const int windowStartMinute = 18 * 60;
  static const int windowEndMinute = 21 * 60;
  static const int quietStartMinute = 22 * 60;
  static const int quietEndMinute = 8 * 60;
}

/// A daily availability window and quiet hours, in minutes of the local day.
/// Availability must not cross midnight (MVP); quiet hours may.
class DailyWindows {
  DailyWindows({
    required this.availableStart,
    required this.availableEnd,
    required this.quietStart,
    required this.quietEnd,
  }) {
    if (availableStart < 0 ||
        availableEnd > 24 * 60 ||
        availableStart >= availableEnd) {
      throw ArgumentError(
        'availability must be a non-empty window within one day',
      );
    }
    for (final m in [quietStart, quietEnd]) {
      RangeError.checkValueInInterval(m, 0, 24 * 60 - 1, 'quiet');
    }
  }

  final int availableStart;
  final int availableEnd;
  final int quietStart;
  final int quietEnd;

  bool isQuiet(int minute) => quietStart == quietEnd
      ? false
      : quietStart < quietEnd
      ? minute >= quietStart && minute < quietEnd
      : minute >= quietStart || minute < quietEnd;

  /// First contiguous non-quiet segment inside availability, or null.
  (int, int)? firstAllowedSegment() {
    int? start;
    for (var m = availableStart; m < availableEnd; m++) {
      final quiet = isQuiet(m);
      if (start == null && !quiet) start = m;
      if (start != null && quiet) return (start, m);
    }
    return start == null ? null : (start, availableEnd);
  }
}

/// Existing occurrence as seen by the scheduler (status is the projection).
class ExistingOccurrence {
  const ExistingOccurrence({
    required this.cardId,
    required this.sequence,
    required this.localDate,
    required this.status,
  });

  final String cardId;
  final int sequence;
  final LocalDate localDate;
  final String status;
}

class SchedulerInput {
  const SchedulerInput({
    required this.program,
    required this.state,
    required this.stage,
    required this.safetyHold,
    required this.taskCap,
    required this.contentUsable,
    required this.windows,
    required this.location,
    required this.today,
    required this.existing,
    required this.publicBuild,
  });

  final ProgramDef program;
  final EnrollmentState state;
  final Stage stage;

  /// Read only from `safety_control.hold` (HOLD-11, ADR-22).
  final bool safetyHold;
  final int taskCap;

  /// False if the pinned package is revoked or expired (BR-21, doc 28).
  final bool contentUsable;
  final DailyWindows windows;
  final tz.Location location;
  final LocalDate today;
  final List<ExistingOccurrence> existing;
  final bool publicBuild;
}

/// Why no new card was produced; also surfaces in UI and tests.
enum NoTaskReason {
  notActive,
  baselineObservationOnly,
  safetyHold,
  capZero,
  contentUnavailable,
  alreadyGeneratedToday,
  capReached,
  stageComplete,
  programCardsExhausted,
}

class PlannedOccurrence {
  const PlannedOccurrence({
    required this.cardId,
    required this.sequence,
    required this.localDate,
    required this.intendedMinute,
    required this.offsetMinutes,
    required this.windowStartUtc,
    required this.windowEndUtc,
  });

  final String cardId;
  final int sequence;
  final LocalDate localDate;

  /// Null when unscheduled (no valid window, doc 23): optional task without
  /// notification.
  final int? intendedMinute;
  final int? offsetMinutes;
  final int? windowStartUtc;
  final int? windowEndUtc;

  bool get isUnscheduled => intendedMinute == null;
}

sealed class SchedulerResult {
  const SchedulerResult();
}

class NewTask extends SchedulerResult {
  const NewTask(this.occurrence);
  final PlannedOccurrence occurrence;
}

class NoNewTask extends SchedulerResult {
  const NoNewTask(this.reason);
  final NoTaskReason reason;
}

/// Deterministic daily generation (doc 23 Daily generation, 44 Decision
/// order). Pure: same input always yields the same result (PER-13).
/// Only ever plans for [SchedulerInput.today]; never backfills.
SchedulerResult planToday(SchedulerInput input) {
  if (input.safetyHold) return const NoNewTask(NoTaskReason.safetyHold);
  if (input.state == EnrollmentState.baseline) {
    return const NoNewTask(NoTaskReason.baselineObservationOnly);
  }
  if (input.state != EnrollmentState.active &&
      input.state != EnrollmentState.maintenance) {
    return const NoNewTask(NoTaskReason.notActive);
  }
  if (input.taskCap == 0) return const NoNewTask(NoTaskReason.capZero);
  if (!input.contentUsable) {
    return const NoNewTask(NoTaskReason.contentUnavailable);
  }

  final todays = input.existing
      .where((o) => o.localDate == input.today)
      .toList();
  final offeredCards = input.existing.map((o) => o.cardId).toSet();
  final newCardToday = todays.any((o) => o.sequence == 1);
  if (newCardToday) return const NoNewTask(NoTaskReason.alreadyGeneratedToday);
  final countedToday = todays.where((o) => o.status != 'cancelled').length;
  if (countedToday >= input.taskCap) {
    return const NoNewTask(NoTaskReason.capReached);
  }

  final stageCards = input.program.cardsIn(input.stage);
  CardDef? next;
  for (final card in stageCards) {
    if (offeredCards.contains(card.id)) continue;
    if (!ContentPackageRules.usable(card, publicBuild: input.publicBuild)) {
      continue;
    }
    next = card;
    break;
  }
  if (next == null) {
    final remaining = stageCards.any((c) => !offeredCards.contains(c.id));
    if (remaining) return const NoNewTask(NoTaskReason.contentUnavailable);
    return NoNewTask(
      input.stage.next == null
          ? NoTaskReason.programCardsExhausted
          : NoTaskReason.stageComplete,
    );
  }
  return NewTask(_place(next.id, 1, input));
}

/// Explicit repeat of an already offered card (doc 23: repeats count toward
/// cap). Returns null if cap would be exceeded or planning is blocked
/// (PER-09: reject excess, preserve schedule).
PlannedOccurrence? planRepeat(SchedulerInput input, String cardId) {
  if (input.safetyHold || input.taskCap == 0 || !input.contentUsable) {
    return null;
  }
  if (input.state != EnrollmentState.active &&
      input.state != EnrollmentState.maintenance) {
    return null;
  }
  final sequences = input.existing
      .where((o) => o.cardId == cardId)
      .map((o) => o.sequence);
  if (sequences.isEmpty) return null; // only offered cards can be repeated
  final countedToday = input.existing
      .where((o) => o.localDate == input.today && o.status != 'cancelled')
      .length;
  if (countedToday >= input.taskCap) return null;
  final nextSequence = sequences.reduce((a, b) => a > b ? a : b) + 1;
  return _place(cardId, nextSequence, input);
}

PlannedOccurrence _place(String cardId, int sequence, SchedulerInput input) {
  final segment = input.windows.firstAllowedSegment();
  if (segment != null) {
    final (start, end) = segment;
    for (var m = start; m < end; m++) {
      final resolved = resolveLocalTime(input.location, input.today, m);
      if (resolved == null) continue; // DST gap: first valid instant in window
      final windowEnd = resolved.utcMillis + (end - m) * 60000;
      return PlannedOccurrence(
        cardId: cardId,
        sequence: sequence,
        localDate: input.today,
        intendedMinute: m,
        offsetMinutes: resolved.offsetMinutes,
        windowStartUtc: resolved.utcMillis,
        windowEndUtc: windowEnd,
      );
    }
  }
  return PlannedOccurrence(
    cardId: cardId,
    sequence: sequence,
    localDate: input.today,
    intendedMinute: null,
    offsetMinutes: null,
    windowStartUtc: null,
    windowEndUtc: null,
  );
}

abstract final class ContentPackageRules {
  static bool usable(CardDef card, {required bool publicBuild}) =>
      card.reviewStatus == ReviewStatus.approved ||
      (!publicBuild && card.reviewStatus == ReviewStatus.draft);
}
