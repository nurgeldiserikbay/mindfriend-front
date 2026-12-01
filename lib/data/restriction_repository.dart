import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../core/restrictions/restriction_rules.dart';
import 'db/tx.dart';

class RuleView {
  const RuleView({
    required this.id,
    required this.scope,
    required this.snapshot,
    required this.consentRevision,
  });

  final String id;
  final RestrictionScope scope;
  final RuleSnapshot snapshot;
  final int consentRevision;
}

/// Local restriction rules in reminder mode (doc 25). Device-only; nothing
/// is synced. Authorization records a `restrictions` consent revision and
/// lasts at most 7 days; renewal is a new explicit authorization.
class RestrictionRepository {
  RestrictionRepository(this._db, {required this.now, Uuid? uuid})
    : _uuid = uuid ?? const Uuid();

  static const policyVersion = 'local-reminder-0.1';

  final Database _db;
  final int Function() now;
  final Uuid _uuid;

  /// Only reminder mode is offered until device and policy evidence exist.
  RestrictionCapability get capability => RestrictionCapability.reminderOnly;

  String get deviceId {
    final rows = _db.select(
      "SELECT value FROM app_setting WHERE key = 'device_id'",
    );
    if (rows.isNotEmpty) return rows.first['value'] as String;
    final id = _uuid.v4();
    _db.execute(
      "INSERT INTO app_setting(key, value, updated_at) VALUES ('device_id', ?, ?)",
      [id, now()],
    );
    return id;
  }

  int get disableEpoch =>
      _db
              .select('SELECT disable_epoch FROM safety_control WHERE id = 1')
              .first['disable_epoch']
          as int;

  /// Creates an authorized reminder rule after the user saw the preview.
  RuleView authorize({
    required RestrictionScope scope,
    required List<RuleWindow> windows,
    required bool endReminder,
    required String timezone,
    RestrictionMode mode = RestrictionMode.reminder,
  }) => _db.transaction(() {
    if (!capability.modes.contains(mode)) {
      throw const RuleValidationError('mode_unsupported');
    }
    validateWindows(windows);
    final id = _uuid.v4();
    final consent = _grantConsent();
    _db.execute(
      'INSERT INTO restriction_rule(id, device_id, scope, consent_revision, expires_at, mode, revision, state, schedule) '
      "VALUES (?, ?, ?, ?, ?, ?, 1, 'authorized', ?)",
      [
        id,
        deviceId,
        scope.name,
        consent,
        now() + maxAuthorization.inMilliseconds,
        mode.name,
        _schedule(timezone, windows, endReminder),
      ],
    );
    return rule(id)!;
  });

  /// Fresh explicit authorization for another 7 days (no auto extension).
  /// Also confirms the rule in the current device [timezone] (R09).
  RuleView renew(String id, {required String timezone}) => _db.transaction(() {
    final r = rule(id);
    if (r == null) throw const RuleValidationError('unknown');
    final consent = _grantConsent();
    final s = r.snapshot;
    _db.execute(
      "UPDATE restriction_rule SET state = 'authorized', expires_at = ?, consent_revision = ?, "
      'schedule = ?, revision = revision + 1 WHERE id = ?',
      [
        now() + maxAuthorization.inMilliseconds,
        consent,
        _schedule(timezone, s.windows, s.endReminder),
        id,
      ],
    );
    return rule(id)!;
  });

  void disable(String id) => _db.execute(
    "UPDATE restriction_rule SET state = 'disabled', revision = revision + 1 "
    "WHERE id = ? AND state = 'authorized'",
    [id],
  );

  /// Global emergency off (doc 25 disableAll, UX24): no confirmation, works
  /// offline, bumps the disable epoch and needs fresh authorization after.
  void disableAll() => _db.transaction(() {
    _db.execute(
      'UPDATE safety_control SET disable_epoch = disable_epoch + 1, updated_at = ? WHERE id = 1',
      [now()],
    );
    _db.execute(
      "UPDATE restriction_rule SET state = 'disabled', revision = revision + 1 WHERE state = 'authorized'",
    );
  });

  /// Rules with expired authorization become `ended` (R10).
  List<RuleView> rules() {
    _db.execute(
      "UPDATE restriction_rule SET state = 'ended', revision = revision + 1 "
      "WHERE state = 'authorized' AND expires_at <= ?",
      [now()],
    );
    return [
      for (final r in _db.select(
        'SELECT * FROM restriction_rule ORDER BY expires_at DESC',
      ))
        _view(r),
    ];
  }

  RuleView? rule(String id) {
    final rows = _db.select('SELECT * FROM restriction_rule WHERE id = ?', [
      id,
    ]);
    return rows.isEmpty ? null : _view(rows.first);
  }

  bool get anyAuthorized =>
      rules().any((r) => r.snapshot.state == RuleState.authorized);

  int _grantConsent() {
    final rev =
        (_db
                    .select(
                      "SELECT max(revision) AS r FROM consent WHERE purpose = 'restrictions'",
                    )
                    .first['r']
                as int? ??
            0) +
        1;
    _db.execute(
      "INSERT INTO consent(purpose, revision, granted, policy_version, recorded_at) VALUES ('restrictions', ?, 1, ?, ?)",
      [rev, policyVersion, now()],
    );
    return rev;
  }

  static String _schedule(
    String timezone,
    List<RuleWindow> windows,
    bool endReminder,
  ) => jsonEncode({
    'timezone': timezone,
    'end_reminder': endReminder,
    'windows': [for (final w in windows) w.toJson()],
  });

  RuleView _view(Row r) {
    final schedule =
        jsonDecode(r['schedule'] as String) as Map<String, dynamic>;
    return RuleView(
      id: r['id'] as String,
      scope: RestrictionScope.values.byName(r['scope'] as String),
      consentRevision: r['consent_revision'] as int,
      snapshot: RuleSnapshot(
        id: r['id'] as String,
        revision: r['revision'] as int,
        state: RuleStateDb.parse(r['state'] as String),
        mode: RestrictionMode.values.byName(r['mode'] as String),
        expiresAt: r['expires_at'] as int,
        timezone: schedule['timezone'] as String,
        endReminder: schedule['end_reminder'] as bool,
        windows: [
          for (final w
              in (schedule['windows'] as List).cast<Map<String, dynamic>>())
            RuleWindow.fromJson(w),
        ],
      ),
    );
  }
}
