import '../../core/catalog/catalog.dart';
import '../../core/engine/scheduler.dart';
import '../../l10n/app_localizations.dart';

String stageLabel(AppLocalizations l10n, Stage stage) => switch (stage) {
  Stage.selection => l10n.stageSelection,
  Stage.practice => l10n.stagePractice,
  Stage.consolidation => l10n.stageConsolidation,
  Stage.maintenance => l10n.stageMaintenance,
};

String stateLabel(AppLocalizations l10n, EnrollmentState state) =>
    switch (state) {
      EnrollmentState.baseline => l10n.stateBaseline,
      EnrollmentState.maintenance => l10n.stateMaintenance,
      EnrollmentState.paused => l10n.statePaused,
      _ => l10n.stateActive,
    };

String taskStatusLabel(AppLocalizations l10n, String status) =>
    switch (status) {
      'in_progress' => l10n.taskStatusInProgress,
      'done' => l10n.taskStatusDone,
      'skipped' => l10n.taskStatusSkipped,
      'cancelled' => l10n.taskStatusCancelled,
      _ => l10n.taskStatusPlanned,
    };
