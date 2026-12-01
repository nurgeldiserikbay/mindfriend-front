import 'package:material_ui/material_ui.dart';

import '../features/onboarding/onboarding_flow.dart';
import '../features/storage/storage_problem_screen.dart';
import '../l10n/app_localizations.dart' show AppLocalizations;
import 'home_shell.dart';
import 'session.dart';
import 'settings_controller.dart';
import 'theme.dart';

class MindFriendApp extends StatelessWidget {
  const MindFriendApp({
    super.key,
    required this.settings,
    this.session,
    this.home,
  });

  final SettingsController settings;

  /// Drives onboarding/storage states. When null (widget tests of single
  /// screens) [home] or the main shell is shown directly.
  final AppSession? session;

  /// Test hook; overrides the session-driven root.
  final Widget? home;

  @override
  Widget build(BuildContext context) {
    final app = SettingsScope(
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
          home:
              home ??
              (session == null
                  ? const HomeShell()
                  : _SessionRoot(session: session!)),
        ),
      ),
    );
    return session == null ? app : SessionScope(session: session!, child: app);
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

class _SessionRoot extends StatelessWidget {
  const _SessionRoot({required this.session});

  final AppSession session;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => switch (session.status) {
        SessionStatus.loading => Scaffold(
          body: Center(
            child: Semantics(
              label: AppLocalizations.of(context).storageLoading,
              child: const CircularProgressIndicator(),
            ),
          ),
        ),
        SessionStatus.onboarding => OnboardingFlow(
          onAdultConfirmed: session.completeEligibility,
        ),
        SessionStatus.ready => const HomeShell(),
        _ => StorageProblemScreen(session: session),
      },
    );
  }
}
