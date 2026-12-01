import 'package:material_ui/material_ui.dart';

import 'dart:async';

import 'package:timezone/timezone.dart' as tz;

import '../core/catalog/catalog.dart';
import '../core/engine/notification_policy.dart';
import '../core/restrictions/restriction_rules.dart';
import '../core/safety/safety_resources.dart';
import '../core/time/local_date.dart';
import '../core/time/zoned_time.dart';
import '../data/journal/journal_repository.dart';
import '../data/notification_sync.dart';
import '../l10n/app_localizations.dart';
import '../platform/reminder_platform.dart';
import '../data/program_repository.dart';
import '../data/restriction_repository.dart';
import '../data/review_repository.dart';
import '../data/safety_repository.dart';
import '../data/settings_repository.dart';
import '../data/workspace/workspace_manager.dart';
import 'settings_controller.dart';

enum SessionStatus {
  loading,
  onboarding,
  ready,
  keyUnavailable,
  databaseMissing,
  migrationFailed,
}

/// Top-level lifecycle: which workspace is open and what the user sees.
/// Local use never waits for network (FR-01, UX01).
class AppSession extends ChangeNotifier {
  AppSession({
    required this.manager,
    required this.settings,
    required this.catalog,
    required this.timezoneName,
    this.publicBuild = false,
    this.resources = SafetyResourcePackage.empty,
    this.reminderPlatform = const NoReminderPlatform(),
    int Function()? now,
  }) : now = now ?? (() => DateTime.now().toUtc().millisecondsSinceEpoch);

  final WorkspaceManager manager;
  final SettingsController settings;

  /// Bundled content package (draft in development builds).
  final ContentPackage catalog;

  /// Device IANA zone used for new enrollments and "today" when no program.
  final String timezoneName;
  final bool publicBuild;

  /// Bundled offline crisis resources (doc 55); usable before onboarding.
  final SafetyResourcePackage resources;

  /// OS notifications adapter; a no-op on host tests.
  final ReminderPlatform reminderPlatform;
  final int Function() now;
  NotificationSync? _notifications;
  NotificationSync? _ruleNotifications;

  RestrictionRepository? _restrictions;

  /// Reminder-mode restriction windows (doc 25); device-local.
  RestrictionRepository? get restrictions => _restrictions;

  ProgramRepository? _programs;

  /// Available once a workspace is open.
  ProgramRepository? get programs => _programs;

  ReviewRepository? _reviews;

  /// Check-ins, progress and weekly review; available with [programs].
  ReviewRepository? get reviews => _reviews;

  SafetyRepository? _safety;

  /// Local safety hold; available once a workspace is open.
  SafetyRepository? get safety => _safety;

  JournalRepository? _journal;

  /// Encrypted journal and task artifacts; locked when its key is missing.
  JournalRepository? get journal => _journal;

  /// Local date "today" in the enrollment zone (or device zone).
  LocalDate get today {
    final zone = _programs?.currentEnrollment()?.timezone ?? timezoneName;
    return localDateOf(tz.getLocation(zone), now());
  }

  /// Screens call this after a local mutation so dependants rebuild.
  void changed() {
    notifyListeners();
    unawaited(syncReminders());
  }

  /// Brings OS reminders in line with the database: coaching reminders only
  /// with opt-in, rule reminders only for authorized rules, none under safety
  /// hold; both share quiet hours and the daily limit (BR-16, REM-02).
  Future<void> syncReminders() async {
    final sync = _notifications;
    final ruleSync = _ruleNotifications;
    final programs = _programs;
    final restrictions = _restrictions;
    if (sync == null || ruleSync == null || programs == null) return;
    final windows = programs.currentEnrollment()?.windows;
    final selected = selectReminders(
      optedIn: true,
      safetyHold: programs.safetyHold,
      nowUtc: now(),
      isQuiet: windows?.isQuiet ?? (_) => false,
      candidates: [
        if (settings.reminders) ...programs.tasks.reminderCandidates(),
        if (restrictions != null)
          ...ruleReminders(
            [for (final r in restrictions.rules()) r.snapshot],
            nowUtc: now(),
            deviceTimezone: timezoneName,
          ),
      ],
    );
    final l10n = lookupAppLocalizations(settings.locale ?? const Locale('ru'));
    await sync.reconcile(
      [
        for (final c in selected)
          if (c.kind != ruleReminderKind) c,
      ],
      title: l10n.appTitle,
      body: l10n.reminderBody,
    );
    await ruleSync.reconcile(
      [
        for (final c in selected)
          if (c.kind == ruleReminderKind) c,
      ],
      title: l10n.appTitle,
      body: l10n.ruleReminderBody,
    );
  }

