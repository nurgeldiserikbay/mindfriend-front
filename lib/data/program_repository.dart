import 'package:sqlite3/sqlite3.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:uuid/uuid.dart';

import '../core/catalog/catalog.dart';
import '../core/engine/scheduler.dart';
import '../core/time/local_date.dart';
import 'task_repository.dart';

/// Content package with the same version but different bytes (ADR-07).
class ContentConflict implements Exception {
  ContentConflict(this.message);
  final String message;
  @override
  String toString() => 'ContentConflict: $message';
}

/// BR-02: a nonterminal primary enrollment already exists.
class ExistingEnrollment implements Exception {
  ExistingEnrollment(this.enrollmentId);
  final String enrollmentId;
}

/// HOLD-10: no new enrollment while the workspace safety hold is active.
class SafetyHoldActive implements Exception {}

class EnrollmentView {
  const EnrollmentView({
    required this.id,
    required this.programId,
    required this.version,
    required this.locale,
    required this.state,
    required this.timezone,
    required this.revision,
    required this.stage,
    required this.taskCap,
    required this.windows,
    required this.startLocalDate,
    required this.baselineStartLocalDate,
  });

  final String id;
  final String programId;
  final String version;
  final String locale;
  final EnrollmentState state;
  final String timezone;
  final int revision;
  final Stage stage;
  final int taskCap;
  final DailyWindows windows;
  final LocalDate startLocalDate;
  final LocalDate? baselineStartLocalDate;
}

class OccurrenceView {
  const OccurrenceView({
    required this.id,
    required this.enrollmentId,
    required this.cardId,
    required this.sequence,
    required this.localDate,
    required this.intendedMinute,
    required this.timezone,
    required this.offsetMinutes,
    required this.windowStartUtc,
    required this.windowEndUtc,
    required this.status,
    required this.revision,
    required this.lastEventSequence,
  });

  factory OccurrenceView.fromRow(Row r) {
    final time = r['intended_time'] as String?;
    return OccurrenceView(
      id: r['id'] as String,
      enrollmentId: r['enrollment_id'] as String,
      cardId: r['card_id'] as String,
      sequence: r['sequence'] as int,
      localDate: LocalDate.parse(r['local_date'] as String),
      intendedMinute: time == null
          ? null
          : int.parse(time.substring(0, 2)) * 60 +
                int.parse(time.substring(3, 5)),
      timezone: r['timezone'] as String,
      offsetMinutes: r['offset_minutes'] as int?,
      windowStartUtc: r['window_start'] as int?,
      windowEndUtc: r['window_end'] as int?,
      status: r['effective_status'] as String,
      revision: r['revision'] as int,
      lastEventSequence: r['last_event_sequence'] as int,
    );
  }

  final String id;
  final String enrollmentId;
  final String cardId;
  final int sequence;
  final LocalDate localDate;
  final int? intendedMinute;
  final String timezone;
  final int? offsetMinutes;
  final int? windowStartUtc;
  final int? windowEndUtc;
  final String status;
  final int revision;
  final int lastEventSequence;

  bool get isUnscheduled => intendedMinute == null;
}

String _hhmm(int minute) =>
    '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';

/// Local program lifecycle and daily generation over the workspace database.
class ProgramRepository {
  ProgramRepository(
    this._db, {
    required this.catalog,
    required this.now,
    required this.publicBuild,
    Uuid? uuid,
  }) : _uuid = uuid ?? const Uuid();

  final Database _db;
  final ContentPackage catalog;
  final int Function() now;
  final bool publicBuild;
  final Uuid _uuid;

  /// Development package has no signature yet (ADR-14 lands in S5).
  static const unsignedDevSignature = 'unsigned-dev';

  /// Installs [catalog] rows idempotently. Same version with different bytes
  /// is rejected: approved content is immutable (ADR-07).
  void installCatalog({int? expiresAt}) {
    _transaction(() {
      for (final program in catalog.programs) {
        final existing = _db.select(
          'SELECT hash FROM content_package WHERE program_id = ? AND version = ? AND locale = ?',
          [program.id, catalog.version, catalog.locale],
        );
        if (existing.isNotEmpty) {
          if (existing.first['hash'] != catalog.hash) {
            throw ContentConflict('${program.id}@${catalog.version} changed');
          }
          continue;
        }
        _db.execute(
          'INSERT INTO content_package(program_id, version, locale, hash, signature, expires_at, revoked) '
          'VALUES (?, ?, ?, ?, ?, ?, 0)',
          [
            program.id,
            catalog.version,
            catalog.locale,
            catalog.hash,
            unsignedDevSignature,
            expiresAt ?? 253402300799000, // 9999-12-31: no expiry until signed packages exist
          ],
        );
        for (final card in program.cards) {
          _db.execute(
            'INSERT INTO program_card(program_id, version, locale, card_id, content_hash) VALUES (?, ?, ?, ?, ?)',
            [
              program.id,
              catalog.version,
              catalog.locale,
              card.id,
              catalog.hash,
            ],
          );
        }
      }
    });
  }

