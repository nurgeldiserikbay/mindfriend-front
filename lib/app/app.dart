import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'home_shell.dart';
import 'settings_controller.dart';
import 'theme.dart';

class MindFriendApp extends StatelessWidget {
  const MindFriendApp({super.key, required this.settings, this.home});

  final SettingsController settings;

  /// Test hook; defaults to the main shell.
  final Widget? home;

  @override
  Widget build(BuildContext context) {
    return SettingsScope(
      controller: settings,
      child: ListenableBuilder(
        listenable: settings,
        builder: (context, _) => MaterialApp(
          onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          locale: settings.locale,
          supportedLocales: supportedAppLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          localeResolutionCallback: (device, supported) {
            for (final locale in supported) {
              if (locale.languageCode == device?.languageCode) return locale;
            }
            return supported.first;
          },
          home: home ?? const HomeShell(),
        ),
      ),
    );
  }
}

/// Exposes [SettingsController] to the widget tree.
class SettingsScope extends InheritedNotifier<SettingsController> {
  const SettingsScope({
    super.key,
    required SettingsController controller,
    required super.child,
  }) : super(notifier: controller);

  static SettingsController of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<SettingsScope>();
    assert(scope != null, 'SettingsScope not found');
    return scope!.notifier!;
  }
}
