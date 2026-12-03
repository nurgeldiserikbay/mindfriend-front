import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:timezone/timezone.dart' as tz;

import '../core/engine/notification_policy.dart';
import '../core/engine/task_transitions.dart';
import '../core/time/local_date.dart';
import '../core/time/zoned_time.dart';
import 'db/tx.dart';
import 'program_repository.dart';

enum TaskConflictKind {
  unknownOccurrence,

  /// Same operation id, different request (IT11).
  operationPayloadMismatch,

  /// expectedRevision differs from current (IT12).
  staleRevision,

  /// Transition rule violated (IT13, IT15).
  invalidTransition,

  /// Target date already at the daily cap.
  capExceeded,

  /// Target date in the past or local time does not exist.
  invalidTarget,
}

class TaskConflict implements Exception {
  TaskConflict(this.kind, [this.transitionError]);

  final TaskConflictKind kind;
  final TransitionError? transitionError;

  @override
  String toString() => 'TaskConflict(${kind.name}, ${transitionError?.name})';
}

class TaskEventResult {
  const TaskEventResult({
    required this.occurrence,
    required this.eventSequence,
    required this.replayed,
  });

  final OccurrenceView occurrence;
  final int eventSequence;

  /// True when an identical retry returned the recorded outcome (IT11).
  final bool replayed;
}

/// Append-only task events with an atomic projection (ADR-09, doc 38).
/// Payloads carry structural fields only, never user free text (doc 22 ART-02).
class TaskRepository {
  TaskRepository(this._db, {required this.now});

  final Database _db;
  final int Function() now;

  /// Applies one user action. Order of checks follows doc 38: operation
  /// identity before revision, then transition rules.
  TaskEventResult apply({
    required String operationId,
    required String occurrenceId,
    required TaskEventType type,
    required int expectedRevision,
    bool lateConfirmed = false,
    TaskStatus? correctionTo,
    LocalDate? rescheduleDate,
    int? rescheduleMinute,
    String? reason,
  }) {
    final request = <String, Object?>{
      'occurrence': occurrenceId,
      'type': type.db,
      'expected_revision': expectedRevision,
      if (lateConfirmed) 'late_confirmed': true,
      if (correctionTo != null) 'correction_to': correctionTo.db,
      if (rescheduleDate != null) 'to_date': rescheduleDate.toString(),
      'to_minute': ?rescheduleMinute,
      'reason': ?reason,
    };
    final requestHash = sha256
        .convert(utf8.encode(jsonEncode(request)))
        .toString();

    return _db.transaction(() {
      final prior = _db.select(
        'SELECT occurrence_id, event_sequence, payload FROM task_event WHERE operation_id = ?',
        [operationId],
      );
      if (prior.isNotEmpty) {
        final payload = jsonDecode(
          prior.first['payload'] as String,
        ) as Map<String, dynamic>;
        if (payload['request_hash'] != requestHash) {
          throw TaskConflict(TaskConflictKind.operationPayloadMismatch);
        }
        return TaskEventResult(
          occurrence: _occurrence(prior.first['occurrence_id'] as String)!,
          eventSequence: prior.first['event_sequence'] as int,
          replayed: true,
        );
      }

      final occ = _occurrence(occurrenceId);
      if (occ == null) throw TaskConflict(TaskConflictKind.unknownOccurrence);
      if (occ.revision != expectedRevision)
        throw TaskConflict(TaskConflictKind.staleRevision);

      final current = TaskStatus.fromDb(occ.status);
      final location = tz.getLocation(occ.timezone);
      final ended = windowEnded(occ, location);
      final error = validateTransition(
        current: current,
        type: type,
        windowEnded: ended,
        lateConfirmed: lateConfirmed,
        correctionTo: correctionTo,
      );
      if (error != null)
        throw TaskConflict(TaskConflictKind.invalidTransition, error);

      final at = now();
      final payload = <String, Object?>{
        'request_hash': requestHash,
        if (type == TaskEventType.done && ended) 'late': true,
        if (type == TaskEventType.done && ended)
          'actual_local_date': localDateOf(location, at).toString(),
        if (type == TaskEventType.corrected) 'replaces_status': current.db,
        if (type == TaskEventType.corrected) 'correction_to': correctionTo!.db,
        'reason': ?reason,
      };

      if (type == TaskEventType.rescheduled) {
        _reschedule(occ, location, rescheduleDate, rescheduleMinute, payload);
      }

      final next = applyTransition(current, type, correctionTo: correctionTo);
      final sequence = occ.lastEventSequence + 1;
      _db.execute(
        'INSERT INTO task_event(operation_id, occurrence_id, type, event_sequence, occurred_at, payload) '
        'VALUES (?, ?, ?, ?, ?, ?)',
        [operationId, occurrenceId, type.db, sequence, at, jsonEncode(payload)],
      );
      _db.execute(
        'UPDATE task_occurrence SET effective_status = ?, last_event_sequence = ?, revision = revision + 1 '
        'WHERE id = ?',
        [next.db, sequence, occurrenceId],
      );
      // Reminder jobs are not touched here: NotificationSync cancels the OS
      // reminder after commit and only then records it as cancelled.
      return TaskEventResult(
        occurrence: _occurrence(occurrenceId)!,
        eventSequence: sequence,
        replayed: false,
      );
    });
  }

