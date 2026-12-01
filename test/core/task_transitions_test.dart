import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/engine/notification_policy.dart';
import 'package:mindfriend/core/engine/task_transitions.dart';
import 'package:mindfriend/core/time/local_date.dart';

void main() {
  TransitionError? v(
    TaskStatus s,
    TaskEventType t, {
    bool ended = false,
    bool late = false,
    TaskStatus? to,
  }) => validateTransition(
    current: s,
    type: t,
    windowEnded: ended,
    lateConfirmed: late,
    correctionTo: to,
  );

  test('allowed transitions from planned and in_progress', () {
    for (final t in [
      TaskEventType.inProgress,
      TaskEventType.done,
      TaskEventType.skipped,
      TaskEventType.cancelled,
    ]) {
      expect(v(TaskStatus.planned, t), isNull, reason: t.name);
    }
    for (final t in [
      TaskEventType.done,
      TaskEventType.skipped,
      TaskEventType.cancelled,
    ]) {
      expect(v(TaskStatus.inProgress, t), isNull, reason: t.name);
    }
    expect(
      v(TaskStatus.inProgress, TaskEventType.inProgress),
      TransitionError.invalidTransition,
    );
  });

  test('IT13 terminal states only accept correction', () {
    for (final s in [
      TaskStatus.done,
      TaskStatus.skipped,
      TaskStatus.cancelled,
    ]) {
      for (final t in [
        TaskEventType.inProgress,
        TaskEventType.done,
        TaskEventType.skipped,
        TaskEventType.cancelled,
        TaskEventType.rescheduled,
      ]) {
        expect(
          v(s, t),
          TransitionError.invalidTransition,
          reason: '${s.name}/${t.name}',
        );
      }
    }
  });

  test('IT15 late completion requires confirmation', () {
    expect(
      v(TaskStatus.planned, TaskEventType.done, ended: true),
      TransitionError.lateConfirmationRequired,
    );
    expect(
      v(TaskStatus.planned, TaskEventType.done, ended: true, late: true),
      isNull,
    );
    expect(v(TaskStatus.planned, TaskEventType.skipped, ended: true), isNull);
  });

  test('reschedule only before window end', () {
    expect(v(TaskStatus.planned, TaskEventType.rescheduled), isNull);
    expect(
      v(TaskStatus.planned, TaskEventType.rescheduled, ended: true),
      TransitionError.rescheduleAfterWindow,
    );
  });

  test(
    'ENG-17 correction replaces terminal status with a different terminal one',
    () {
      expect(
        v(TaskStatus.done, TaskEventType.corrected, to: TaskStatus.skipped),
        isNull,
      );
      expect(
        v(TaskStatus.done, TaskEventType.corrected, to: TaskStatus.done),
        TransitionError.correctionSameStatus,
      );
      expect(
        v(TaskStatus.planned, TaskEventType.corrected, to: TaskStatus.done),
        TransitionError.correctionNotTerminal,
      );
      expect(
        v(TaskStatus.done, TaskEventType.corrected, to: TaskStatus.planned),
        TransitionError.correctionTarget,
      );
      expect(
        applyTransition(
          TaskStatus.done,
          TaskEventType.corrected,
          correctionTo: TaskStatus.skipped,
        ),
        TaskStatus.skipped,
      );
    },
  );

  group('BR-T16 reminder policy', () {
    final day = LocalDate(2026, 12, 1);
    ReminderCandidate c(
      String id,
      int minute, {
      int rev = 1,
      LocalDate? date,
    }) => ReminderCandidate(
      occurrenceId: id,
      revision: rev,
      localDate: date ?? day,
      localMinute: minute,
      utcMillis: 1000 + minute * 60000,
    );
    bool quiet(int m) => m >= 22 * 60 || m < 8 * 60;

    test('off unless opted in; off under hold', () {
      expect(
        selectReminders(
          optedIn: false,
          safetyHold: false,
          candidates: [c('a', 600)],
          nowUtc: 0,
          isQuiet: quiet,
        ),
        isEmpty,
      );
      expect(
        selectReminders(
          optedIn: true,
          safetyHold: true,
          candidates: [c('a', 600)],
          nowUtc: 0,
          isQuiet: quiet,
        ),
        isEmpty,
      );
    });

    test('max two per day, no quiet hours, no past (no catch-up), dedup', () {
      final r = selectReminders(
        optedIn: true,
        safetyHold: false,
        nowUtc: 1000 + 500 * 60000,
        isQuiet: quiet,
        candidates: [
          c('past', 480),
          c('a', 600),
          c('a', 600),
          c('b', 700),
          c('c', 800),
          c('night', 23 * 60),
        ],
      );
      expect(r.map((e) => e.occurrenceId), ['a', 'b']);
    });
  });
}
