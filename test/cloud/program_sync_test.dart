import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/cloud/cloud_auth.dart';
import 'package:mindfriend/cloud/credentials.dart';
import 'package:mindfriend/cloud/sync_engine.dart';
import 'package:mindfriend/core/engine/task_transitions.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/program_repository.dart';
import 'package:mindfriend/data/safety_repository.dart';
import 'package:mindfriend/data/workspace/key_store.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/fixtures.dart';
import '../data/db_test_utils.dart';
import 'fake_cloud.dart';

const _zone = 'Asia/Almaty';
final _today = LocalDate(2026, 12, 1);
const _device = '00000000-0000-4000-8000-0000000000d1';
int _now() => DateTime.utc(2026, 12, 1, 5).millisecondsSinceEpoch;

typedef Result = Map<String, Object?> Function(Map<String, Object?> change);

/// Server stand-in for program kinds: applies with per-entity revisions
/// unless [answer] says otherwise; serves a scripted feed.
class _Server {
  final revisions = <String, int>{};
  final feed = <Map<String, Object?>>[];
  final batches = <List<Map<String, Object?>>>[];
  final holdCalls = <String>[];
  final order = <String>[];
  Result? answer;
  int holdEpoch = 0;
  String? holdError;

  Map<String, Object?> applied(Map<String, Object?> ch) {
    final id = ch['entityId']! as String;
    final r = (revisions[id] ?? 0) + 1;
    revisions[id] = r;
    return {
      'operationId': ch['operationId'],
      'status': 'applied',
      'revision': r,
    };
  }

  Map<String, Object?> view(String id, {required bool hold}) => {
    'id': id,
    'programId': 'P02',
    'version': '0.1.0',
    'state': 'paused',
    'safetyHold': hold,
    'revision': revisions[id],
    'holdEpoch': holdEpoch,
    'locale': 'ru',
    'timezone': _zone,
    'pausedFrom': 'active',
    'plan': null,
  };

  late final FakeCloud cloud = FakeCloud({
    'POST /v1/auth/refresh': (_) => json(200, tokens()),
    'POST /v1/consents': (c) => json(200, {
      'data': {'id': 'k', 'revision': 1},
    }),
    'POST /v1/sync': (c) {
      final changes = (c.body!['changes']! as List)
          .cast<Map<String, Object?>>();
      if (changes.isNotEmpty) batches.add(changes);
      order.add('sync');
      final results = [
        for (final ch in changes) answer?.call(ch) ?? applied(ch),
      ];
      final out = [...feed];
      feed.clear();
      return json(200, {
        'data': {
          'cursor': 'c${batches.length}',
          'hasMore': false,
          'resetRequired': false,
          'results': results,
          'changes': out,
        },
      });
    },
  });

  void holdRoutes(String enrollmentId) {
    cloud.routes['POST /v1/enrollments/$enrollmentId/safety-hold/activate'] =
        (c) {
          order.add('activate');
          holdCalls.add('activate');
          holdEpoch++;
          revisions[enrollmentId] = (revisions[enrollmentId] ?? 0) + 1;
          return json(200, {'data': view(enrollmentId, hold: true)});
        };
    cloud.routes['POST /v1/enrollments/$enrollmentId/safety-hold/release'] =
        (c) {
          order.add('release');
          holdCalls.add('release:${c.body!['expectedHoldEpoch']}');
          if (holdError != null) return error(409, holdError!);
          revisions[enrollmentId] = (revisions[enrollmentId] ?? 0) + 1;
          return json(200, {'data': view(enrollmentId, hold: false)});
        };
  }

  List<Map<String, Object?>> sent(String kind) => [
    for (final b in batches)
      for (final c in b)
        if (c['kind'] == kind) c,
  ];
}

