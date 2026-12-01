import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'app/app.dart';
import 'app/session.dart';
import 'app/settings_controller.dart';
import 'data/workspace/key_store.dart';
import 'data/workspace/workspace_manager.dart';
import 'data/workspace/workspace_registry.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Application support dir is excluded from backups via android:allowBackup
  // and iOS backup flags (doc 28, NFR08).
  final support = await getApplicationSupportDirectory();
  final settings = SettingsController();
  final session = AppSession(
    manager: WorkspaceManager(
      registry: WorkspaceRegistry(Directory('${support.path}/workspaces')),
      keyStore: SecureKeyStore(),
    ),
    settings: settings,
  );
  runApp(MindFriendApp(settings: settings, session: session));
  unawaited(session.start());
}
