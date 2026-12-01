import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../widgets/empty_state.dart';

/// U09 Progress. Missing data is never shown as zero (BR-18).
class ProgressScreen extends StatelessWidget {
  const ProgressScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return EmptyState(
      title: l10n.progressNoDataTitle,
      body: l10n.progressNoDataBody,
    );
  }
}
