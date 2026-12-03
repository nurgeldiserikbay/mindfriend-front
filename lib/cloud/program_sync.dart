import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../data/db/tx.dart';
import 'cloud_api.dart';
import 'cloud_auth.dart';

/// Outbox and shadow names of the program entities (C24/C64, doc 46).
abstract final class ProgramEntity {
  static const enrollment = 'enrollment';
  static const transition = 'enrollment_transition';
  static const task = 'task_create';
  static const event = 'task_event';

  static const all = {enrollment, transition, task, event};
}

/// Outbox entity → SyncChange kind.
const programKinds = {
  ProgramEntity.enrollment: 'enrollment',
  ProgramEntity.transition: 'enrollmentTransition',
  ProgramEntity.task: 'taskCreate',
  ProgramEntity.event: 'taskEvent',
};

/// Feed kind → shadow entity.
const programRemote = {
  'enrollment': ProgramEntity.enrollment,
  'enrollmentTransition': ProgramEntity.transition,
  'task': ProgramEntity.task,
};

/// Applies a hold state seen on the server to this device (doc 45): an
/// activation from another device holds this one too; a release elsewhere
/// lifts it here unless this device has an activation still to send.
typedef RemoteHold = void Function(bool hold);

String _iso(int? millis) => millis == null
    ? ''
    : DateTime.fromMillisecondsSinceEpoch(
        millis,
        isUtc: true,
      ).toIso8601String();

int? _millis(Object? iso) =>
    iso == null ? null : DateTime.parse(iso as String).millisecondsSinceEpoch;

/// Program part of the two-way sync (owner decision 2026-12-03): the device
/// builds enrollments, plans, tasks and events offline; the server checks
/// and stores them; other devices receive them. Runs inside the caller's
/// transactions; never writes free text (codes and structure only).
class ProgramSync {
  ProgramSync(this._db, this._session, {Uuid? uuid, this.onRemoteHold})
    : _uuid = uuid ?? const Uuid();

  final Database _db;
  final CloudSession _session;
  final Uuid _uuid;
  final RemoteHold? onRemoteHold;

  // ---- collect ---------------------------------------------------------

  /// Queues local program changes that are not in the outbox yet. The
  /// enrollment is always current state; tasks, events and transitions are
  /// history and were baselined at the consent grant (doc 28).
  int collect() {
    var queued = 0;
    for (final r in _db.select(
      'SELECT e.*, p.*, e.revision + p.revision AS sync_rev, s.local_revision AS s_local, '
      's.server_revision AS s_server, s.remote_payload AS s_remote '
      'FROM enrollment e JOIN enrollment_plan p ON p.enrollment_id = e.id '
      "LEFT JOIN sync_shadow s ON s.entity = 'enrollment' AND s.id = e.id "
      'WHERE (s.id IS NULL OR e.revision + p.revision > s.local_revision) '
      "AND NOT EXISTS (SELECT 1 FROM outbox o WHERE o.entity = 'enrollment' "
      "AND json_extract(o.payload, '\$.entityId') = e.id)",
    )) {
      final wire = enrollmentWire(r);
      final remote = r['s_remote'] as String?;
      if (remote != null &&
          jsonEncode(
                comparable((jsonDecode(remote) as Map).cast<String, Object?>()),
              ) ==
              jsonEncode(wire)) {
        // Only the hold projection or nothing synced changed.
        _db.execute(
          "UPDATE sync_shadow SET local_revision = ? WHERE entity = 'enrollment' AND id = ?",
          [r['sync_rev'], r['id']],
        );
        continue;
      }
      _queue(
        ProgramEntity.enrollment,
        r['id'] as String,
        (r['s_server'] as int?) ?? 0,
        r['sync_rev'] as int,
        wire,
      );
      queued++;
    }
    for (final r in _db.select(
      'SELECT t.* FROM enrollment_transition t WHERE NOT EXISTS '
      "(SELECT 1 FROM sync_shadow s WHERE s.entity = 'enrollment_transition' AND s.id = t.id) "
      "AND NOT EXISTS (SELECT 1 FROM outbox o WHERE o.entity = 'enrollment_transition' "
      "AND json_extract(o.payload, '\$.entityId') = t.id) ORDER BY t.occurred_at, t.rowid",
    )) {
      _queue(ProgramEntity.transition, r['id'] as String, 0, 1, {
        'enrollmentId': r['enrollment_id'],
        'kind': r['kind'],
        'from': r['from_value'],
        'to': r['to_value'],
        'occurredAt': _iso(r['occurred_at'] as int),
      });
      queued++;
    }
    for (final r in _db.select(
      'SELECT t.* FROM task_occurrence t WHERE NOT EXISTS '
      "(SELECT 1 FROM sync_shadow s WHERE s.entity = 'task_create' AND s.id = t.id) "
      "AND NOT EXISTS (SELECT 1 FROM outbox o WHERE o.entity = 'task_create' "
      "AND json_extract(o.payload, '\$.entityId') = t.id) ORDER BY t.local_date, t.sequence",
    )) {
      _queue(
        ProgramEntity.task,
        r['id'] as String,
        0,
        r['revision'] as int,
        _taskWire(r),
      );
      queued++;
    }
    for (final r in _db.select(
      'SELECT ev.*, o.timezone, o.local_date, o.window_start, o.window_end FROM task_event ev '
      'JOIN task_occurrence o ON o.id = ev.occurrence_id WHERE NOT EXISTS '
      "(SELECT 1 FROM sync_shadow s WHERE s.entity = 'task_event' AND s.id = ev.operation_id) "
      "AND NOT EXISTS (SELECT 1 FROM outbox x WHERE x.entity = 'task_event' AND x.operation_id = ev.operation_id) "
      'ORDER BY ev.occurrence_id, ev.event_sequence',
    )) {
      final wire = _eventWire(r);
      if (wire == null) {
        // Not expressible on the server (a correction with no earlier
        // final event): stays on this device.
        _shadow(ProgramEntity.event, r['operation_id'] as String, 1, 0, null);
        continue;
      }
      // The event keeps its own id as the operation id (C45).
      _db.execute(
        'INSERT INTO outbox(operation_id, entity, base_revision, payload, purpose, status) '
        "VALUES (?, 'task_event', 0, ?, 'sync', 'pending')",
        [
          r['operation_id'],
          jsonEncode({
            'entityId': r['occurrence_id'],
            'localRevision': r['event_sequence'],
            'sequence': r['event_sequence'],
            'payload': wire,
          }),
        ],
      );
      queued++;
    }
    return queued;
  }

