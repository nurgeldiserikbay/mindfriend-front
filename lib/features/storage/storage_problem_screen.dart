import 'package:material_ui/material_ui.dart';

import '../../app/session.dart';
import '../../l10n/app_localizations.dart';
import '../../widgets/empty_state.dart';
import '../support/support_screen.dart';

/// L04/L05 recovery states. Never offers silent reset; support stays reachable.
class StorageProblemScreen extends StatelessWidget {
  const StorageProblemScreen({super.key, required this.session});

  final AppSession session;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final (title, body) = switch (session.status) {
      SessionStatus.keyUnavailable => (
        l10n.storageKeyUnavailableTitle,
        l10n.storageKeyUnavailableBody,
      ),
      SessionStatus.databaseMissing => (
        l10n.storageMissingTitle,
        l10n.storageMissingBody,
      ),
      _ => (l10n.storageMigrationFailedTitle, l10n.storageMigrationFailedBody),
    };
    return Scaffold(
      appBar: AppBar(actions: const [SupportButton()]),
      body: EmptyState(
        title: title,
        body: body,
        action: session.status == SessionStatus.databaseMissing
            ? FilledButton(
                onPressed: session.startOver,
                child: Text(l10n.storageStartNew),
              )
            : OutlinedButton(
                onPressed: session.start,
                child: Text(l10n.storageRetry),
              ),
      ),
    );
  }
}
