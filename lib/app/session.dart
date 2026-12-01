import 'package:material_ui/material_ui.dart';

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
    int Function()? now,
  }) : now = now ?? (() => DateTime.now().toUtc().millisecondsSinceEpoch);

  final WorkspaceManager manager;
  final SettingsController settings;
  final int Function() now;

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
    settings.detach();
  }

  void _attach(LocalDatabase database) {
    _database = database;
    settings.attach(SettingsRepository(database.db, now: now));
    _set(SessionStatus.ready);
  }

  void _set(SessionStatus status) {
    _status = status;
    notifyListeners();
  }
}