  /// Marks history recorded before the consent grant as local only.
  static void baseline(Database db) {
    db.execute(
      "INSERT OR IGNORE INTO sync_shadow SELECT 'enrollment_transition', id, 1, 0, NULL FROM enrollment_transition",
    );
    db.execute(
      "INSERT OR IGNORE INTO sync_shadow SELECT 'task_create', id, revision, 0, NULL FROM task_occurrence",
    );
    db.execute(
      "INSERT OR IGNORE INTO sync_shadow SELECT 'task_event', operation_id, 1, 0, NULL FROM task_event",
    );
  }

  void _queue(
    String entity,
    String id,
    int base,
    int localRevision,
    Map<String, Object?> wire,
  ) => _db.execute(
    'INSERT INTO outbox(operation_id, entity, base_revision, payload, purpose, status) '
    "VALUES (?, ?, ?, ?, 'sync', 'pending')",
    [
      _uuid.v4(),
      entity,
      base,
      jsonEncode({
        'entityId': id,
        'localRevision': localRevision,
        'payload': wire,
      }),
    ],
  );

  /// EnrollmentSync wire form of a local enrollment + plan row.
  static Map<String, Object?> enrollmentWire(Row r) {
    final state = r['state'] as String;
    return {
      'programId': r['program_id'],
      'version': r['version'],
      'locale': r['locale'],
      'timezone': r['timezone'],
      'state': state,
      'pausedFrom': state == 'paused'
          ? (r['paused_from'] as String?) ?? 'active'
          : null,
      'plan': {
        'stage': r['stage'],
        'taskCap': r['task_cap'],
        'availableStart': r['available_start'],
        'availableEnd': r['available_end'],
        'quietStart': r['quiet_start'],
        'quietEnd': r['quiet_end'],
        'startLocalDate': r['start_local_date'],
        'baselineStartLocalDate': r['baseline_start_local_date'],
      },
    };
  }

  /// The EnrollmentSync part of a server view (or of a wire form).
  static Map<String, Object?> comparable(Map<String, Object?> p) => {
    'programId': p['programId'],
    'version': p['version'],
    'locale': p['locale'],
    'timezone': p['timezone'],
    'state': p['state'],
    'pausedFrom': p['pausedFrom'],
    'plan': p['plan'] == null
        ? null
        : {
            for (final k in const [
              'stage',
              'taskCap',
              'availableStart',
              'availableEnd',
              'quietStart',
              'quietEnd',
              'startLocalDate',
              'baselineStartLocalDate',
            ])
              k: (p['plan'] as Map)[k],
          },
  };

