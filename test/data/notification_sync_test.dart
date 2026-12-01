import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/engine/notification_policy.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/notification_sync.dart';
import 'package:mindfriend/data/program_repository.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/fixtures.dart';
import '../fakes.dart';
import 'db_test_utils.dart';

void main() {
  late WorkspaceManager manager;
  late Database db;
  late FakeReminderPlatform os;
  late NotificationSync sync;
  late List<OccurrenceView> occ;

  setUp(() async {
    location('Asia/Almaty');
    manager = testManager();
    db = (await manager.createGuest()).db;
    final programs = ProgramRepository(
      db,
      catalog: loadCatalog(),
      now: () => DateTime.utc(2026, 12, 1, 5).millisecondsSinceEpoch,
      publicBuild: false,
    )..installCatalog();
    final today = LocalDate(2026, 12, 1);
    final e = programs.enroll(
      programId: 'P02',
      withBaseline: false,
      today: today,
      timezone: 'Asia/Almaty',
    );
    programs.setTaskCap(e.id, 2);
    programs.generateToday(today: today);
    occ = programs.occurrencesOn(today);
    os = FakeReminderPlatform();
    sync = NotificationSync(db, os, now: () => 1);
  });
  tearDown(() => manager.close());

  ReminderCandidate c(OccurrenceView o, {int rev = 1}) => ReminderCandidate(
    occurrenceId: o.id,
    revision: rev,
    localDate: LocalDate(2026, 12, 1),
    localMinute: 18 * 60,
    utcMillis: 1000 + rev,
  );

  Future<void> run(List<ReminderCandidate> d) =>
      sync.reconcile(d, title: 'MindFriend', body: 'neutral');

  test('schedules once; repeated reconcile is a no-op (dedup)', () async {
    await run([c(occ.first)]);
    await run([c(occ.first)]);
    expect(os.scheduled, hasLength(1));
    expect(os.bodies, ['MindFriend|neutral']);
    expect(
      db.select('SELECT status FROM notification_job').single['status'],
      'scheduled',
    );
  });

  test('new revision replaces the old reminder', () async {
    await run([c(occ.first)]);
    await run([c(occ.first, rev: 2)]);
    expect(os.cancelled, hasLength(1));
    expect(os.scheduled, hasLength(1));
    expect(os.scheduled.values.single, 1002);
  });

  test('empty desired list (hold, opt-out) cancels everything', () async {
    await run([c(occ.first)]);
    await run(const []);
    expect(os.scheduled, isEmpty);
    expect(
      db.select("SELECT * FROM notification_job WHERE status = 'scheduled'"),
      isEmpty,
    );
  });

  test('OS failure is recorded and retried on the next reconcile', () async {
    os.failSchedule = true;
    await run([c(occ.first)]);
    expect(
      db.select('SELECT status FROM notification_job').single['status'],
      'failed',
    );
    os.failSchedule = false;
    await run([c(occ.first)]);
    expect(os.scheduled, hasLength(1));
  });

  test('OS ids are stable and positive', () {
    final id = NotificationSync.osId('coaching:a#1@1');
    expect(id, NotificationSync.osId('coaching:a#1@1'));
    expect(id, greaterThan(0));
    expect(id, lessThan(1 << 31));
  });
}
