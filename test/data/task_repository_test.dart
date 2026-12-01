import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/engine/scheduler.dart';
import 'package:mindfriend/core/engine/task_transitions.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/program_repository.dart';
import 'package:mindfriend/data/task_repository.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';

import '../core/fixtures.dart';
import 'db_test_utils.dart';

const _zone = 'Asia/Almaty';
final _today = LocalDate(2026, 12, 1);
// 2026-12-01 10:00 local (UTC+5).
final _morning = DateTime.utc(2026, 12, 1, 5).millisecondsSinceEpoch;

void main() {
  late WorkspaceManager manager;
  late ProgramRepository programs;
  late TaskRepository tasks;
  late int clock;
  late EnrollmentView enrollment;

  setUp(() async {
    location(_zone);
    clock = _morning;
    manager = testManager();
    final ws = await manager.createGuest();
    programs = ProgramRepository(
      ws.db,
      catalog: loadCatalog(),
      now: () => clock,
      publicBuild: false,
    )..installCatalog();
    tasks = programs.tasks;
    enrollment = programs.enroll(
      programId: 'P02',
      withBaseline: false,
      today: _today,
      timezone: _zone,
    );
  });
  tearDown(() => manager.close());

  OccurrenceView generate([LocalDate? day]) {
    programs.generateToday(today: day ?? _today);
    return programs.occurrencesOn(day ?? _today).last;
  }

  TaskEventResult act(
    OccurrenceView o,
    TaskEventType type,
    String op, {
    int? rev,
    bool late = false,
    TaskStatus? to,
    LocalDate? date,
    int? minute,
  }) => tasks.apply(
    operationId: op,
    occurrenceId: o.id,
    type: type,
    expectedRevision: rev ?? o.revision,
    lateConfirmed: late,
    correctionTo: to,
    rescheduleDate: date,
    rescheduleMinute: minute,
  );

  test('BR-T06/IT11 duplicate operation has one effect; same id different payload conflicts', () {
    final o = generate();
    final first = act(o, TaskEventType.done, 'op-1');
    final retry = act(o, TaskEventType.done, 'op-1');
    expect(first.replayed, isFalse);
    expect(retry.replayed, isTrue);
    expect(retry.eventSequence, first.eventSequence);
    expect(tasks.events(o.id), hasLength(1));
    expect(
      () => act(o, TaskEventType.skipped, 'op-1'),
      throwsA(
        isA<TaskConflict>().having(
          (e) => e.kind,
          'kind',
          TaskConflictKind.operationPayloadMismatch,
        ),
      ),
    );
  });

  test('IT12 stale revision rejected without mutation', () {
    final o = generate();
    act(o, TaskEventType.inProgress, 'op-1');
    expect(
      () => act(o, TaskEventType.done, 'op-2'),
      throwsA(
        isA<TaskConflict>().having(
          (e) => e.kind,
          'kind',
          TaskConflictKind.staleRevision,
        ),
      ),
    );
    expect(programs.occurrencesOn(_today).single.status, 'in_progress');
  });

  test('IT13 invalid terminal transition', () {
    final o = generate();
    final done = act(o, TaskEventType.done, 'op-1').occurrence;
    expect(
      () => act(done, TaskEventType.skipped, 'op-2'),
      throwsA(
        isA<TaskConflict>().having(
          (e) => e.transitionError,
          'err',
          TransitionError.invalidTransition,
        ),
      ),
    );
  });

  test(
    'skip has no penalty: no restriction, no cap change, next card tomorrow',
    () {
      final o = generate();
      act(o, TaskEventType.skipped, 'op-1');
      expect(programs.currentEnrollment()!.taskCap, 1);
      expect(
        manager.current!.db.select('SELECT * FROM restriction_rule'),
        isEmpty,
      );
      expect(generate(_today.addDays(1)).cardId, 'P02-T02');
    },
  );

  test('IT14/ENG-16 reschedule keeps id, bumps revision; twice → still one occurrence', () {
    final o = generate();
    final r1 = act(
      o,
      TaskEventType.rescheduled,
      'op-1',
      date: _today.addDays(1),
      minute: 19 * 60,
    ).occurrence;
    expect(r1.id, o.id);
    expect(r1.revision, o.revision + 1);
    expect(r1.localDate, _today.addDays(1));
    expect(r1.intendedMinute, 19 * 60);
    final r2 = act(
      r1,
      TaskEventType.rescheduled,
      'op-2',
      date: _today.addDays(2),
      minute: 18 * 60,
    ).occurrence;
    expect(programs.occurrences(enrollment.id), hasLength(1));
    expect(r2.localDate, _today.addDays(2));
    final payload = tasks.events(o.id).last['payload'] as Map<String, dynamic>;
    expect(payload['from_date'], _today.addDays(1).toString());
  });

  test('reschedule into a past date or a full day is rejected', () {
    final o = generate();
    expect(
      () => act(o, TaskEventType.rescheduled, 'op-1', date: _today.addDays(-1)),
      throwsA(
        isA<TaskConflict>().having(
          (e) => e.kind,
          'kind',
          TaskConflictKind.invalidTarget,
        ),
      ),
    );
    final tomorrow = generate(_today.addDays(1));
    expect(
      () => act(tomorrow, TaskEventType.rescheduled, 'op-2', date: _today),
      throwsA(
        isA<TaskConflict>().having(
          (e) => e.kind,
          'kind',
          TaskConflictKind.capExceeded,
        ),
      ),
    );
  });

  test('IT15 late completion needs confirmation and records late flag + actual date', () {
    final o = generate();
    clock = DateTime.utc(2026, 12, 2, 5).millisecondsSinceEpoch; // next day
    expect(
      () => act(o, TaskEventType.done, 'op-1'),
      throwsA(
        isA<TaskConflict>().having(
          (e) => e.transitionError,
          'err',
          TransitionError.lateConfirmationRequired,
        ),
      ),
    );
    final done = act(o, TaskEventType.done, 'op-2', late: true).occurrence;
    expect(done.localDate, _today, reason: 'original scheduled date kept');
    final payload =
        tasks.events(o.id).single['payload'] as Map<String, dynamic>;
    expect(payload['late'], isTrue);
    expect(payload['actual_local_date'], '2026-12-02');
  });

  test('ENG-17 correction appends event and recomputes projection', () {
    final o = generate();
    final done = act(o, TaskEventType.done, 'op-1').occurrence;
    final corrected = act(
      done,
      TaskEventType.corrected,
      'op-2',
      to: TaskStatus.skipped,
    ).occurrence;
    expect(corrected.status, 'skipped');
    expect(tasks.events(o.id).map((e) => e['type']), ['done', 'corrected']);
  });

  test('ART-02 event payload never contains free text', () {
    final o = generate();
    act(o, TaskEventType.done, 'op-1');
    final raw =
        manager.current!.db
                .select('SELECT payload FROM task_event')
                .single['payload']
            as String;
    final keys = (jsonDecode(raw) as Map<String, dynamic>).keys.toSet();
    expect(
      keys.difference({
        'request_hash',
        'late',
        'actual_local_date',
        'replaces_status',
        'correction_to',
        'reason',
        'from_date',
        'to_date',
        'to_minute',
      }),
      isEmpty,
    );
  });

  test('IT17 failure inside the transaction leaves no partial event', () {
    final o = generate();
    manager.current!.db.execute(
      "CREATE TRIGGER boom BEFORE UPDATE ON task_occurrence BEGIN SELECT RAISE(ABORT, 'boom'); END",
    );
    expect(() => act(o, TaskEventType.done, 'op-1'), throwsA(anything));
    expect(tasks.events(o.id), isEmpty);
    expect(programs.occurrencesOn(_today).single.status, 'planned');
  });

  test('hold blocks escalation but not recording history (doc 38)', () {
    final o = generate();
    manager.current!.db.execute(
      'UPDATE safety_control SET hold = 1, hold_epoch = 1',
    );
    expect(act(o, TaskEventType.done, 'op-1').occurrence.status, 'done');
  });

  group('lifecycle', () {
    test('BR-T13/ENG-06 pause cancels planned, resume after 5 days creates no backlog', () {
      final o = generate();
      programs.pause(enrollment.id, today: _today);
      expect(programs.occurrencesOn(_today).single.status, 'cancelled');
      expect(
        programs.generateToday(today: _today.addDays(1)),
        isA<NoNewTask>(),
      );
      programs.resume(enrollment.id);
      expect(programs.currentEnrollment()!.state, EnrollmentState.active);
      programs.generateToday(today: _today.addDays(5));
      final all = programs.occurrences(enrollment.id);
      expect(
        all,
        hasLength(2),
        reason: 'one cancelled + one new; nothing for skipped days',
      );
      expect(all.last.localDate, _today.addDays(5));
      expect(
        all.last.cardId,
        'P02-T02',
        reason: 'cancelled card counts as offered',
      );
      expect(o.id, all.first.id);
    });

    test('resume while hold active is refused (doc 45)', () {
      programs.pause(enrollment.id, today: _today);
      manager.current!.db.execute(
        'UPDATE safety_control SET hold = 1, hold_epoch = 1',
      );
      expect(
        () => programs.resume(enrollment.id),
        throwsA(isA<SafetyHoldActive>()),
      );
    });

    test(
      'BR-T12 stop cancels planned tasks, keeps history, allows a new program',
      () {
        final o = generate();
        act(o, TaskEventType.done, 'op-1');
        final tomorrow = generate(_today.addDays(1));
        programs.stop(enrollment.id, today: _today.addDays(1));
        expect(
          programs.enrollment(enrollment.id)!.state,
          EnrollmentState.stopped,
        );
        final all = {
          for (final x in programs.occurrences(enrollment.id)) x.id: x.status,
        };
        expect(all[o.id], 'done');
        expect(all[tomorrow.id], 'cancelled');
        programs.enroll(
          programId: 'P01',
          withBaseline: false,
          today: _today.addDays(1),
          timezone: _zone,
        );
      },
    );

    test('complete only from active/maintenance', () {
      programs.complete(enrollment.id, today: _today);
      expect(
        programs.enrollment(enrollment.id)!.state,
        EnrollmentState.completed,
      );
      expect(
        () => programs.complete(enrollment.id, today: _today),
        throwsStateError,
      );
    });

    test('BR-T05 cap 0 suppresses tasks; above 3 rejected', () {
      programs.setTaskCap(enrollment.id, 0);
      expect(
        (programs.generateToday(today: _today) as NoNewTask).reason,
        NoTaskReason.capZero,
      );
      expect(() => programs.setTaskCap(enrollment.id, 4), throwsRangeError);
      programs.setTaskCap(enrollment.id, 3);
      expect(programs.currentEnrollment()!.taskCap, 3);
    });
  });

  test('reminders: opt-in only, planned future tasks with a time', () {
    generate();
    bool quiet(int m) => m >= 22 * 60 || m < 8 * 60;
    expect(
      tasks.desiredReminders(optedIn: false, safetyHold: false, isQuiet: quiet),
      isEmpty,
    );
    final r = tasks.desiredReminders(
      optedIn: true,
      safetyHold: false,
      isQuiet: quiet,
    );
    expect(r.single.localMinute, 18 * 60);
  });
}