  static Map<String, Object?> _taskWire(Row r) => {
    'enrollmentId': r['enrollment_id'],
    'cardId': r['card_id'],
    'sequence': r['sequence'],
    'localDate': r['local_date'],
    'intendedTime': r['intended_time'],
    'timezone': r['timezone'],
    'offsetMinutes': r['offset_minutes'],
    'windowStart': r['window_start'] == null
        ? null
        : _iso(r['window_start'] as int),
    'windowEnd': r['window_end'] == null ? null : _iso(r['window_end'] as int),
  };

  /// TaskEvent wire form; expectedVersion is set when sent. Null when the
  /// server cannot express it.
  Map<String, Object?>? _eventWire(Row r) {
    final type = r['type'] as String;
    final p = (jsonDecode(r['payload'] as String) as Map)
        .cast<String, Object?>();
    final out = <String, Object?>{
      'type': type,
      'occurredAt': _iso(r['occurred_at'] as int),
      'operationId': r['operation_id'],
    };
    if (type == 'done' && p['late'] == true) out['lateConfirmed'] = true;
    if (type == 'rescheduled') {
      if (p['to_minute'] == null) {
        // Date-only reschedule (C69): the server clears the window.
        out['windowStart'] = null;
        out['windowEnd'] = null;
      } else {
        final start = p['to_window_start'] ?? r['window_start'];
        final end = p['to_window_end'] ?? r['window_end'];
        if (start == null || end == null) return null;
        out['windowStart'] = _iso(start as int);
        out['windowEnd'] = _iso(end as int);
      }
      out['localDate'] = p['to_date'] ?? r['local_date'];
      out['timezone'] = r['timezone'];
    }
    if (type == 'corrected') {
      final target = _db.select(
        'SELECT operation_id FROM task_event WHERE occurrence_id = ? AND event_sequence < ? '
        "AND type IN ('done','skipped','cancelled','corrected') ORDER BY event_sequence DESC LIMIT 1",
        [r['occurrence_id'], r['event_sequence']],
      );
      if (target.isEmpty) return null;
      out['correctedEventId'] = target.first['operation_id'];
      out['correctedStatus'] = p['correction_to'];
    }
    return out;
  }

  // ---- send ------------------------------------------------------------

  /// The SyncChange for an outbox row, or null while it has to wait for
  /// its enrollment, its task or an earlier event of the same task.
  Map<String, Object?>? prepare(
    Row row,
    Map<String, Object?> p, {
    required Set<String> enrollmentsInBatch,
    required Set<String> tasksInBatch,
  }) {
    final entity = row['entity'] as String;
    final id = p['entityId'] as String;
    final payload = (p['payload']! as Map).cast<String, Object?>();
    var base = row['base_revision'] as int;
    switch (entity) {
      case ProgramEntity.enrollment:
        enrollmentsInBatch.add(id);
      case ProgramEntity.transition || ProgramEntity.task:
        final enrollment = payload['enrollmentId'] as String;
        if (!enrollmentsInBatch.contains(enrollment) &&
            _serverRevision(ProgramEntity.enrollment, enrollment) == 0) {
          return null;
        }
        base = 0;
        if (entity == ProgramEntity.task) tasksInBatch.add(id);
      case ProgramEntity.event:
        final server = _serverRevision(ProgramEntity.task, id);
        if (server == 0 || tasksInBatch.contains(id)) return null;
        final earlier = _db.select(
          "SELECT 1 FROM outbox WHERE entity = 'task_event' AND operation_id <> ? "
          "AND json_extract(payload, '\$.entityId') = ? "
          "AND json_extract(payload, '\$.sequence') < ? LIMIT 1",
          [row['operation_id'], id, p['sequence']],
        );
        if (earlier.isNotEmpty) return null;
        tasksInBatch.add(id);
        base = server;
        payload['expectedVersion'] = server;
    }
    return {
      'operationId': row['operation_id'],
      'entityId': id,
      'baseRevision': base,
      'kind': programKinds[entity],
      'payload': payload,
    };
  }

  int _serverRevision(String entity, String id) =>
      (_db.select(
            'SELECT server_revision FROM sync_shadow WHERE entity = ? AND id = ?',
            [entity, id],
          ).firstOrNull?['server_revision']
          as int?) ??
      0;

