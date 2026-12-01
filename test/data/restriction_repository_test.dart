import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/restrictions/restriction_rules.dart';
import 'package:mindfriend/core/engine/notification_policy.dart';
import 'package:mindfriend/core/time/local_date.dart';
import 'package:mindfriend/data/notification_sync.dart';
import 'package:mindfriend/data/program_repository.dart';
import 'package:mindfriend/data/restriction_repository.dart';
import 'package:mindfriend/data/safety_repository.dart';
import 'package:mindfriend/data/workspace/workspace_manager.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/fixtures.dart';
import '../fakes.dart';
import 'db_test_utils.dart';

void main() {
  late WorkspaceManager manager;
  late Database db;
  late RestrictionRepository repo;
  late int clock;

  setUp(() async {
    location('Asia/Almaty');
    manager = testManager();
    db = (await manager.createGuest()).db;
    clock = DateTime.utc(2026, 12, 1, 5).millisecondsSinceEpoch;
    repo = RestrictionRepository(db, now: () => clock);
  });
  tearDown(() => manager.close());

  RuleView add() => repo.authorize(
    scope: RestrictionScope.socialMedia,
    windows: const [RuleWindow(weekday: 2, start: 21 * 60, end: 23 * 60)],
    endReminder: false,
    timezone: 'Asia/Almaty',
  );

  test('authorize records consent and a 7-day expiry; device only', () {
    final r = add();
    expect(r.snapshot.state, RuleState.authorized);
    expect(
      r.snapshot.expiresAt - clock,
      const Duration(days: 7).inMilliseconds,
    );
    final consent = db.select(
      "SELECT revision, granted FROM consent WHERE purpose = 'restrictions'",
    );
    expect(consent.single['revision'], r.consentRevision);
    expect(
      db.select('SELECT device_id FROM restriction_rule').single['device_id'],
      repo.deviceId,
    );
  });

  test('R01 enforced mode is rejected; invalid windows rejected', () {
    expect(
      () => repo.authorize(
        scope: RestrictionScope.games,
        windows: const [RuleWindow(weekday: 1, start: 0, end: 60)],
        endReminder: false,
        timezone: 'Asia/Almaty',
        mode: RestrictionMode.enforced,
      ),
      throwsA(isA<RuleValidationError>()),
    );
    expect(
      () => repo.authorize(
        scope: RestrictionScope.games,
        windows: const [],
        endReminder: false,
        timezone: 'Asia/Almaty',
      ),
      throwsA(isA<RuleValidationError>()),
    );
    expect(repo.rules(), isEmpty);
  });

  test('R10 expiry ends the rule; renewal is a new explicit consent', () {
    final r = add();
    clock = r.snapshot.expiresAt;
    expect(repo.rules().single.snapshot.state, RuleState.ended);
    final renewed = repo.renew(r.id, timezone: 'Europe/Moscow');
    expect(renewed.snapshot.state, RuleState.authorized);
    expect(renewed.snapshot.timezone, 'Europe/Moscow');
    expect(renewed.consentRevision, r.consentRevision + 1);
  });

  test('R04/R05 disableAll stops every rule offline and bumps the epoch', () {
    add();
    add();
    final epoch = repo.disableEpoch;
    repo.disableAll();
    expect(repo.disableEpoch, epoch + 1);
    expect(repo.rules().map((r) => r.snapshot.state), [
      RuleState.disabled,
      RuleState.disabled,
    ]);
    expect(repo.anyAuthorized, isFalse);
  });

  test('HOLD-06 safety hold disables restrictions', () {
    final programs = ProgramRepository(
      db,
      catalog: loadCatalog(),
      now: () => clock,
      publicBuild: false,
    )..installCatalog();
    add();
    SafetyRepository(db, programs: programs, now: () => clock).activate(
      operationId: 'op',
      source: DangerSignal.sigA,
      today: LocalDate(2026, 12, 1),
    );
    expect(repo.rules().single.snapshot.state, RuleState.disabled);
  });

  test('REM-03 disableAll cancels scheduled rule reminders', () async {
    final r = add();
    final os = FakeReminderPlatform();
    final sync = NotificationSync(
      db,
      os,
      now: () => clock,
      table: 'rule_reminder_job',
      refColumn: 'rule_id',
    );
    List<ReminderCandidate> desired() => ruleReminders(
      [for (final v in repo.rules()) v.snapshot],
      nowUtc: clock,
      deviceTimezone: 'Asia/Almaty',
    );
    await sync.reconcile(desired(), title: 't', body: 'b');
    expect(os.scheduled, isNotEmpty);
    expect(r.id, isNotEmpty);
    repo.disableAll();
    await sync.reconcile(desired(), title: 't', body: 'b');
    expect(os.scheduled, isEmpty);
    expect(
      db
          .select(
            "SELECT count(*) AS n FROM rule_reminder_job WHERE status = 'scheduled'",
          )
          .single['n'],
      0,
    );
  });
}
