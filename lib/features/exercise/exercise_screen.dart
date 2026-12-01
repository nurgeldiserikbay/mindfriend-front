import 'package:material_ui/material_ui.dart';

import '../../app/theme.dart';
import '../../core/catalog/catalog.dart';
import '../../data/program_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../widgets/draft_badge.dart';
import '../support/support_screen.dart';

/// U06 Exercise (read view). Start/done/skip/stop actions land with task
/// events in S2-02. No timer, no forced completion (doc 30).
class ExerciseScreen extends StatelessWidget {
  const ExerciseScreen({
    super.key,
    required this.card,
    required this.occurrence,
  });

  final CardDef card;
  final OccurrenceView occurrence;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(actions: const [SupportButton()]),
      body: ListView(
        padding: const EdgeInsets.all(AppTheme.spacing * 2),
        children: [
          Semantics(
            header: true,
            child: Text(card.title, style: theme.textTheme.headlineSmall),
          ),
          const SizedBox(height: AppTheme.spacing),
          Text(l10n.exerciseDuration(card.durationMin, card.durationMax)),
          const SizedBox(height: AppTheme.spacing),
          const DraftBadge(),
          const SizedBox(height: AppTheme.spacing * 3),
          Text(l10n.exerciseInstruction, style: theme.textTheme.titleSmall),
          const SizedBox(height: AppTheme.spacing / 2),
          Text(card.instruction, style: theme.textTheme.bodyLarge),
          const SizedBox(height: AppTheme.spacing * 2),
          Text(l10n.exerciseArtifact, style: theme.textTheme.titleSmall),
          const SizedBox(height: AppTheme.spacing / 2),
          Text(card.completionArtifact),
          const SizedBox(height: AppTheme.spacing * 3),
          Text(l10n.exerciseOptional),
        ],
      ),
    );
  }
}