  Map<String, Object?>? _remote(String entity, String id) {
    final r = _db.select(
      'SELECT remote_payload FROM sync_shadow WHERE entity = ? AND id = ?',
      [entity, id],
    ).firstOrNull?['remote_payload'];
    return r == null
        ? null
        : (jsonDecode(r as String) as Map).cast<String, Object?>();
  }

  void _shadow(
    String entity,
    String id,
    int local,
    int server,
    Map<String, Object?>? remote,
  ) => _db.execute(
    'INSERT OR REPLACE INTO sync_shadow(entity, id, local_revision, server_revision, remote_payload) '
    'VALUES (?, ?, ?, ?, ?)',
    [entity, id, local, server, remote == null ? null : jsonEncode(remote)],
  );

  // ---- results ---------------------------------------------------------

  /// Server result for a program outbox row.
  void result(Row row, Map<String, Object?> r) {
    final opId = row['operation_id'] as String;
    final entity = row['entity'] as String;
    final p = (jsonDecode(row['payload'] as String) as Map)
        .cast<String, Object?>();
    final id = p['entityId'] as String;
    final wire = (p['payload']! as Map).cast<String, Object?>();
    void drop() =>
        _db.execute('DELETE FROM outbox WHERE operation_id = ?', [opId]);
    switch (r['status']) {
      case 'applied' || 'duplicate':
        final revision = (r['revision']! as num).toInt();
        drop();
        switch (entity) {
          case ProgramEntity.enrollment:
            final old = _remote(entity, id) ?? const {};
            _shadow(entity, id, p['localRevision']! as int, revision, {
              ...old,
              ...wire,
              'revision': revision,
            });
          case ProgramEntity.transition:
            _shadow(entity, id, 1, 1, wire);
          case ProgramEntity.task:
            final local = _db.select(
              'SELECT revision FROM task_occurrence WHERE id = ?',
              [id],
            ).firstOrNull?['revision'];
            _shadow(entity, id, (local as int?) ?? 1, revision, wire);
          case ProgramEntity.event:
            _shadow(entity, opId, 1, 1, null);
            _db.execute(
              "UPDATE sync_shadow SET server_revision = ? WHERE entity = 'task_create' AND id = ?",
              [revision, id],
            );
        }
      case 'consent_revoked':
        _db.execute("DELETE FROM outbox WHERE purpose = 'sync'");
      default:
        final code = r['code'] as String?;
        if (entity == ProgramEntity.task &&
            code == 'natural_key_taken' &&
            r['canonicalId'] is String) {
          // Another device created this task first: its id wins, this
          // device's history moves onto it (owner decision C24).
          drop();
          rekeyTask(id, r['canonicalId']! as String);
          return;
        }
        if (code == 'safety_hold_active' && entity == ProgramEntity.task ||
            code == 'enrollment_unknown') {
          // Sent again on a later pass (after release, or once the
          // enrollment reached the server).
          drop();
          return;
        }
        _db.execute(
          "UPDATE outbox SET status = 'conflict' WHERE operation_id = ?",
          [opId],
        );
    }
  }

