import 'package:material_ui/material_ui.dart';

import 'dart:async';

import 'package:timezone/timezone.dart' as tz;

import '../cloud/cloud_api.dart';
import '../cloud/cloud_auth.dart';
import '../cloud/credentials.dart';
import '../cloud/account_client.dart';
import '../cloud/catalog_client.dart';
import '../core/catalog/signed_release.dart' as signed;
import '../data/catalog_repository.dart';
import '../cloud/guest_import.dart';
import '../cloud/sync_engine.dart';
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
import '../cloud/journal_key.dart';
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
    this.cloudApi,
    this.credentials,
    this.contentKeys = const {},
    int Function()? now,
  }) : now = now ?? (() => DateTime.now().toUtc().millisecondsSinceEpoch);

  /// Optional cloud (doc 27). Null in builds without a cloud address: no
  /// cloud screen is shown and nothing is sent.
  final CloudApi? cloudApi;
  final CredentialStore? credentials;

  /// Content signing keys (SPKI by key id) for remote catalog releases.
  /// Empty: no catalog is fetched.
  final Map<String, String> contentKeys;

  /// Last catalog check failure code (no user content), cleared on success.
  String? catalogError;

  /// Fetches and applies a newer signed catalog release (ADR-14): revoked
  /// packages stop offering new tasks (UX18). Runs only in builds with a
  /// cloud address and content keys; a failure never affects local use.
  Future<CatalogApplied?> refreshCatalog() async {
    final db = _database?.db;
    if (!cloudEnabled || contentKeys.isEmpty || db == null) return null;
    final repo = CatalogRepository(db, now: now);
    try {
      final release = await CatalogClient(
        cloudApi!,
        signed.CatalogVerifier(contentKeys),
      ).fetch(lastSequence: repo.lastSequence);
      catalogError = null;
      if (release == null || !identical(db, _database?.db)) return null;
      final applied = repo.apply(release, today: today);
      changed();
      return applied;
    } on CloudError catch (e) {
      catalogError = e.isNetwork ? 'network' : e.code;
    } on signed.ReleaseRejected catch (e) {
      catalogError = e.code;
    }
    return null;
  }

  bool get cloudEnabled =>
      cloudApi != null && credentials != null && cloudApi!.config.enabled;

  CloudSession? _cloud;

  /// Signed-in session of the open account workspace, if any.
  CloudSession? get cloud => _cloud;

  SyncEngine? _sync;
  ConsentClient? _consents;

  /// Two-way sync of the account workspace; null for a guest (SYNC-13).
  SyncEngine? get syncEngine => _sync;

  /// Cloud consents of the account workspace.
  ConsentClient? get consents => _consents;

  JournalKeyring? _journalKeys;

  /// Passphrase-wrapped account journal key (ADR-29); null for a guest.
  JournalKeyring? get journalKeys => _journalKeys;

  bool _syncing = false;
  bool get syncing => _syncing;

  /// Last sync failure code, cleared by the next success. Never contains
  /// user content.
  String? syncError;
  SyncSummary? lastSync;

  /// One pass; a failure is reported, not retried in a loop (doc 28: no
  /// retry storm). Local use is never blocked by it.
  Future<SyncSummary?> syncNow() async {
    final engine = _sync;
    if (engine == null || _syncing) return null;
    _syncing = true;
    notifyListeners();
    try {
      final r = await engine.run();
      lastSync = r;
      syncError = null;
      return r;
    } on CloudError catch (e) {
      syncError = e.isNetwork ? 'network' : e.code;
      if (_cloud?.signedOut ?? false) _wireCloud(null);
      return null;
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  /// After a local safety hold activation or release: the screen updates
  /// at once and, for an account, the change is sent right away so other
  /// devices hold too (doc 45). Offline it waits in the hold queue.
  void holdChanged() {
    changed();
    if (_sync != null) unawaited(syncNow());
  }

  /// The guest workspace on this device, if any.
  Future<String?> guestWorkspaceId() async {
    final state = await manager.registry.load();
    return state.workspaces.where((w) => w.kind == 'guest').firstOrNull?.id;
  }

  /// What the guest workspace could bring into this account (U19). Null
  /// when this is not a signed-in account workspace or there is no guest.
  Future<GuestImportSelection?> guestImportSelection() async {
    final db = _database?.db;
    final guest = await guestWorkspaceId();
    if (_cloud == null || db == null || guest == null) return null;
    return manager.readOther(guest, (g) => GuestImport.select(guest, g, db));
  }

  /// Explicit import of the chosen [categories] (doc 27, 38). Pulls first so
  /// a retry skips what an earlier attempt already committed, then pulls the
  /// imported records into this workspace. Returns the number imported.
  Future<int> importGuest(Set<String> categories) async {
    final cloud = _cloud;
    if (cloud == null) return 0;
    await syncNow();
    final selection = await guestImportSelection();
    if (selection == null || selection.isEmpty) return 0;
    final n = await GuestImport(cloud).run(
      selection,
      categories: categories,
      consentVersion: cloudApi!.config.privacyVersion,
    );
    await syncNow();
    return n;
  }

  AccountClient? _account;

  /// Cloud export and account deletion of the open account workspace.
  AccountClient? get accountClient => _account;

  /// After `DELETE /v1/me` succeeded: every server session is revoked, so
  /// the credential goes; the local copy is kept or deleted as chosen, then
  /// the guest workspace (or onboarding) opens.
  Future<void> accountDeleted({required bool deleteLocalCopy}) async {
    final id = _database?.workspaceId;
    _wireCloud(null);
    if (id != null) await credentials?.delete(id);
    if (deleteLocalCopy) {
      await deleteLocalData();
    } else {
      close();
    }
    await _openGuestOrOnboarding();
  }

  void _wireCloud(CloudSession? cloud) {
    _cloud = cloud;
    _sync = null;
    _consents = null;
    _account = null;
    _journalKeys = null;
    final db = _database?.db;
    if (cloud == null || db == null) return;
    _journalKeys = JournalKeyring(
      db,
      manager.keyStore,
      workspaceId: _database!.workspaceId,
      session: cloud,
    );
    _sync = SyncEngine(
      db,
      cloud,
      deviceId: cloud.deviceId,
      onRemoteHold: (hold) {
        _safety?.adoptRemote(hold: hold, today: today);
      },
      journal: () => _journal,
      keyring: _journalKeys,
    );
    _consents = ConsentClient(db, cloud, now: now);
    _account = AccountClient(cloud);
  }

  /// Kind of the open workspace: 'guest' or 'account'.
  String? get workspaceKind => _database == null
      ? null
      : _database!.db.select('SELECT kind FROM workspace').first['kind']
            as String;

  /// Called after the e-mail code (and terms, for a new account). Opens the
  /// local workspace of that account, creating it on first sign-in; guest
  /// data stays in the guest workspace (doc 27 Guest import).
  Future<void> completeSignIn(TokenGrant grant) async {
    final store = credentials!;
    final accountId = grant.credentials.accountId;
    // Eligibility was confirmed on this device (U02); the account workspace
    // keeps the same fact and time, and the chosen language.
    final previous = _database == null
        ? null
        : SettingsRepository(_database!.db, now: now);
    final adultAt = previous?.get(SettingsRepository.keyAdultConfirmedAt);
    final locale = previous?.get(SettingsRepository.keyLocale);
    final existing = await manager.accountWorkspace(accountId);
    final LocalDatabase database;
    if (existing != null) {
      final r = await manager.switchTo(existing.id);
      if (r is! Opened) {
        _set(_statusFor(r));
        return;
      }
      database = r.database;
    } else {
      database = await manager.createAccount(accountId);
    }
    await store.write(database.workspaceId, grant.credentials);
    final repo = SettingsRepository(database.db, now: now);
    if (repo.get(SettingsRepository.keyAdultConfirmedAt) == null) {
      repo.set(
        SettingsRepository.keyAdultConfirmedAt,
        adultAt ?? now().toString(),
      );
    }
    if (repo.get(SettingsRepository.keyLocale) == null && locale != null) {
      repo.set(SettingsRepository.keyLocale, locale);
    }
    final cloud = CloudSession(
      api: cloudApi!,
      store: store,
      workspaceId: database.workspaceId,
      deviceId: await store.deviceId(),
      initial: grant,
    );
    _attach(database);
    _wireCloud(cloud);
    notifyListeners();
    unawaited(syncNow());
  }

  /// Sign out of the account workspace. The local copy is kept unless the
  /// user chose to delete it (doc 27: separate local retention choice).
  /// Then returns to the guest workspace if there is one.
  Future<void> signOut({required bool deleteLocalCopy}) async {
    await _cloud?.signOut();
    _wireCloud(null);
    if (deleteLocalCopy) {
      await deleteLocalData();
    } else {
      close();
    }
    await _openGuestOrOnboarding();
  }

  /// Opens another local workspace (guest or account).
  Future<void> switchWorkspace(String workspaceId) async {
    _wireCloud(null);
    close();
    final r = await manager.switchTo(workspaceId);
    if (r is Opened) {
      await _attachWithCloud(r.database);
    } else {
      _set(_statusFor(r));
    }
  }

  Future<void> _openGuestOrOnboarding() async {
    final state = await manager.registry.load();
    final guest = state.workspaces.where((w) => w.kind == 'guest').firstOrNull;
    if (guest == null) {
      _set(SessionStatus.onboarding);
      return;
    }
    await switchWorkspace(guest.id);
  }

  Future<void> _attachWithCloud(LocalDatabase database) async {
    _wireCloud(null);
    CloudSession? cloud;
    final store = credentials;
    if (cloudEnabled && store != null) {
      final creds = await store.read(database.workspaceId);
      if (creds != null) {
        cloud = CloudSession(
          api: cloudApi!,
          store: store,
          workspaceId: database.workspaceId,
          deviceId: await store.deviceId(),
        );
      }
    }
    _attach(database);
    _wireCloud(cloud);
    if (cloud != null) {
      notifyListeners();
      unawaited(syncNow());
    }
  }

  SessionStatus _statusFor(OpenResult r) => switch (r) {
    NoWorkspace() => SessionStatus.onboarding,
    Opened() => SessionStatus.ready,
    KeyUnavailable() => SessionStatus.keyUnavailable,
    DatabaseMissing() => SessionStatus.databaseMissing,
    MigrationFailed() => SessionStatus.migrationFailed,
  };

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
        await _attachWithCloud(database);
        unawaited(refreshCatalog());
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
    _sync = null;
    _consents = null;
    _account = null;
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
