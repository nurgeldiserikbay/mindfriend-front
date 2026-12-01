import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:path_provider/path_provider.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'app/app.dart';
import 'app/build_config.dart';
import 'app/session.dart';
import 'app/settings_controller.dart';
import 'cloud/catalog_client.dart';
import 'cloud/cloud_api.dart';
import 'cloud/cloud_config.dart';
import 'cloud/credentials.dart';
import 'core/catalog/catalog.dart';
import 'core/safety/safety_resources.dart';
import 'data/workspace/key_store.dart';
import 'data/workspace/workspace_manager.dart';
import 'data/workspace/workspace_registry.dart';
import 'platform/reminder_platform.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Application support dir is excluded from backups via android:allowBackup
  // and iOS backup flags (doc 28, NFR08).
  final support = await getApplicationSupportDirectory();
  tzdata.initializeTimeZones();
  final catalog = ContentPackage.parse(
    await rootBundle.loadString('assets/content/catalog-0.1.0.ru.json'),
  );
  final resources = await _loadResources();
  final settings = SettingsController();
  final keyStore = SecureKeyStore();
  final cloud = CloudConfig.fromEnvironment(
    publicBuild: BuildConfig.isPublicBuild,
  );
  final session = AppSession(
    catalog: catalog,
    timezoneName: await _deviceTimezone(),
    publicBuild: BuildConfig.isPublicBuild,
    resources: resources,
    reminderPlatform: LocalNotificationsPlatform(),
    manager: WorkspaceManager(
      registry: WorkspaceRegistry(Directory('${support.path}/workspaces')),
      keyStore: keyStore,
    ),
    settings: settings,
    // No cloud address in the build: no client, no account screen, no traffic.
    cloudApi: cloud.enabled ? CloudApi(cloud) : null,
    credentials: cloud.enabled ? CredentialStore(keyStore) : null,
    contentKeys: contentKeys(publicBuild: BuildConfig.isPublicBuild),
  );
  runApp(MindFriendApp(settings: settings, session: session));
  unawaited(session.start());
}

Future<String> _deviceTimezone() async {
  try {
    final info = await FlutterTimezone.getLocalTimezone();
    tz.getLocation(info.identifier);
    return info.identifier;
  } catch (_) {
    // Unknown zone: schedule in UTC rather than guess (doc 23 Time).
    return 'UTC';
  }
}

/// A package failing its integrity check is not used; U15 then shows only
/// the generic emergency guidance (CR-06).
Future<SafetyResourcePackage> _loadResources() async {
  try {
    return SafetyResourcePackage.parse(
      await rootBundle.loadString(bundledSafetyResourcesAsset),
      expectedSha256: bundledSafetyResourcesSha256,
    );
  } catch (_) {
    return SafetyResourcePackage.empty;
  }
}
