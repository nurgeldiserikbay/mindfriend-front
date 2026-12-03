import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../core/engine/scheduler.dart';
import '../core/engine/task_transitions.dart';
import '../core/time/local_date.dart';
import 'db/tx.dart';
import 'program_repository.dart';

/// Where an explicit danger signal came from (doc 54 §1). Opening support,
/// low ratings, journal text, AI or usage data are never signals.
enum DangerSignal { sigA, sigB }

extension on DangerSignal {
  String get db => this == DangerSignal.sigA ? 'sig_a' : 'sig_b';
}

class HoldState {
  const HoldState({required this.active, required this.epoch});

  final bool active;
  final int epoch;
}

enum ReleaseRejection { confirmationRequired, notHeld, staleEpoch }

class ReleaseRejected implements Exception {
  const ReleaseRejected(this.reason);
  final ReleaseRejection reason;
}

/// Local safety hold (docs 45, 54, ADR-22). `safety_control` is the only
/// authority; the enrollment fields are a projection written in the same
/// transaction. Works offline and without an account; nothing is sent
/// anywhere and no third party is contacted.
class SafetyRepository {
  SafetyRepository(
    this._db, {
    required this.programs,
    required this.now,
    Uuid? uuid,
  }) : _uuid = uuid ?? const Uuid();

  final Database _db;
  final ProgramRepository programs;
  final int Function() now;
  final Uuid _uuid;

  HoldState get state {
    final row = _db
        .select('SELECT hold, hold_epoch FROM safety_control WHERE id = 1')
        .first;
    return HoldState(active: row['hold'] == 1, epoch: row['hold_epoch'] as int);
  }

  /// Activates immediately: hold on, epoch + 1, the nonterminal program
  /// paused with planned tasks cancelled, pending proposals expired.
  /// Exact retry of [operationId] changes nothing (HOLD-02).
  HoldState activate({
    required String operationId,
    required DangerSignal source,
    required LocalDate today,
  }) => _db.transaction(() {
    if (_seen(operationId)) return state;
    final epoch = state.epoch + 1;
    _db.execute(
      'UPDATE safety_control SET hold = 1, hold_epoch = ?, updated_at = ? WHERE id = 1',
      [epoch, now()],
    );
    _record(operationId, 'activate', source.db, epoch);
    // HOLD-06: restrictions switch off and never come back by themselves.
    _db.execute(
      'UPDATE safety_control SET disable_epoch = disable_epoch + 1 WHERE id = 1',
    );
    _db.execute(
      "UPDATE restriction_rule SET state = 'disabled', revision = revision + 1 WHERE state = 'authorized'",
    );
    final e = programs.currentEnrollment();
    if (e != null) {
      if (e.state == EnrollmentState.baseline ||
          e.state == EnrollmentState.active ||
          e.state == EnrollmentState.maintenance) {
        programs.pause(e.id, today: today, reason: 'paused_by_hold');
      }
      _project(e.id, hold: true, epoch: epoch);
      _db.execute(
        "UPDATE proposal SET status = 'expired' WHERE enrollment_id = ? AND status = 'pending'",
        [e.id],
      );
      _enqueue(operationId, e.id, 'activate', epoch, null);
    }
    return state;
  });

  /// Dedicated release (doc 45): needs explicit confirmation and the epoch
  /// the user saw, so a newer activation always wins (HOLD-05). The program
  /// stays paused; resume is a separate action (HOLD-04, UX23).
  HoldState release({
    required String operationId,
    required bool confirmed,
    required int expectedEpoch,
  }) => _db.transaction(() {
    if (_seen(operationId)) return state;
    if (!confirmed) {
      throw const ReleaseRejected(ReleaseRejection.confirmationRequired);
    }
    final current = state;
    if (!current.active) throw const ReleaseRejected(ReleaseRejection.notHeld);
    if (current.epoch != expectedEpoch) {
      throw const ReleaseRejected(ReleaseRejection.staleEpoch);
    }
    _db.execute(
      'UPDATE safety_control SET hold = 0, updated_at = ? WHERE id = 1',
      [now()],
    );
    _record(operationId, 'release', null, current.epoch);
    final e = programs.currentEnrollment();
    if (e != null) {
      _project(e.id, hold: false, epoch: current.epoch);
      final server = _serverHold(e.id);
      _enqueue(
        operationId,
        e.id,
        'release',
        server.epoch,
        server.revision < 1 ? 1 : server.revision,
      );
    }
    return state;
  });