  /// Moves the local task [from] onto [to]: events, reminders and task
  /// notes follow; event numbers continue after those already on [to].
  void rekeyTask(String from, String to) {
    if (from == to) return;
    final src = _db.select('SELECT * FROM task_occurrence WHERE id = ?', [
      from,
    ]).firstOrNull;
    if (src == null) return;
    final target = _db.select('SELECT * FROM task_occurrence WHERE id = ?', [
      to,
    ]).firstOrNull;
    var offset = 0;
    if (target == null) {
      // Unique (enrollment, card, sequence): the copy takes a free
      // sequence until the original is gone.
      final cols = src.keys.where((k) => k != 'id' && k != 'sequence').toList();
      _db.execute(
        'INSERT INTO task_occurrence(id, sequence, ${cols.join(', ')}) '
        'SELECT ?, sequence + 1000000, ${cols.join(', ')} FROM task_occurrence WHERE id = ?',
        [to, from],
      );
      // Known to the server; its revision arrives with the feed.
      _shadow(ProgramEntity.task, to, src['revision'] as int, 0, null);
    } else {
      offset = target['last_event_sequence'] as int;
    }
    // Unique (occurrence, sequence): renumber through a free range first.
    _db.execute(
      'UPDATE task_event SET occurrence_id = ?, event_sequence = event_sequence + 1000000 '
      'WHERE occurrence_id = ?',
      [to, from],
    );
    _db.execute(
      'UPDATE task_event SET event_sequence = event_sequence - 1000000 + ? '
      'WHERE occurrence_id = ? AND event_sequence > 1000000',
      [offset, to],
    );
    _db.execute(
      'UPDATE notification_job SET occurrence_id = ? WHERE occurrence_id = ?',
      [to, from],
    );
    _db.execute(
      'UPDATE journal_entry SET occurrence_id = ? WHERE occurrence_id = ?',
      [to, from],
    );
    if (target != null) {
      final last =
          _db.select(
                'SELECT max(event_sequence) m FROM task_event WHERE occurrence_id = ?',
                [to],
              ).first['m']
              as int?;
      if (last != null && last > offset) {
        // This device's own events decide its view until they are sent.
        _db.execute(
          'UPDATE task_occurrence SET effective_status = ?, last_event_sequence = ?, '
          'revision = revision + 1 WHERE id = ?',
          [src['effective_status'], last, to],
        );
      }
    }
    _db.execute('DELETE FROM task_occurrence WHERE id = ?', [from]);
    if (target == null) {
      _db.execute('UPDATE task_occurrence SET sequence = ? WHERE id = ?', [
        src['sequence'],
        to,
      ]);
    }
    _db.execute(
      "DELETE FROM sync_shadow WHERE entity = 'task_create' AND id = ?",
      [from],
    );
    // Queued events named the old task; they are collected again.
    _db.execute(
      "DELETE FROM outbox WHERE entity IN ('task_create','task_event') "
      "AND json_extract(payload, '\$.entityId') = ?",
      [from],
    );
  }

  // ---- remote ----------------------------------------------------------

  /// Server change of a program kind → local rows.
  void applyRemote(Map<String, Object?> c) {
    final entity = programRemote[c['kind']];
    if (entity == null) return;
    final id = c['entityId']! as String;
    final revision = (c['revision']! as num).toInt();
    if (_serverRevision(entity, id) > revision) return; // SYNC-07
    if (c['tombstone'] == true) {
      // Program history is never removed by a feed entry.
      _db.execute('DELETE FROM sync_shadow WHERE entity = ? AND id = ?', [
        entity,
        id,
      ]);
      return;
    }
    final p = (c['payload']! as Map).cast<String, Object?>();
    switch (entity) {
      case ProgramEntity.enrollment:
        _applyEnrollment(id, revision, p, force: false);
      case ProgramEntity.task:
        _applyTask(id, revision, p);
      case ProgramEntity.transition:
        _applyTransition(id, p);
    }
  }

  bool _enrollmentEdited(String id) {
    final queued = _db.select(
      "SELECT 1 FROM outbox WHERE entity = 'enrollment' AND json_extract(payload, '\$.entityId') = ?",
      [id],
    );
    if (queued.isNotEmpty) return true;
    final r = _db.select(
      'SELECT e.revision + p.revision AS rev, s.local_revision AS s_local FROM enrollment e '
      'JOIN enrollment_plan p ON p.enrollment_id = e.id '
      "LEFT JOIN sync_shadow s ON s.entity = 'enrollment' AND s.id = e.id WHERE e.id = ?",
      [id],
    ).firstOrNull;
    if (r == null) return false;
    final local = r['s_local'] as int?;
    return local == null || (r['rev'] as int) > local;
  }

