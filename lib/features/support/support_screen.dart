import 'package:material_ui/material_ui.dart';

import 'package:url_launcher/url_launcher.dart';

import '../../app/app.dart';
import '../../app/session.dart';
import '../../app/settings_controller.dart';
import '../../app/theme.dart';
import '../../core/safety/safety_resources.dart';
import '../../data/safety_repository.dart';
import '../../l10n/app_localizations.dart';
import '../restrictions/restrictions_screen.dart';
import '../safety/hold_widgets.dart';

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
/// Contacts come only from the bundled resource package (doc 55). Without
/// entries for the chosen country, only generic guidance is shown and no
/// number is invented (CR-02, CR-03). Viewing is never a danger signal; only
/// the explicit "unsafe now" button is (SIG-A).
class SupportScreen extends StatelessWidget {
  const SupportScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final settings = SettingsScope.of(context);
    final session = SessionScope.maybeOf(context);
    final theme = Theme.of(context);
    final country = settings.supportCountry;
    final locale = Localizations.localeOf(context).languageCode;
    final resources = session == null || country == null
        ? const <SafetyResource>[]
        : session.resources.forCountry(
            country.name.toUpperCase(),
            locale,
            publicBuild: session.publicBuild,
          );
    final now = session?.now() ?? DateTime.now().millisecondsSinceEpoch;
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
            if (resources.isEmpty)
              Text(
                country == null
                    ? l10n.supportChooseCountryHint
                    : l10n.supportNoVerifiedResources,
                style: theme.textTheme.bodyLarge,
              )
            else
              for (final r in resources) _ResourceTile(resource: r, now: now),
            if (session?.safety != null) ...[
              const SizedBox(height: AppTheme.spacing * 3),
              _SignalSection(session: session!),
            ],
            // U15: the emergency off for restrictions is reachable from help.
            if (session?.restrictions?.anyAuthorized ?? false) ...[
              const SizedBox(height: AppTheme.spacing * 2),
              DisableAllButton(session: session!),
            ],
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

class _ResourceTile extends StatelessWidget {
  const _ResourceTile({required this.resource, required this.now});

  final SafetyResource resource;
  final int now;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final r = resource;
    final notes = [
      ?r.hours,
      if (r.review == ResourceReview.pending) l10n.resourceDraft,
      if (r.expired(now)) l10n.resourceMaybeOutdated,
    ];
    final contact = r.contact;
    return Card(
      child: ListTile(
        key: Key('resource-${r.id}'),
        leading: Icon(
          r.kind == ResourceKind.emergency
              ? Icons.emergency_outlined
              : r.kind == ResourceKind.guidance
              ? Icons.info_outline
              : Icons.phone_outlined,
        ),
        title: Text(contact == null ? r.label : '$contact · ${r.label}'),
        subtitle: notes.isEmpty ? null : Text(notes.join(' · ')),
        onTap: contact == null
            ? null
            : () => launchUrl(Uri(scheme: 'tel', path: contact)),
      ),
    );
  }
}

/// SIG-A and hold status (doc 54). Activation is immediate, without
/// questions; release is a separate dedicated screen (doc 45).
class _SignalSection extends StatelessWidget {
  const _SignalSection({required this.session});

  final AppSession session;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hold = session.safety!.state;
    if (hold.active) return const HoldStatusCard();
    return OutlinedButton(
      key: const Key('sig-a'),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.all(AppTheme.spacing * 2),
      ),
      onPressed: () {
        session.safety!.activate(
          operationId: session.safety!.newOperationId(),
          source: DangerSignal.sigA,
          today: session.today,
        );
        session.holdChanged();
      },
      child: Text(l10n.signalUnsafeNow, textAlign: TextAlign.center),
    );
  }
}