  /// The account's hold changed on another device (doc 45). Applied like a
  /// local activation or release, but nothing is queued for the server,
  /// which already has it. A remote release only arrives here when this
  /// device has no activation of its own still to send.
  HoldState adoptRemote({required bool hold, required LocalDate today}) =>
      _db.transaction(() {
        final current = state;
        if (current.active == hold) return current;
        if (hold) {
          final epoch = current.epoch + 1;
          _db.execute(
            'UPDATE safety_control SET hold = 1, hold_epoch = ?, disable_epoch = disable_epoch + 1, '
            'updated_at = ? WHERE id = 1',
            [epoch, now()],
          );
          _record(_uuid.v4(), 'activate', null, epoch);
          _db.execute(
            "UPDATE restriction_rule SET state = 'disabled', revision = revision + 1 WHERE state = 'authorized'",
          );
          final e = programs.currentEnrollment();
          if (e != null) {
            if (e.state == EnrollmentState.baseline ||
                e.state == EnrollmentState.active ||
                e.state == EnrollmentState.maintenance) {
              programs.pause(e.id, today: today, reason: 'paused_by_hold');
            } else if (e.state == EnrollmentState.paused) {
              // Paused by the server already: tasks the server knows are
              // cancelled by the device that held; this device cancels the
              // ones only it has.
              for (final r in _db.select(
                "SELECT id, revision FROM task_occurrence t WHERE enrollment_id = ? AND local_date >= ? "
                "AND effective_status = 'planned' AND NOT EXISTS (SELECT 1 FROM sync_shadow s "
                "WHERE s.entity = 'task_create' AND s.id = t.id AND s.server_revision > 0)",
                [e.id, today.toString()],
              )) {
                programs.tasks.apply(
                  operationId: _uuid.v4(),
                  occurrenceId: r['id'] as String,
                  type: TaskEventType.cancelled,
                  expectedRevision: r['revision'] as int,
                  reason: 'paused_by_hold',
                );
              }
            }
            _project(e.id, hold: true, epoch: epoch);
            _db.execute(
              "UPDATE proposal SET status = 'expired' WHERE enrollment_id = ? AND status = 'pending'",
              [e.id],
            );
          }
        } else {
          _db.execute(
            'UPDATE safety_control SET hold = 0, updated_at = ? WHERE id = 1',
            [now()],
          );
          _record(_uuid.v4(), 'release', null, current.epoch);
          final e = programs.currentEnrollment();
          if (e != null) _project(e.id, hold: false, epoch: current.epoch);
        }
        return state;
      });

  /// Server hold epoch and revision this device last saw for [enrollmentId],
  /// counting its own activations not sent yet (each raises the epoch).
  ({int epoch, int revision}) _serverHold(String enrollmentId) {
    final shadow = _db.select(
      "SELECT server_revision, json_extract(remote_payload, '\$.holdEpoch') AS epoch "
      "FROM sync_shadow WHERE entity = 'enrollment' AND id = ?",
      [enrollmentId],
    ).firstOrNull;
    final pending =
        _db.select(
              "SELECT count(*) n FROM hold_outbox WHERE enrollment_id = ? AND action = 'activate' "
              "AND status IN ('pending','sending')",
              [enrollmentId],
            ).first['n']
            as int;
    return (
      epoch: ((shadow?['epoch'] as int?) ?? 0) + pending,
      revision: (shadow?['server_revision'] as int?) ?? 0,
    );
  }

  /// Queued for the account's server; a guest workspace never sends it.
  void _enqueue(
    String operationId,
    String enrollmentId,
    String action,
    int epoch,
    int? expectedRevision,
  ) => _db.execute(
    'INSERT OR IGNORE INTO hold_outbox(operation_id, enrollment_id, action, hold_epoch, expected_revision, created_at, status) '
    "VALUES (?, ?, ?, ?, ?, ?, 'pending')",
    [operationId, enrollmentId, action, epoch, expectedRevision, now()],
  );

  bool _seen(String operationId) => _db.select(
    'SELECT 1 FROM safety_operation WHERE operation_id = ?',
    [operationId],
  ).isNotEmpty;

  void _record(String operationId, String action, String? source, int epoch) =>
      _db.execute(
        'INSERT INTO safety_operation(operation_id, action, source, hold_epoch, occurred_at) VALUES (?, ?, ?, ?, ?)',
        [operationId, action, source, epoch, now()],
      );

  void _project(
    String enrollmentId, {
    required bool hold,
    required int epoch,
  }) => _db.execute(
    'UPDATE enrollment SET safety_hold = ?, hold_epoch = ?, revision = revision + 1 WHERE id = ?',
    [if (hold) 1 else 0, epoch, enrollmentId],
  );

  String newOperationId() => _uuid.v4();
}