  void _applyEnrollment(
    String id,
    int revision,
    Map<String, Object?> p, {
    required bool force,
  }) {
    final plan = p['plan'] as Map?;
    final exists = _db.select('SELECT 1 FROM enrollment WHERE id = ?', [
      id,
    ]).isNotEmpty;
    final package = _db.select(
      'SELECT 1 FROM content_package WHERE program_id = ? AND version = ? AND locale = ?',
      [p['programId'], p['version'], p['locale']],
    ).isNotEmpty;
    final primary = const {
      'baseline',
      'active',
      'maintenance',
      'paused',
    }.contains(p['state']);
    final otherPrimary = _db.select(
      "SELECT 1 FROM enrollment WHERE id <> ? AND state IN ('baseline','active','maintenance','paused')",
      [id],
    ).isNotEmpty;
    final writable =
        plan != null &&
        package &&
        (force || !_enrollmentEdited(id)) &&
        !(primary && otherPrimary);
    if (!writable) {
      // Keep the server version for the conflict choice.
      _db.execute(
        'INSERT INTO sync_shadow(entity, id, local_revision, server_revision, remote_payload) '
        "VALUES ('enrollment', ?, 0, ?, ?) ON CONFLICT(entity, id) DO UPDATE SET "
        'server_revision = excluded.server_revision, remote_payload = excluded.remote_payload',
        [id, revision, jsonEncode(p)],
      );
    } else {
      final state = p['state'] as String;
      if (!exists) {
        _db.execute(
          'INSERT INTO enrollment(id, program_id, version, locale, state, safety_hold, hold_epoch, timezone, revision) '
          'SELECT ?, ?, ?, ?, ?, hold, hold_epoch, ?, 1 FROM safety_control WHERE id = 1',
          [id, p['programId'], p['version'], p['locale'], state, p['timezone']],
        );
        _db.execute(
          'INSERT INTO enrollment_plan(enrollment_id, stage, task_cap, available_start, available_end, '
          'quiet_start, quiet_end, start_local_date, baseline_start_local_date, revision, paused_from) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?)',
          [
            id,
            plan['stage'],
            plan['taskCap'],
            plan['availableStart'],
            plan['availableEnd'],
            plan['quietStart'],
            plan['quietEnd'],
            plan['startLocalDate'],
            plan['baselineStartLocalDate'],
            p['pausedFrom'],
          ],
        );
      } else {
        _db.execute(
          'UPDATE enrollment SET state = ?, timezone = ?, revision = revision + 1 WHERE id = ?',
          [state, p['timezone'], id],
        );
        _db.execute(
          'UPDATE enrollment_plan SET stage = ?, task_cap = ?, available_start = ?, available_end = ?, '
          'quiet_start = ?, quiet_end = ?, paused_from = ?, revision = revision + 1 WHERE enrollment_id = ?',
          [
            plan['stage'],
            plan['taskCap'],
            plan['availableStart'],
            plan['availableEnd'],
            plan['quietStart'],
            plan['quietEnd'],
            p['pausedFrom'],
            id,
          ],
        );
      }
      final rev =
          _db.select(
                'SELECT e.revision + p.revision AS rev FROM enrollment e JOIN enrollment_plan p '
                'ON p.enrollment_id = e.id WHERE e.id = ?',
                [id],
              ).first['rev']
              as int;
      _shadow(ProgramEntity.enrollment, id, rev, revision, p);
    }
    _adoptHold(id, p);
  }

  /// Safety comes first: the hold is adopted even when the rest of the
  /// enrollment waits for a conflict choice.
  void _adoptHold(String id, Map<String, Object?> p) {
    final hook = onRemoteHold;
    if (hook == null || p['safetyHold'] is! bool) return;
    final remote = p['safetyHold']! as bool;
    final local =
        _db
            .select('SELECT hold FROM safety_control WHERE id = 1')
            .first['hold'] ==
        1;
    if (remote == local) return;
    final pending = _db.select(
      "SELECT action FROM hold_outbox WHERE enrollment_id = ? AND status IN ('pending','sending') "
      'ORDER BY rowid DESC LIMIT 1',
      [id],
    ).firstOrNull?['action'];
    // A local operation not sent yet decides (SYNC-11: pending hold
    // dominates a remote release; a pending release waits for its answer).
    if (pending != null) return;
    hook(remote);
  }

  bool _taskEdited(String id) => _db.select(
    "SELECT 1 FROM task_event ev WHERE ev.occurrence_id = ? AND NOT EXISTS "
    "(SELECT 1 FROM sync_shadow s WHERE s.entity = 'task_event' AND s.id = ev.operation_id) LIMIT 1",
    [id],
  ).isNotEmpty;