  bool get safetyHold =>
      (_db
                  .select('SELECT hold FROM safety_control WHERE id = 1')
                  .firstOrNull?['hold']
              as int? ??
          0) ==
      1;

  EnrollmentView? currentEnrollment() {
    final rows = _db.select(
      "SELECT e.*, p.* FROM enrollment e JOIN enrollment_plan p ON p.enrollment_id = e.id "
      "WHERE e.state IN ('baseline','active','maintenance','paused')",
    );
    return rows.isEmpty ? null : _enrollment(rows.first);
  }

  EnrollmentView? enrollment(String id) {
    final rows = _db.select(
      'SELECT e.*, p.* FROM enrollment e JOIN enrollment_plan p ON p.enrollment_id = e.id WHERE e.id = ?',
      [id],
    );
    return rows.isEmpty ? null : _enrollment(rows.first);
  }

  /// U03/U04. [withBaseline] starts optional observation (BR-04); otherwise
  /// tasks start today.
  EnrollmentView enroll({
    required String programId,
    required bool withBaseline,
    required LocalDate today,
    required String timezone,
  }) {
    if (catalog.program(programId) == null) {
      throw ArgumentError.value(programId, 'programId', 'unknown program');
    }
    tz.getLocation(timezone); // throws for invalid IANA zone (OBS-05 analogue)
    final id = _uuid.v4();
    _transaction(() {
      if (safetyHold) throw SafetyHoldActive();
      final existing = currentEnrollment();
      if (existing != null) throw ExistingEnrollment(existing.id);
      final state = withBaseline
          ? EnrollmentState.baseline
          : EnrollmentState.active;
      _db.execute(
        'INSERT INTO enrollment(id, program_id, version, locale, state, safety_hold, hold_epoch, timezone, revision) '
        'VALUES (?, ?, ?, ?, ?, 0, 0, ?, 1)',
        [id, programId, catalog.version, catalog.locale, state.name, timezone],
      );
      _db.execute(
        'INSERT INTO enrollment_plan(enrollment_id, stage, task_cap, available_start, available_end, '
        'quiet_start, quiet_end, start_local_date, baseline_start_local_date, revision) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1)',
        [
          id,
          Stage.selection.name,
          PlanDefaults.taskCap,
          PlanDefaults.windowStartMinute,
          PlanDefaults.windowEndMinute,
          PlanDefaults.quietStartMinute,
          PlanDefaults.quietEndMinute,
          today.toString(),
          withBaseline ? today.toString() : null,
        ],
      );
      _transition(id, 'state', null, state.name);
    });
    return enrollment(id)!;
  }

  /// Explicit end of baseline (user action; no automatic start of tasks).
  void startTasks(String enrollmentId) => _transaction(() {
    final e = _require(enrollmentId);
    if (e.state != EnrollmentState.baseline) {
      throw StateError('not in baseline');
    }
    _setState(e, EnrollmentState.active);
  });

  /// Explicit acceptance of the next stage (doc 23: no forced advance).
  void acceptNextStage(String enrollmentId) => _transaction(() {
    final e = _require(enrollmentId);
    final next = e.stage.next;
    if (next == null) throw StateError('already in last stage');
    _db.execute(
      'UPDATE enrollment_plan SET stage = ?, revision = revision + 1 WHERE enrollment_id = ?',
      [next.name, enrollmentId],
    );
    if (next == Stage.maintenance && e.state == EnrollmentState.active) {
      _setState(e, EnrollmentState.maintenance);
    }
    _transition(enrollmentId, 'stage', e.stage.name, next.name);
  });

  /// Task events for this workspace (shares the database and clock).
  late final TaskRepository tasks = TaskRepository(_db, now: now);

