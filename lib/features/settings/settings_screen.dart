import 'package:material_ui/material_ui.dart';

import '../../app/app.dart';
import '../../app/session.dart';
import '../account/account_screen.dart';
import '../privacy/privacy_screen.dart';
import '../restrictions/restrictions_screen.dart';
import '../../app/theme.dart';
import '../../l10n/app_localizations.dart';

/// U16 Settings (language part). Timezone/notifications arrive later.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final settings = SettingsScope.of(context);
    final options = <(Locale?, String)>[
      (null, l10n.languageSystem),
      (const Locale('ru'), l10n.languageRu),
      (const Locale('kk'), l10n.languageKk),
      (const Locale('en'), l10n.languageEn),
    ];
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: AppTheme.spacing),
      children: [
        _SectionHeader(l10n.settingsLanguage),
        RadioGroup<Locale?>(
          groupValue: settings.locale,
          onChanged: settings.setLocale,
          child: Column(
            children: [
              for (final (locale, label) in options)
                RadioListTile<Locale?>(value: locale, title: Text(label)),
            ],
          ),
        ),
        const Divider(),
        _SectionHeader(l10n.settingsReminders),
        SwitchListTile(
          key: const Key('reminders-toggle'),
          value: settings.reminders,
          onChanged: (on) => _setReminders(context, on),
          title: Text(l10n.settingsRemindersTitle),
          subtitle: Text(l10n.settingsRemindersHint),
        ),
        const Divider(),
        _SectionHeader(l10n.settingsSafety),
        SwitchListTile(
          key: const Key('safety-question-toggle'),
          value: settings.safetyQuestion,
          onChanged: settings.setSafetyQuestion,
          title: Text(l10n.settingsSafetyQuestion),
          subtitle: Text(l10n.settingsSafetyQuestionHint),
        ),
        if (SessionScope.maybeOf(context)?.database != null) ...[
          const Divider(),
          if (SessionScope.maybeOf(context)!.cloudEnabled)
            ListTile(
              key: const Key('open-account'),
              leading: const Icon(Icons.cloud_outlined),
              title: Text(l10n.accountTitle),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const AccountScreen()),
              ),
            ),
          ListTile(
            key: const Key('open-privacy'),
            leading: const Icon(Icons.lock_outline),
            title: Text(l10n.privacyTitle),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const PrivacyScreen()),
            ),
          ),
          ListTile(
            key: const Key('open-restrictions'),
            leading: const Icon(Icons.schedule),
            title: Text(l10n.restrictionsTitle),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const RestrictionsScreen(),
              ),
            ),
          ),
        ],
        const Divider(),
        _SectionHeader(l10n.settingsAbout),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppTheme.spacing * 2),
          child: Text(l10n.settingsAboutBody),
        ),
      ],
    );
  }
}

/// Opt-in asks the OS for permission first; a refusal keeps reminders off.
Future<void> _setReminders(BuildContext context, bool on) async {
  final l10n = AppLocalizations.of(context);
  final settings = SettingsScope.of(context);
  final session = SessionScope.maybeOf(context);
  if (on) {
    final granted =
        await session?.reminderPlatform.requestPermission() ?? false;
    if (!granted) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(l10n.remindersPermissionDenied)),
        );
      }
      return;
    }
  }
  settings.setReminders(on);
  session?.changed();
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppTheme.spacing * 2,
        AppTheme.spacing * 2,
        AppTheme.spacing * 2,
        AppTheme.spacing,
      ),
      child: Semantics(
        header: true,
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      ),
    );
  }
}