  void _applyTask(String id, int revision, Map<String, Object?> p) {
    final enrollment = _db.select(
      'SELECT program_id, version, locale FROM enrollment WHERE id = ?',
      [p['enrollmentId']],
    ).firstOrNull;
    final card =
        enrollment != null &&
        _db.select(
          'SELECT 1 FROM program_card WHERE program_id = ? AND version = ? AND locale = ? AND card_id = ?',
          [
            enrollment['program_id'],
            enrollment['version'],
            enrollment['locale'],
            p['cardId'],
          ],
        ).isNotEmpty;
    if (!card) {
      _keepRemote(ProgramEntity.task, id, revision, p);
      return;
    }
    // Same task under this device's own id: the server's id wins.
    final dup = _db.select(
      'SELECT id FROM task_occurrence WHERE enrollment_id = ? AND card_id = ? AND sequence = ? AND id <> ?',
      [p['enrollmentId'], p['cardId'], p['sequence'], id],
    ).firstOrNull?['id'];
    if (dup != null &&
        _serverRevision(ProgramEntity.task, dup as String) == 0) {
      rekeyTask(dup, id);
    }
    if (_taskEdited(id)) {
      _keepRemote(ProgramEntity.task, id, revision, p);
      return;
    }
    final existing = _db.select(
      'SELECT revision, last_event_sequence FROM task_occurrence WHERE id = ?',
      [id],
    ).firstOrNull;
    final lastEvent = [
      (p['lastEventSequence'] as num?)?.toInt() ?? 0,
      (existing?['last_event_sequence'] as int?) ?? 0,
    ].reduce((a, b) => a > b ? a : b);
    final values = [
      p['localDate'],
      p['intendedTime'],
      p['timezone'],
      p['offsetMinutes'],
      _millis(p['windowStart']),
      _millis(p['windowEnd']),
      p['effectiveStatus'] ?? p['status'],
      lastEvent,
    ];
    if (existing == null) {
      _db.execute(
        'INSERT INTO task_occurrence(id, enrollment_id, card_id, program_id, version, locale, sequence, '
        'local_date, intended_time, timezone, offset_minutes, window_start, window_end, '
        'effective_status, last_event_sequence, revision) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)',
        [
          id,
          p['enrollmentId'],
          p['cardId'],
          enrollment['program_id'],
          enrollment['version'],
          enrollment['locale'],
          p['sequence'],
          ...values,
        ],
      );
    } else {
      _db.execute(
        'UPDATE task_occurrence SET local_date = ?, intended_time = ?, timezone = ?, offset_minutes = ?, '
        'window_start = ?, window_end = ?, effective_status = ?, last_event_sequence = ?, '
        'revision = revision + 1 WHERE id = ?',
        [...values, id],
      );
    }
    final local =
        _db.select('SELECT revision FROM task_occurrence WHERE id = ?', [
              id,
            ]).first['revision']
            as int;
    _shadow(ProgramEntity.task, id, local, revision, p);
  }

  void _keepRemote(
    String entity,
    String id,
    int revision,
    Map<String, Object?> p,
  ) => _db.execute(
    'INSERT INTO sync_shadow(entity, id, local_revision, server_revision, remote_payload) '
    'VALUES (?, ?, 0, ?, ?) ON CONFLICT(entity, id) DO UPDATE SET '
    'server_revision = excluded.server_revision, remote_payload = excluded.remote_payload',
    [entity, id, revision, jsonEncode(p)],
  );