  /// BR-13: pause stops new tasks; planned tasks from today are cancelled.
  void pause(
    String enrollmentId, {
    required LocalDate today,
    String reason = 'paused',
  }) => _transaction(() {
    final e = _require(enrollmentId);
    if (e.state != EnrollmentState.baseline &&
        e.state != EnrollmentState.active &&
        e.state != EnrollmentState.maintenance) {
      throw StateError('cannot pause from ${e.state.name}');
    }
    _db.execute(
      'UPDATE enrollment_plan SET paused_from = ?, revision = revision + 1 WHERE enrollment_id = ?',
      [e.state.name, enrollmentId],
    );
    _setState(e, EnrollmentState.paused);
    if (reason != 'paused') _transition(enrollmentId, 'cause', null, reason);
    tasks.cancelUpcoming(enrollmentId, today, reason, _uuid.v4);
  });

  /// Explicit resume to the prior state; creates no backlog (ENG-06). Not
  /// allowed while the safety hold is active (doc 45: generic resume 409).
  void resume(String enrollmentId) => _transaction(() {
    final e = _require(enrollmentId);
    if (e.state != EnrollmentState.paused) throw StateError('not paused');
    if (safetyHold) throw SafetyHoldActive();
    final from =
        _db.select(
              'SELECT paused_from FROM enrollment_plan WHERE enrollment_id = ?',
              [enrollmentId],
            ).single['paused_from']
            as String?;
    _db.execute(
      'UPDATE enrollment_plan SET paused_from = NULL, revision = revision + 1 WHERE enrollment_id = ?',
      [enrollmentId],
    );
    _setState(e, EnrollmentState.values.byName(from ?? 'active'));
  });

  /// BR-12: stop is terminal; planned tasks from today are cancelled,
  /// history is kept.
  void stop(String enrollmentId, {required LocalDate today}) =>
      _finish(enrollmentId, EnrollmentState.stopped, today);

  /// Finishing after the last card (open product question; see docs/s2-01).
  void complete(String enrollmentId, {required LocalDate today}) =>
      _finish(enrollmentId, EnrollmentState.completed, today);

  /// BR-05: user cap 0..3; above 3 rejected. Never increased automatically.
  void setTaskCap(String enrollmentId, int cap) => _transaction(() {
    if (cap < 0 || cap > PlanDefaults.maxTaskCap) {
      throw RangeError.range(cap, 0, PlanDefaults.maxTaskCap, 'cap');
    }
    _require(enrollmentId);
    _db.execute(
      'UPDATE enrollment_plan SET task_cap = ?, revision = revision + 1 WHERE enrollment_id = ?',
      [cap, enrollmentId],
    );
  });

  void _finish(String enrollmentId, EnrollmentState target, LocalDate today) =>
      _transaction(() {
        final e = _require(enrollmentId);
        if (e.state.isTerminal) throw StateError('already ${e.state.name}');
        if (target == EnrollmentState.completed &&
            e.state != EnrollmentState.active &&
            e.state != EnrollmentState.maintenance) {
          throw StateError('cannot complete from ${e.state.name}');
        }
        _setState(e, target);
        tasks.cancelUpcoming(enrollmentId, today, target.name, _uuid.v4);
      });

  /// Reconciles today's generation (doc 23). Safe to call repeatedly: the
  /// unique (enrollment, card, sequence) key and one-new-card rule make it
  /// idempotent (ENG-02).
  SchedulerResult generateToday({required LocalDate today}) {
    late SchedulerResult result;
    _transaction(() {
      final e = currentEnrollment();
      if (e == null) {
        result = const NoNewTask(NoTaskReason.notActive);
        return;
      }
      result = planToday(_input(e, today));
      if (result case NewTask(:final occurrence)) {
        _insertOccurrence(e, occurrence);
      }
    });
    return result;
  }

  /// Explicit repeat of an offered card; null when it would exceed the cap.
  OccurrenceView? repeatCard(String cardId, {required LocalDate today}) {
    OccurrenceView? created;
    _transaction(() {
      final e = currentEnrollment();
      if (e == null) return;
      final planned = planRepeat(_input(e, today), cardId);
      if (planned == null) return;
      created = _insertOccurrence(e, planned);
    });
    return created;
  }

  List<OccurrenceView> occurrencesOn(LocalDate date, {String? enrollmentId}) {
    final id = enrollmentId ?? currentEnrollment()?.id;
    if (id == null) return const [];
    return [
      for (final r in _db.select(
        'SELECT * FROM task_occurrence WHERE enrollment_id = ? AND local_date = ? '
        'ORDER BY intended_time IS NULL, intended_time, sequence',
        [id, date.toString()],
      ))
        OccurrenceView.fromRow(r),
    ];
  }