  /// Cancels planned occurrences on or after [fromDate] for a lifecycle
  /// change (pause, stop, completion). History stays (BR-12, BR-13).
  int cancelUpcoming(
    String enrollmentId,
    LocalDate fromDate,
    String reason,
    String Function() newId,
  ) {
    final rows = _db.select(
      "SELECT id, revision FROM task_occurrence WHERE enrollment_id = ? AND local_date >= ? "
      "AND effective_status = 'planned'",
      [enrollmentId, fromDate.toString()],
    );
    for (final r in rows) {
      apply(
        operationId: newId(),
        occurrenceId: r['id'] as String,
        type: TaskEventType.cancelled,
        expectedRevision: r['revision'] as int,
        reason: reason,
      );
    }
    return rows.length;
  }

  List<Map<String, Object?>> events(String occurrenceId) => [
    for (final r in _db.select(
      'SELECT type, event_sequence, occurred_at, payload FROM task_event WHERE occurrence_id = ? '
      'ORDER BY event_sequence',
      [occurrenceId],
    ))
      {
        'type': r['type'],
        'sequence': r['event_sequence'],
        'occurred_at': r['occurred_at'],
        'payload': jsonDecode(r['payload'] as String),
      },
  ];

  /// Derived expiry (doc 23): window over, or for an unscheduled task the
  /// local date has passed.
  bool windowEnded(OccurrenceView occ, tz.Location location) {
    final at = now();
    if (occ.windowEndUtc != null) return at >= occ.windowEndUtc!;
    return localDateOf(location, at).isAfter(occ.localDate);
  }

  /// Desired coaching reminders for upcoming planned tasks (BR-16). The OS
  /// adapter schedules these after commit; nothing here calls the OS.
  List<ReminderCandidate> desiredReminders({
    required bool optedIn,
    required bool safetyHold,
    required bool Function(int minute) isQuiet,
  }) => selectReminders(
    optedIn: optedIn,
    safetyHold: safetyHold,
    nowUtc: now(),
    isQuiet: isQuiet,
    candidates: reminderCandidates(),
  );

  /// Unfiltered coaching candidates; [selectReminders] applies the policy.
  List<ReminderCandidate> reminderCandidates() {
    final rows = _db.select(
      "SELECT id, revision, local_date, intended_time, window_start FROM task_occurrence "
      "WHERE effective_status = 'planned' AND window_start IS NOT NULL AND window_start > ?",
      [now()],
    );
    return [
      for (final r in rows)
        ReminderCandidate(
          occurrenceId: r['id'] as String,
          revision: r['revision'] as int,
          localDate: LocalDate.parse(r['local_date'] as String),
          localMinute: _minute(r['intended_time'] as String),
          utcMillis: r['window_start'] as int,
        ),
    ];
  }

  void _reschedule(
    OccurrenceView occ,
    tz.Location location,
    LocalDate? date,
    int? minute,
    Map<String, Object?> payload,
  ) {
    if (date == null) throw TaskConflict(TaskConflictKind.invalidTarget);
    final today = localDateOf(location, now());
    if (date.isBefore(today))
      throw TaskConflict(TaskConflictKind.invalidTarget);

    final cap =
        _db.select(
              'SELECT task_cap FROM enrollment_plan WHERE enrollment_id = ?',
              [occ.enrollmentId],
            ).single['task_cap']
            as int;
    final onTarget =
        _db.select(
              "SELECT count(*) n FROM task_occurrence WHERE enrollment_id = ? AND local_date = ? "
              "AND effective_status <> 'cancelled' AND id <> ?",
              [occ.enrollmentId, date.toString(), occ.id],
            ).single['n']
            as int;
    if (onTarget >= cap) throw TaskConflict(TaskConflictKind.capExceeded);

    int? start;
    int? end;
    int? offset;
    if (minute != null) {
      final resolved = resolveLocalTime(location, date, minute);
      if (resolved == null) throw TaskConflict(TaskConflictKind.invalidTarget);
      if (resolved.utcMillis <= now())
        throw TaskConflict(TaskConflictKind.invalidTarget);
      final length = occ.windowStartUtc != null && occ.windowEndUtc != null
          ? occ.windowEndUtc! - occ.windowStartUtc!
          : 60 * 60000;
      start = resolved.utcMillis;
      end = start + length;
      offset = resolved.offsetMinutes;
    }
    payload['from_date'] = occ.localDate.toString();
    payload['to_date'] = date.toString();
    if (minute != null) {
      payload['to_minute'] = minute;
      // The window this event set, so sync sends it even after later edits.
      payload['to_window_start'] = start;
      payload['to_window_end'] = end;
    }
    _db.execute(
      'UPDATE task_occurrence SET local_date = ?, intended_time = ?, offset_minutes = ?, '
      'window_start = ?, window_end = ? WHERE id = ?',
      [
        date.toString(),
        minute == null
            ? null
            : '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}',
        offset,
        start,
        end,
        occ.id,
      ],
    );
  }

  OccurrenceView? _occurrence(String id) {
    final rows = _db.select('SELECT * FROM task_occurrence WHERE id = ?', [id]);
    return rows.isEmpty ? null : OccurrenceView.fromRow(rows.first);
  }

  static int _minute(String hhmm) =>
      int.parse(hhmm.substring(0, 2)) * 60 + int.parse(hhmm.substring(3, 5));
}