  void _applyTransition(String id, Map<String, Object?> p) {
    final known = _db.select('SELECT 1 FROM enrollment WHERE id = ?', [
      p['enrollmentId'],
    ]).isNotEmpty;
    if (!known) return; // Arrives again with a snapshot once it can land.
    _db.execute(
      'INSERT OR IGNORE INTO enrollment_transition(id, enrollment_id, kind, from_value, to_value, occurred_at) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        id,
        p['enrollmentId'],
        p['kind'],
        p['from'],
        p['to'],
        _millis(p['occurredAt']),
      ],
    );
    _shadow(ProgramEntity.transition, id, 1, 1, p);
  }

  // ---- conflicts -------------------------------------------------------

  /// Server version shown for a program conflict: the enrollment, or the
  /// task an event or creation belongs to.
  Map<String, Object?>? remoteFor(String entity, String entityId) =>
      switch (entity) {
        ProgramEntity.enrollment => _remote(entity, entityId),
        ProgramEntity.task ||
        ProgramEntity.event => _remote(ProgramEntity.task, entityId),
        _ => null,
      };

  /// Drop the local change and take the server version.
  void useCloud(Row row) {
    final entity = row['entity'] as String;
    final p = (jsonDecode(row['payload'] as String) as Map)
        .cast<String, Object?>();
    final id = p['entityId'] as String;
    _db.execute('DELETE FROM outbox WHERE operation_id = ?', [
      row['operation_id'],
    ]);
    switch (entity) {
      case ProgramEntity.enrollment:
        final remote = _remote(entity, id);
        if (remote == null) return;
        _applyEnrollment(id, _serverRevision(entity, id), remote, force: true);
      case ProgramEntity.event:
        // The event stays in the local history only; the server's task
        // state is shown.
        _shadow(ProgramEntity.event, row['operation_id'] as String, 1, 0, null);
        final remote = _remote(ProgramEntity.task, id);
        if (remote != null && !_taskEdited(id)) {
          _applyTask(id, _serverRevision(ProgramEntity.task, id), remote);
        }
      default:
        final local = _db.select(
          entity == ProgramEntity.task
              ? 'SELECT revision FROM task_occurrence WHERE id = ?'
              : 'SELECT 1 AS revision FROM enrollment_transition WHERE id = ?',
          [id],
        ).firstOrNull;
        _shadow(entity, id, (local?['revision'] as int?) ?? 1, 0, null);
    }
  }

  // ---- safety hold -------------------------------------------------------

  /// Sends queued hold operations whose enrollment the server knows, in
  /// order (doc 46: before the ordinary batch). Stops at the first failure
  /// of an enrollment; a network error stops everything.
  Future<int> dispatchHolds() async {
    var sent = 0;
    final blocked = <String>{};
    _db.execute(
      "UPDATE hold_outbox SET status = 'pending' WHERE status = 'sending'",
    );
    for (final op in _db.select(
      "SELECT * FROM hold_outbox WHERE status = 'pending' ORDER BY created_at, rowid",
    )) {
      final enrollment = op['enrollment_id'] as String;
      if (blocked.contains(enrollment)) continue;
      final known = _serverRevision(ProgramEntity.enrollment, enrollment);
      if (known == 0) {
        blocked.add(enrollment);
        continue;
      }
      final opId = op['operation_id'] as String;
      final release = op['action'] == 'release';
      final remote = _remote(ProgramEntity.enrollment, enrollment) ?? const {};
      final Map<String, Object?> body;
      if (release) {
        final epoch = (remote['holdEpoch'] as num?)?.toInt() ?? 0;
        if (epoch != op['hold_epoch']) {
          // A newer activation reached the server: never released
          // automatically (HOLD-05); this device holds again.
          _staleRelease(opId);
          blocked.add(enrollment);
          continue;
        }
        body = {
          'operationId': opId,
          'expectedHoldEpoch': epoch,
          'expectedVersion': known,
          'confirmed': true,
        };
      } else {
        body = {'operationId': opId};
      }
      _db.execute(
        "UPDATE hold_outbox SET status = 'sending' WHERE operation_id = ?",
        [opId],
      );
      final CloudResponse res;
      try {
        res = await _session.send(
          'POST',
          '/v1/enrollments/$enrollment/safety-hold/${release ? 'release' : 'activate'}',
          body: body,
          idempotencyKey: opId,
        );
      } on CloudError catch (e) {
        _db.execute(
          "UPDATE hold_outbox SET status = 'pending' WHERE operation_id = ?",
          [opId],
        );
        if (e.isTransient || e.isUnauthorized) rethrow;
        blocked.add(enrollment);
        if (release && e.code == 'hold_not_active') {
          _db.execute('DELETE FROM hold_outbox WHERE operation_id = ?', [opId]);
        } else if (release && e.status == 409) {
          _staleRelease(opId);
        } else if (e.status != 404) {
          _db.execute(
            "UPDATE hold_outbox SET status = 'conflict' WHERE operation_id = ?",
            [opId],
          );
        }
        continue;
      }
      final view = (res.map).cast<String, Object?>();
      _db.transaction(() {
        _db.execute('DELETE FROM hold_outbox WHERE operation_id = ?', [opId]);
        final revision = (view['revision']! as num).toInt();
        // A queued plan or state change made on top of the old revision
        // goes on top of the new one: the hold did not change it.
        _db.execute(
          "UPDATE outbox SET base_revision = ? WHERE entity = 'enrollment' AND status = 'pending' "
          "AND json_extract(payload, '\$.entityId') = ? AND base_revision = ?",
          [revision, enrollment, known],
        );
        final local =
            _db.select(
                  "SELECT local_revision FROM sync_shadow WHERE entity = 'enrollment' AND id = ?",
                  [enrollment],
                ).firstOrNull?['local_revision']
                as int?;
        _shadow(
          ProgramEntity.enrollment,
          enrollment,
          local ?? 0,
          revision,
          view,
        );
      });
      sent++;
    }
    return sent;
  }

  void _staleRelease(String opId) {
    _db.execute(
      "UPDATE hold_outbox SET status = 'conflict' WHERE operation_id = ?",
      [opId],
    );
    onRemoteHold?.call(true);
  }
}
