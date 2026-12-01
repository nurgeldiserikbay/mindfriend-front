import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../core/engine/scheduler.dart';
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
    if (e != null) _project(e.id, hold: false, epoch: current.epoch);
    return state;
  });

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
