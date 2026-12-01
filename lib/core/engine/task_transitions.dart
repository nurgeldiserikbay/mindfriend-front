/// Task projection rules (doc 23 Task transitions, doc 38 Task projection).
enum TaskStatus {
  planned,
  inProgress,
  done,
  skipped,
  cancelled;

  String get db => this == inProgress ? 'in_progress' : name;

  static TaskStatus fromDb(String value) =>
      value == 'in_progress' ? inProgress : TaskStatus.values.byName(value);

  bool get isTerminal => this == done || this == skipped || this == cancelled;
}

enum TaskEventType {
  inProgress,
  done,
  skipped,
  cancelled,
  rescheduled,
  corrected;

  String get db => this == inProgress ? 'in_progress' : name;
}

enum TransitionError {
  invalidTransition,
  rescheduleAfterWindow,
  lateConfirmationRequired,
  correctionNotTerminal,
  correctionSameStatus,
  correctionTarget,
}

/// Validates a status change. Returns null when allowed.
///
/// [windowEnded] is true when the occurrence's UTC window is over; the task
/// is then derived "expired" and completing it needs explicit confirmation
/// ([lateConfirmed], IT15).
TransitionError? validateTransition({
  required TaskStatus current,
  required TaskEventType type,
  required bool windowEnded,
  bool lateConfirmed = false,
  TaskStatus? correctionTo,
}) {
  switch (type) {
    case TaskEventType.inProgress:
      return current == TaskStatus.planned
          ? null
          : TransitionError.invalidTransition;
    case TaskEventType.done:
      if (current.isTerminal) return TransitionError.invalidTransition;
      if (windowEnded && !lateConfirmed)
        return TransitionError.lateConfirmationRequired;
      return null;
    case TaskEventType.skipped:
    case TaskEventType.cancelled:
      return current.isTerminal ? TransitionError.invalidTransition : null;
    case TaskEventType.rescheduled:
      if (current.isTerminal) return TransitionError.invalidTransition;
      return windowEnded ? TransitionError.rescheduleAfterWindow : null;
    case TaskEventType.corrected:
      if (!current.isTerminal) return TransitionError.correctionNotTerminal;
      if (correctionTo == null || !correctionTo.isTerminal) {
        return TransitionError.correctionTarget;
      }
      if (correctionTo == current) return TransitionError.correctionSameStatus;
      return null;
  }
}

/// Status after an allowed event.
TaskStatus applyTransition(
  TaskStatus current,
  TaskEventType type, {
  TaskStatus? correctionTo,
}) => switch (type) {
  TaskEventType.inProgress => TaskStatus.inProgress,
  TaskEventType.done => TaskStatus.done,
  TaskEventType.skipped => TaskStatus.skipped,
  TaskEventType.cancelled => TaskStatus.cancelled,
  TaskEventType.rescheduled => current,
  TaskEventType.corrected => correctionTo!,
};
