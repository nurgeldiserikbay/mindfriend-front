import 'package:timezone/timezone.dart' as tz;

import '../engine/notification_policy.dart';
import '../time/local_date.dart';
import '../time/zoned_time.dart';

/// Doc 25. Only `reminder` exists in this build: a local notification at the
/// start (and optionally end) of a chosen window. Nothing detects which app
/// is open, no Usage Access, no Accessibility, no overlays, no polling.
enum RestrictionMode { reminder, enforced }

/// What the window is about. A fixed list: no installed-app inventory is
/// read or stored (doc 25 Protected access, doc 16 minimization).
enum RestrictionScope { socialMedia, shortVideo, games, phoneFree }

enum RuleState { authorized, ended, disabled, revoked, failedOpen }

extension RuleStateDb on RuleState {
  String get db => switch (this) {
    RuleState.failedOpen => 'failed_open',
    _ => name,
  };

  static RuleState parse(String v) =>
      v == 'failed_open' ? RuleState.failedOpen : RuleState.values.byName(v);
}

/// Device capability (doc 25 Capability). Enforced mode stays unsupported
/// until device evidence and store policy review exist (14, 25 Release
/// blocker); unknown capability means reminder or off (R01).
class RestrictionCapability {
  const RestrictionCapability({required this.modes, required this.reason});

  static const reminderOnly = RestrictionCapability(
    modes: {RestrictionMode.reminder},
    reason: 'enforced_not_validated',
  );

  final Set<RestrictionMode> modes;
  final String reason;

  Map<String, Object?> toJson() => {
    'modes': [for (final m in modes) m.name],
    'reason': reason,
  };
}

/// One weekly window in local wall-clock minutes. `end <= start` crosses
/// midnight and ends on the next local date.
class RuleWindow {
  const RuleWindow({
    required this.weekday,
    required this.start,
    required this.end,
  });

  factory RuleWindow.fromJson(Map<String, dynamic> j) => RuleWindow(
    weekday: j['weekday'] as int,
    start: j['start'] as int,
    end: j['end'] as int,
  );

  /// 1 = Monday … 7 = Sunday.
  final int weekday;
  final int start;
  final int end;

  bool get crossesMidnight => end <= start;

  Map<String, Object?> toJson() => {
    'weekday': weekday,
    'start': start,
    'end': end,
  };
}

class RuleValidationError implements Exception {
  const RuleValidationError(this.code);
  final String code;
}

/// Proposed maximum authorization (doc 25): 7 days, renewed explicitly only.
const maxAuthorization = Duration(days: 7);

void validateWindows(List<RuleWindow> windows) {
  if (windows.isEmpty) throw const RuleValidationError('no_windows');
  for (final w in windows) {
    if (w.weekday < 1 || w.weekday > 7) {
      throw const RuleValidationError('weekday');
    }
    for (final m in [w.start, w.end]) {
      if (m < 0 || m >= 24 * 60) throw const RuleValidationError('minute');
    }
    if (w.start == w.end) throw const RuleValidationError('empty_window');
  }
}

/// A reminder-mode rule as the engine sees it.
class RuleSnapshot {
  const RuleSnapshot({
    required this.id,
    required this.revision,
    required this.state,
    required this.mode,
    required this.expiresAt,
    required this.timezone,
    required this.windows,
    required this.endReminder,
  });

  final String id;
  final int revision;
  final RuleState state;
  final RestrictionMode mode;
  final int expiresAt;
  final String timezone;
  final List<RuleWindow> windows;
  final bool endReminder;
}

/// Kind tag for rule reminders inside the shared notification budget.
const ruleReminderKind = 'rule';

/// Window-boundary reminders for the next [horizonDays] local dates (doc 25
/// Evaluation). Only authorized, unexpired reminder-mode rules produce
/// anything; any doubt (DST gap, past, beyond expiry) produces nothing.
List<ReminderCandidate> ruleReminders(
  List<RuleSnapshot> rules, {
  required int nowUtc,
  required String deviceTimezone,
  int horizonDays = 3,
}) {
  final out = <ReminderCandidate>[];
  for (final r in rules) {
    if (r.state != RuleState.authorized ||
        r.mode != RestrictionMode.reminder ||
        r.expiresAt <= nowUtc ||
        // R09: a timezone change suspends the rule until the user confirms.
        r.timezone != deviceTimezone) {
      continue;
    }
    final location = tz.getLocation(r.timezone);
    final today = localDateOf(location, nowUtc);
    for (var i = 0; i < horizonDays; i++) {
      final date = today.addDays(i);
      final weekday = DateTime.utc(date.year, date.month, date.day).weekday;
      for (final w in r.windows.where((w) => w.weekday == weekday)) {
        void add(LocalDate d, int minute) {
          final at = resolveLocalTime(location, d, minute);
          if (at == null) return; // DST gap: skip, never shift silently
          if (at.utcMillis <= nowUtc || at.utcMillis >= r.expiresAt) return;
          out.add(
            ReminderCandidate(
              occurrenceId: r.id,
              revision: r.revision,
              localDate: d,
              localMinute: minute,
              utcMillis: at.utcMillis,
              kind: ruleReminderKind,
            ),
          );
        }

        add(date, w.start);
        if (r.endReminder)
          add(w.crossesMidnight ? date.addDays(1) : date, w.end);
      }
    }
  }
  return out;
}
