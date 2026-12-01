import 'package:material_ui/material_ui.dart';

import '../../app/app.dart';
import '../../app/settings_controller.dart';
import '../../app/theme.dart';
import '../../l10n/app_localizations.dart';

/// App-bar entry to U15. Opening support is NOT a danger signal (doc 54):
/// no hold, no telemetry (CR-07).
class SupportButton extends StatelessWidget {
  const SupportButton({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Semantics(
      hint: l10n.helpActionHint,
      child: TextButton.icon(
        onPressed: () => Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const SupportScreen())),
        icon: const Icon(Icons.support_outlined),
        label: Text(l10n.helpAction),
      ),
    );
  }
}

/// U15 Quick support. Works offline, without account, subscription or AI.
/// Verified contacts come from the bundled resource package (doc 55); until a
/// package with approved entries exists only generic guidance is shown and no
/// number is invented (CR-02, CR-03).
class SupportScreen extends StatelessWidget {
  const SupportScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final settings = SettingsScope.of(context);
    final theme = Theme.of(context);
    final country = settings.supportCountry;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.supportTitle)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppTheme.spacing * 2),
          children: [
            Card(
              color: theme.colorScheme.secondaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(AppTheme.spacing * 2),
                child: Text(
                  l10n.supportImmediateDanger,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.onSecondaryContainer,
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppTheme.spacing * 2),
            DropdownMenu<SupportCountry>(
              key: const Key('support-country'),
              label: Text(l10n.supportCountryLabel),
              initialSelection: country,
              expandedInsets: EdgeInsets.zero,
              onSelected: settings.setSupportCountry,
              dropdownMenuEntries: [
                DropdownMenuEntry(
                  value: SupportCountry.kz,
                  label: l10n.countryKz,
                ),
                DropdownMenuEntry(
                  value: SupportCountry.ru,
                  label: l10n.countryRu,
                ),
                DropdownMenuEntry(
                  value: SupportCountry.other,
                  label: l10n.countryOther,
                ),
              ],
            ),
            const SizedBox(height: AppTheme.spacing * 2),
            Text(
              country == null
                  ? l10n.supportChooseCountryHint
                  : l10n.supportNoVerifiedResources,
              style: theme.textTheme.bodyLarge,
            ),
            const SizedBox(height: AppTheme.spacing * 3),
            Text(l10n.supportNoMonitoring, style: theme.textTheme.bodyMedium),
            const SizedBox(height: AppTheme.spacing * 3),
            OutlinedButton(
              onPressed: () => Navigator.of(context).maybePop(),
              child: Text(l10n.supportReturn),
            ),
          ],
        ),
      ),
    );
  }
}
