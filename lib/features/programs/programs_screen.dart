import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../widgets/empty_state.dart';

/// U11 program management placeholder until the catalog lands (S2-01).
class ProgramsScreen extends StatelessWidget {
  const ProgramsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return EmptyState(
      title: l10n.programsEmptyTitle,
      body: l10n.programsEmptyBody,
    );
  }
}