void main() {
  late WorkspaceManager manager;
  late Database db;
  late ProgramRepository programs;
  late SafetyRepository safety;
  late _Server server;
  late SyncEngine engine;
  late ConsentClient consents;

  setUp(() async {
    location(_zone);
    final keys = InMemoryKeyStore();
    manager = testManager(keys: keys);
    final ws = await manager.createAccount('acc');
    db = ws.db;
    programs = ProgramRepository(
      db,
      catalog: loadCatalog(),
      now: _now,
      publicBuild: false,
    )..installCatalog();
    safety = SafetyRepository(db, programs: programs, now: _now);
    server = _Server();
    final store = CredentialStore(keys);
    await store.write(
      ws.workspaceId,
      CloudCredentials(
        accountId: 'acc',
        sessionId: 's',
        refreshToken: 'r' * 40,
        absoluteExpiresAt: DateTime.utc(2030),
      ),
    );
    final session = CloudSession(
      api: server.cloud.api,
      store: store,
      workspaceId: ws.workspaceId,
      deviceId: _device,
    );
    engine = SyncEngine(
      db,
      session,
      deviceId: _device,
      onRemoteHold: (hold) => safety.adoptRemote(hold: hold, today: _today),
    );
    consents = ConsentClient(db, session, now: _now);
  });
  tearDown(() => manager.close());

  Future<void> grant({bool includeExisting = false}) => consents.set(
    CloudPurpose.sync,
    grant: true,
    policyVersion: 'p1',
    idempotencyKey: 'k-${DateTime.now().microsecondsSinceEpoch}',
    includeExisting: includeExisting,
  );

  EnrollmentView start() {
    final e = programs.enroll(
      programId: 'P02',
      withBaseline: false,
      today: _today,
      timezone: _zone,
    );
    programs.generateToday(today: _today);
    return e;
  }

  OccurrenceView task() => programs.occurrencesOn(_today).single;

  test('enrollment, plan, history and tasks go up in dependency order; '
      'events follow once the task is on the server', () async {
    await grant();
    final e = start();
    final t = task();
    programs.tasks.apply(
      operationId: '00000000-0000-4000-8000-0000000000e1',
      occurrenceId: t.id,
      type: TaskEventType.inProgress,
      expectedRevision: t.revision,
    );
    await engine.run();
    expect(server.batches, hasLength(2));
    expect(
      [for (final c in server.batches[0]) c['kind']],
      ['enrollment', 'enrollmentTransition', 'taskCreate'],
    );
    final enrollment = server.batches[0][0];
    expect(enrollment['entityId'], e.id);
    expect(enrollment['baseRevision'], 0);
    expect(enrollment['payload'], {
      'programId': 'P02',
      'version': '0.1.0',
      'locale': 'ru',
      'timezone': _zone,
      'state': 'active',
      'pausedFrom': null,
      'plan': {
        'stage': 'selection',
        'taskCap': e.taskCap,
        'availableStart': e.windows.availableStart,
        'availableEnd': e.windows.availableEnd,
        'quietStart': e.windows.quietStart,
        'quietEnd': e.windows.quietEnd,
        'startLocalDate': '2026-12-01',
        'baselineStartLocalDate': null,
      },
    });
    expect(server.batches[0][1]['payload'], {
      'enrollmentId': e.id,
      'kind': 'state',
      'from': null,
      'to': 'active',
      'occurredAt': '2026-12-01T05:00:00.000Z',
    });
    final create = server.batches[0][2]['payload']! as Map;
    expect(create['enrollmentId'], e.id);
    expect(create['cardId'], t.cardId);
    expect(create['sequence'], 1);
    final event = server.batches[1].single;
    expect(event['kind'], 'taskEvent');
    expect(event['operationId'], '00000000-0000-4000-8000-0000000000e1');
    expect(event['baseRevision'], 1);
    expect(event['payload'], {
      'type': 'in_progress',
      'occurredAt': '2026-12-01T05:00:00.000Z',
      'operationId': '00000000-0000-4000-8000-0000000000e1',
      'expectedVersion': 1,
    });
    expect(db.select('SELECT * FROM outbox'), isEmpty);

    await engine.run();
    expect(server.batches, hasLength(2), reason: 'nothing changed');
  });

  test('C69 a date-only reschedule is sent with no window; a timed one '
      'keeps the window it set', () async {
    await grant();
    start();
    final t = task();
    programs.tasks.apply(
      operationId: '00000000-0000-4000-8000-0000000000e2',
      occurrenceId: t.id,
      type: TaskEventType.rescheduled,
      expectedRevision: t.revision,
      rescheduleDate: LocalDate(2026, 12, 2),
      rescheduleMinute: 10 * 60,
    );
    programs.tasks.apply(
      operationId: '00000000-0000-4000-8000-0000000000e3',
      occurrenceId: t.id,
      type: TaskEventType.rescheduled,
      expectedRevision: t.revision + 1,
      rescheduleDate: LocalDate(2026, 12, 3),
    );
    await engine.run();
    final events = [
      for (final c in server.sent('taskEvent')) c['payload']! as Map,
    ];
    expect(events, hasLength(2));
    expect(events[0]['windowStart'], '2026-12-02T05:00:00.000Z');
    expect(events[0]['windowEnd'], isNotNull);
    expect(events[0]['localDate'], '2026-12-02');
    expect(events[1], containsPair('windowStart', null));
    expect(events[1], containsPair('windowEnd', null));
    expect(events[1]['localDate'], '2026-12-03');
    expect(events[1]['timezone'], _zone);
    expect(db.select('SELECT * FROM outbox'), isEmpty);
  });

  test('plan edit goes on top of the server revision; history from before '
      'the grant stays local', () async {
    final e = start();
    await grant();
    await engine.run();
    expect(server.sent('enrollment'), hasLength(1));
    expect(server.sent('taskCreate'), isEmpty, reason: 'baselined');
    expect(server.sent('enrollmentTransition'), isEmpty);
    programs.setTaskCap(e.id, 2);
    await engine.run();
    final edit = server.sent('enrollment').last;
    expect(edit['baseRevision'], 1);
    expect((edit['payload']! as Map)['plan'], containsPair('taskCap', 2));
  });

  test('SYNC-34 another device created the task first: local events move '
      'onto its id', () async {
    await grant();
    start();
    final t = task();
    programs.tasks.apply(
      operationId: '00000000-0000-4000-8000-0000000000e2',
      occurrenceId: t.id,
      type: TaskEventType.done,
      expectedRevision: t.revision,
    );
    const winner = '00000000-0000-4000-8000-0000000000f1';
    server.answer = (ch) => ch['kind'] == 'taskCreate'
        ? {
            'operationId': ch['operationId'],
            'status': 'conflict',
            'revision': null,
            'code': 'natural_key_taken',
            'canonicalId': winner,
          }
        : server.applied(ch);
    await engine.run();
    server.answer = null;
    final moved = task();
    expect(moved.id, winner);
    expect(moved.status, 'done', reason: 'own history kept');
    expect(
      db.select('SELECT occurrence_id FROM task_event').single['occurrence_id'],
      winner,
    );
    expect(server.sent('taskEvent'), isEmpty, reason: 'waits for its revision');

    // The winner arrives with the feed; the event then goes on top of it.
    server.revisions[winner] = 1;
    server.feed.add({
      'entityId': winner,
      'kind': 'task',
      'revision': 1,
      'tombstone': false,
      'payload': {
        'id': winner,
        'enrollmentId': moved.enrollmentId,
        'cardId': moved.cardId,
        'sequence': moved.sequence,
        'localDate': '2026-12-01',
        'status': 'planned',
        'effectiveStatus': 'planned',
        'lastEventSequence': 0,
        'intendedTime': null,
        'timezone': _zone,
        'offsetMinutes': null,
        'windowStart': null,
        'windowEnd': null,
        'revision': 1,
      },
    });
    await engine.run();
    await engine.run();
    final ev = server.sent('taskEvent').single;
    expect(ev['entityId'], winner);
    expect(ev['baseRevision'], 1);
    expect(task().status, 'done');
  });

  test('another device\'s enrollment and tasks land here', () async {
    await grant();
    const id = '00000000-0000-4000-8000-0000000000a1';
    const taskId = '00000000-0000-4000-8000-0000000000a2';
    final card = loadCatalog().program('P02')!.cards.first.id;
    server.feed.addAll([
      {
        'entityId': id,
        'kind': 'enrollment',
        'revision': 1,
        'tombstone': false,
        'payload': {
          'id': id,
          'programId': 'P02',
          'version': '0.1.0',
          'state': 'active',
          'safetyHold': false,
          'revision': 1,
          'holdEpoch': 0,
          'locale': 'ru',
          'timezone': _zone,
          'pausedFrom': null,
          'plan': {
            'stage': 'practice',
            'taskCap': 2,
            'availableStart': 480,
            'availableEnd': 1260,
            'quietStart': 1320,
            'quietEnd': 420,
            'startLocalDate': '2026-11-20',
            'baselineStartLocalDate': null,
          },
        },
      },
      {
        'entityId': taskId,
        'kind': 'task',
        'revision': 2,
        'tombstone': false,
        'payload': {
          'id': taskId,
          'enrollmentId': id,
          'cardId': card,
          'sequence': 1,
          'localDate': '2026-12-01',
          'status': 'done',
          'effectiveStatus': 'done',
          'lastEventSequence': 1,
          'intendedTime': '09:30',
          'timezone': _zone,
          'offsetMinutes': 300,
          'windowStart': '2026-12-01T04:30:00.000Z',
          'windowEnd': '2026-12-01T05:30:00.000Z',
          'revision': 2,
        },
      },
    ]);
    await engine.run();
    final e = programs.currentEnrollment()!;
    expect(e.id, id);
    expect(e.stage.name, 'practice');
    expect(e.taskCap, 2);
    final t = programs.occurrencesOn(_today, enrollmentId: id).single;
    expect([t.id, t.status, t.intendedMinute], [taskId, 'done', 570]);
    expect(db.select('SELECT * FROM outbox'), isEmpty, reason: 'not echoed');
    await engine.run();
    expect(server.batches, isEmpty);
  });

  test('hold: activation is sent before the batch; a release carries the '
      'epoch this device saw', () async {
    await grant();
    final e = start();
    server.holdRoutes(e.id);
    await engine.run();
    server.order.clear();
    safety.activate(
      operationId: '00000000-0000-4000-8000-0000000000c1',
      source: DangerSignal.sigA,
      today: _today,
    );
    await engine.run();
    expect(server.order.first, 'activate');
    expect(
      server.sent('enrollment').last['baseRevision'],
      server.revisions[e.id]! - 1,
      reason: 'local pause rebased on top of the activation',
    );
    expect(db.select('SELECT * FROM hold_outbox'), isEmpty);

    safety.release(
      operationId: '00000000-0000-4000-8000-0000000000c2',
      confirmed: true,
      expectedEpoch: safety.state.epoch,
    );
    await engine.run();
    expect(server.holdCalls, ['activate', 'release:1']);
    expect(db.select('SELECT * FROM hold_outbox'), isEmpty);
  });

  test('SYNC-38 a stale release is not sent again and this device holds '
      'again', () async {
    await grant();
    final e = start();
    server.holdRoutes(e.id);
    await engine.run();
    safety.activate(
      operationId: '00000000-0000-4000-8000-0000000000c3',
      source: DangerSignal.sigA,
      today: _today,
    );
    await engine.run();
    safety.release(
      operationId: '00000000-0000-4000-8000-0000000000c4',
      confirmed: true,
      expectedEpoch: safety.state.epoch,
    );
    server.holdError = 'stale_hold';
    await engine.run();
    expect(safety.state.active, isTrue);
    expect(
      db.select('SELECT status FROM hold_outbox').single['status'],
      'conflict',
    );
    await engine.run();
    expect(
      server.holdCalls.where((c) => c.startsWith('release')),
      hasLength(1),
    );
  });

  test('SYNC-37 a hold from another device is adopted; a pending local '
      'activation outranks a remote release', () async {
    await grant();
    final e = start();
    await engine.run();
    server.holdEpoch = 1;
    server.revisions[e.id] = 2;
    server.feed.add({
      'entityId': e.id,
      'kind': 'enrollment',
      'revision': 2,
      'tombstone': false,
      'payload': {
        ...server.view(e.id, hold: true),
        'plan': (server.sent('enrollment').single['payload']! as Map)['plan'],
      },
    });
    await engine.run();
    expect(safety.state.active, isTrue);
    expect(programs.currentEnrollment()!.state.name, 'paused');
    expect(
      db.select('SELECT * FROM hold_outbox'),
      isEmpty,
      reason: 'already on the server',
    );
    expect(
      task().status,
      'planned',
      reason: 'the holding device cancels tasks the server knows',
    );
  });

  test('tasks refused under a hold are sent again later', () async {
    await grant();
    start();
    server.answer = (ch) => ch['kind'] == 'taskCreate'
        ? {
            'operationId': ch['operationId'],
            'status': 'conflict',
            'revision': null,
            'code': 'safety_hold_active',
          }
        : server.applied(ch);
    await engine.run();
    expect(engine.conflicts(), isEmpty);
    server.answer = null;
    await engine.run();
    expect(server.sent('taskCreate'), hasLength(2));
  });
}