  /// U17: cancel reminders, delete the local workspace, return to U01.
  Future<void> deleteLocalData() async {
    final sync = _notifications;
    if (sync != null) {
      await sync.reconcile(const [], title: '', body: '');
    }
    await _ruleNotifications?.reconcile(const [], title: '', body: '');
    await manager.deleteCurrent();
    _database = null;
    _programs = null;
    _reviews = null;
    _journal = null;
    _safety = null;
    _notifications = null;
    _ruleNotifications = null;
    _restrictions = null;
    settings.detach();
    _set(SessionStatus.onboarding);
  }

  SessionStatus _status = SessionStatus.loading;
  LocalDatabase? _database;

  SessionStatus get status => _status;
  LocalDatabase? get database => _database;

  Future<void> start() async {
    _set(SessionStatus.loading);
    final result = await manager.openCurrent();
    switch (result) {
      case NoWorkspace():
        _set(SessionStatus.onboarding);
      case Opened(:final database):
        _attach(database);
      case KeyUnavailable():
        _set(SessionStatus.keyUnavailable);
      case DatabaseMissing():
        _set(SessionStatus.databaseMissing);
      case MigrationFailed():
        _set(SessionStatus.migrationFailed);
    }
  }

  /// U02 confirmed: create the guest workspace. Only the confirmation time is
  /// stored, never a birth date (BR-01).
  Future<void> completeEligibility() async {
    final database = await manager.createGuest();
    SettingsRepository(
      database.db,
      now: now,
    ).set(SettingsRepository.keyAdultConfirmedAt, now().toString());
    _attach(database);
  }

  /// Explicit user choice after [SessionStatus.databaseMissing]. Old registry
  /// entries are kept; nothing is deleted.
  void startOver() => _set(SessionStatus.onboarding);

  void close() {
    manager.close();
    _database = null;
    _programs = null;
    _reviews = null;
    _journal = null;
    _safety = null;
    _notifications = null;
    _ruleNotifications = null;
    _restrictions = null;
    settings.detach();
  }

  void _attach(LocalDatabase database) {
    _database = database;
    settings.attach(SettingsRepository(database.db, now: now));
    _programs = ProgramRepository(
      database.db,
      catalog: catalog,
      now: now,
      publicBuild: publicBuild,
    )..installCatalog();
    _reviews = ReviewRepository(database.db, programs: _programs!, now: now);
    _safety = SafetyRepository(database.db, programs: _programs!, now: now);
    _notifications = NotificationSync(database.db, reminderPlatform, now: now);
    _ruleNotifications = NotificationSync(
      database.db,
      reminderPlatform,
      now: now,
      table: 'rule_reminder_job',
      refColumn: 'rule_id',
    );
    _restrictions = RestrictionRepository(database.db, now: now);
    _journal = JournalRepository(
      database.db,
      key: database.journalKey,
      now: now,
    );
    _set(SessionStatus.ready);
  }

  void _set(SessionStatus status) {
    _status = status;
    notifyListeners();
  }
}

/// Exposes [AppSession] to screens. Absent in single-screen widget tests.
class SessionScope extends InheritedNotifier<AppSession> {
  const SessionScope({
    super.key,
    required AppSession session,
    required super.child,
  }) : super(notifier: session);

  static AppSession? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SessionScope>()?.notifier;
}
