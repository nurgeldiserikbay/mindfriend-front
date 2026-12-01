import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/engine/notification_policy.dart';
import 'package:mindfriend/core/restrictions/restriction_rules.dart';
import 'package:mindfriend/core/time/local_date.dart';

import 'fixtures.dart';

RuleSnapshot rule({
  List<RuleWindow> windows = const [
    RuleWindow(weekday: 2, start: 21 * 60, end: 23 * 60),
  ],
  String zone = 'Asia/Almaty',
  RuleState state = RuleState.authorized,
  RestrictionMode mode = RestrictionMode.reminder,
  int expiresAt = 1 << 50,
  bool endReminder = false,
}) => RuleSnapshot(
  id: 'r1',
  revision: 1,
  state: state,
  mode: mode,
  expiresAt: expiresAt,
  timezone: zone,
  windows: windows,
  endReminder: endReminder,
);

void main() {
  setUpAll(() => location('Asia/Almaty'));
  // Tuesday 2026-12-01 10:00 Almaty (UTC+5).
  final now = DateTime.utc(2026, 12, 1, 5).millisecondsSinceEpoch;

  test('start reminder in the rule zone; end reminder optional', () {
    final starts = ruleReminders(
      [rule()],
      nowUtc: now,
      deviceTimezone: 'Asia/Almaty',
    );
    expect(starts, hasLength(1));
    expect(
      starts.single.utcMillis,
      DateTime.utc(2026, 12, 1, 16).millisecondsSinceEpoch,
    );
    expect(starts.single.kind, ruleReminderKind);
    final both = ruleReminders(
      [rule(endReminder: true)],
      nowUtc: now,
      deviceTimezone: 'Asia/Almaty',
    );
    expect(both.map((c) => c.localMinute), [21 * 60, 23 * 60]);
  });

  test('window crossing midnight ends on the next local date', () {
    final c = ruleReminders(
      [
        rule(
          windows: const [RuleWindow(weekday: 2, start: 23 * 60, end: 60)],
          endReminder: true,
        ),
      ],
      nowUtc: now,
      deviceTimezone: 'Asia/Almaty',
    );
    expect(c.map((x) => x.localDate), [
      LocalDate(2026, 12, 1),
      LocalDate(2026, 12, 2),
    ]);
  });

  test('DST gap start is skipped, not shifted', () {
    location('Europe/Berlin');
    // 2027-03-28 is a Sunday; 02:30 does not exist in Berlin.
    final c = ruleReminders(
      [
        rule(
          zone: 'Europe/Berlin',
          windows: const [RuleWindow(weekday: 7, start: 150, end: 300)],
          endReminder: true,
        ),
      ],
      nowUtc: DateTime.utc(2027, 3, 27, 12).millisecondsSinceEpoch,
      deviceTimezone: 'Europe/Berlin',
    );
    expect(c.map((x) => x.localMinute), [300]);
  });

  test('R10 nothing at or after expiry; only authorized reminder rules', () {
    final at16 = DateTime.utc(2026, 12, 1, 16).millisecondsSinceEpoch;
    expect(
      ruleReminders(
        [rule(expiresAt: at16)],
        nowUtc: now,
        deviceTimezone: 'Asia/Almaty',
      ),
      isEmpty,
    );
    for (final s in [RuleState.disabled, RuleState.ended, RuleState.revoked]) {
      expect(
        ruleReminders(
          [rule(state: s)],
          nowUtc: now,
          deviceTimezone: 'Asia/Almaty',
        ),
        isEmpty,
      );
    }
    expect(
      ruleReminders(
        [rule(mode: RestrictionMode.enforced)],
        nowUtc: now,
        deviceTimezone: 'Asia/Almaty',
      ),
      isEmpty,
    );
  });

  test('R09 timezone change suspends reminders until confirmed', () {
    expect(
      ruleReminders([rule()], nowUtc: now, deviceTimezone: 'Europe/Moscow'),
      isEmpty,
    );
  });

  test('R01 capability reports reminder only', () {
    final cap = RestrictionCapability.reminderOnly;
    expect(cap.modes, {RestrictionMode.reminder});
    expect(cap.reason, 'enforced_not_validated');
  });

  test('window validation', () {
    expect(
      () => validateWindows(const []),
      throwsA(isA<RuleValidationError>()),
    );
    for (final w in const [
      RuleWindow(weekday: 0, start: 0, end: 10),
      RuleWindow(weekday: 1, start: 0, end: 1440),
      RuleWindow(weekday: 1, start: 60, end: 60),
    ]) {
      expect(() => validateWindows([w]), throwsA(isA<RuleValidationError>()));
    }
  });

  test('REM-02 rule reminders share quiet hours and the daily limit', () {
    final rules = ruleReminders(
      [
        rule(
          windows: const [
            RuleWindow(weekday: 2, start: 19 * 60, end: 20 * 60),
            RuleWindow(weekday: 2, start: 22 * 60 + 30, end: 23 * 60 + 30),
          ],
        ),
      ],
      nowUtc: now,
      deviceTimezone: 'Asia/Almaty',
    );
    final coaching = ReminderCandidate(
      occurrenceId: 'o1',
      revision: 1,
      localDate: LocalDate(2026, 12, 1),
      localMinute: 18 * 60,
      utcMillis: DateTime.utc(2026, 12, 1, 13).millisecondsSinceEpoch,
    );
    final picked = selectReminders(
      optedIn: true,
      safetyHold: false,
      candidates: [coaching, ...rules],
      nowUtc: now,
      isQuiet: (m) => m >= 22 * 60,
    );
    expect(picked.map((c) => c.localMinute), [18 * 60, 19 * 60]);
    expect(
      selectReminders(
        optedIn: true,
        safetyHold: true,
        candidates: rules,
        nowUtc: now,
        isQuiet: (_) => false,
      ),
      isEmpty,
    );
  });
}