  List<OccurrenceView> occurrences(String enrollmentId) => [
    for (final r in _db.select(
      'SELECT * FROM task_occurrence WHERE enrollment_id = ? ORDER BY local_date, sequence',
      [enrollmentId],
    ))
      OccurrenceView.fromRow(r),
  ];

  /// U06/UX18: false once the pinned package is revoked or expired.
  bool contentUsable(String enrollmentId) {
    final e = enrollment(enrollmentId);
    return e != null && _contentUsable(e);
  }

  bool _contentUsable(EnrollmentView e) {
    final rows = _db.select(
      'SELECT expires_at, revoked FROM content_package WHERE program_id = ? AND version = ? AND locale = ?',
      [e.programId, e.version, e.locale],
    );
    if (rows.isEmpty) return false;
    return rows.first['revoked'] == 0 &&
        (rows.first['expires_at'] as int) > now();
  }

  SchedulerInput _input(EnrollmentView e, LocalDate today) => SchedulerInput(
    program: catalog.program(e.programId)!,
    state: e.state,
    stage: e.stage,
    safetyHold: safetyHold,
    taskCap: e.taskCap,
    contentUsable: _contentUsable(e),
    windows: e.windows,
    location: tz.getLocation(e.timezone),
    today: today,
    existing: [
      for (final o in occurrences(e.id))
        ExistingOccurrence(
          cardId: o.cardId,
          sequence: o.sequence,
          localDate: o.localDate,
          status: o.status,
        ),
    ],
    publicBuild: publicBuild,
  );

  OccurrenceView _insertOccurrence(EnrollmentView e, PlannedOccurrence p) {
    final id = _uuid.v4();
    _db.execute(
      'INSERT INTO task_occurrence(id, enrollment_id, card_id, program_id, version, locale, sequence, '
      'local_date, intended_time, timezone, offset_minutes, window_start, window_end, revision) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1) '
      'ON CONFLICT(enrollment_id, card_id, sequence) DO NOTHING',
      [
        id,
        e.id,
        p.cardId,
        e.programId,
        e.version,
        e.locale,
        p.sequence,
        p.localDate.toString(),
        p.intendedMinute == null ? null : _hhmm(p.intendedMinute!),
        e.timezone,
        p.offsetMinutes,
        p.windowStartUtc,
        p.windowEndUtc,
      ],
    );
    return OccurrenceView.fromRow(
      _db.select(
        'SELECT * FROM task_occurrence WHERE enrollment_id = ? AND card_id = ? AND sequence = ?',
        [e.id, p.cardId, p.sequence],
      ).single,
    );
  }

  void _setState(EnrollmentView e, EnrollmentState next) {
    _db.execute(
      'UPDATE enrollment SET state = ?, revision = revision + 1 WHERE id = ?',
      [next.name, e.id],
    );
    _transition(e.id, 'state', e.state.name, next.name);
  }

  void _transition(String enrollmentId, String kind, String? from, String to) {
    _db.execute(
      'INSERT INTO enrollment_transition(id, enrollment_id, kind, from_value, to_value, occurred_at) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [_uuid.v4(), enrollmentId, kind, from, to, now()],
    );
  }

  EnrollmentView _require(String id) {
    final e = enrollment(id);
    if (e == null) {
      throw ArgumentError.value(id, 'enrollmentId', 'unknown enrollment');
    }
    return e;
  }

  EnrollmentView _enrollment(Row r) => EnrollmentView(
    id: r['id'] as String,
    programId: r['program_id'] as String,
    version: r['version'] as String,
    locale: r['locale'] as String,
    state: EnrollmentState.values.byName(r['state'] as String),
    timezone: r['timezone'] as String,
    revision: r['revision'] as int,
    stage: Stage.values.byName(r['stage'] as String),
    taskCap: r['task_cap'] as int,
    windows: DailyWindows(
      availableStart: r['available_start'] as int,
      availableEnd: r['available_end'] as int,
      quietStart: r['quiet_start'] as int,
      quietEnd: r['quiet_end'] as int,
    ),
    startLocalDate: LocalDate.parse(r['start_local_date'] as String),
    baselineStartLocalDate: r['baseline_start_local_date'] == null
        ? null
        : LocalDate.parse(r['baseline_start_local_date'] as String),
  );

  /// Runs [body] in a transaction; nested calls join the outer one.
  void _transaction(void Function() body) {
    if (!_db.autocommit) {
      body();
      return;
    }
    _db.execute('BEGIN IMMEDIATE');
    try {
      body();
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }
}
