import 'package:material_ui/material_ui.dart';

import '../../app/session.dart';
import '../../app/theme.dart';
import '../../data/safety_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../widgets/confirm_dialog.dart';

/// Shown wherever the hold matters (U11, U15, Today). Neutral wording, no
/// judgement, no requirement to declare being safe.
class HoldStatusCard extends StatelessWidget {
  const HoldStatusCard({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final session = SessionScope.maybeOf(context);
    return Card(
      key: const Key('hold-status'),
      color: theme.colorScheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacing * 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(l10n.holdTitle, style: theme.textTheme.titleMedium),
            ),
            const SizedBox(height: AppTheme.spacing),
            Text(l10n.holdBody),
            if (session != null) ...[
              const SizedBox(height: AppTheme.spacing),
              TextButton(
                key: const Key('hold-open-release'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SessionScope(
                      session: session,
                      child: const HoldReleaseScreen(),
                    ),
                  ),
                ),
                child: Text(l10n.holdReleaseOpen),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Dedicated release (doc 45, UX23): explanation, stay paused, stop, or
/// release with explicit confirmation. The program stays paused after
/// release; resume is separate. No declaration of safety is asked for.
class HoldReleaseScreen extends StatelessWidget {
  const HoldReleaseScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final session = SessionScope.maybeOf(context)!;
    final safety = session.safety!;
    final hold = safety.state;
    final enrollment = session.programs!.currentEnrollment();
    return Scaffold(
      appBar: AppBar(title: Text(l10n.holdReleaseTitle)),
      body: ListView(
        padding: const EdgeInsets.all(AppTheme.spacing * 2),
        children: [
          Text(hold.active ? l10n.holdReleaseBody : l10n.holdReleasedBody),
          const SizedBox(height: AppTheme.spacing * 3),
          if (hold.active) ...[
            FilledButton(
              key: const Key('hold-stay'),
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.holdStay),
            ),
            const SizedBox(height: AppTheme.spacing),
            if (enrollment != null)
              OutlinedButton(
                key: const Key('hold-stop-program'),
                onPressed: () async {
                  final ok = await confirmAction(
                    context,
                    title: l10n.stopProgram,
                    body: l10n.stopConfirmBody,
                  );
                  if (!ok) return;
                  session.programs!.stop(enrollment.id, today: session.today);
                  session.changed();
                },
                child: Text(l10n.stopProgram),
              ),
            const SizedBox(height: AppTheme.spacing),
            OutlinedButton(
              key: const Key('hold-release'),
              onPressed: () => _release(context, session, hold.epoch),
              child: Text(l10n.holdRelease),
            ),
          ] else
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.supportReturn),
            ),
        ],
      ),
    );
  }

  Future<void> _release(
    BuildContext context,
    AppSession session,
    int epoch,
  ) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await confirmAction(
      context,
      title: l10n.holdReleaseConfirmTitle,
      body: l10n.holdReleaseConfirmBody,
      confirmLabel: l10n.holdRelease,
    );
    if (!confirmed || !context.mounted) return;
    try {
      session.safety!.release(
        operationId: session.safety!.newOperationId(),
        confirmed: true,
        expectedEpoch: epoch,
      );
    } on ReleaseRejected {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(l10n.holdReleaseStale)));
    }
    session.holdChanged();
  }
}

/// True when the session has an active hold. Engine and screens read only
/// `safety_control` (HOLD-11).
bool holdActive(AppSession? session) => session?.safety?.state.active ?? false;
