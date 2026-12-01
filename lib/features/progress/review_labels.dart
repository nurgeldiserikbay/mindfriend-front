import '../../core/engine/weekly_review.dart';
import '../../l10n/app_localizations.dart';

String measureQuestion(AppLocalizations l10n, String measure) =>
    switch (measure) {
      'perceived_burden' => l10n.measurePerceivedBurden,
      'wellbeing_change' => l10n.measureWellbeingChange,
      'perceived_control' => l10n.measurePerceivedControl,
      'perceived_difficulty' => l10n.measurePerceivedDifficulty,
      'perceived_fatigue' => l10n.measurePerceivedFatigue,
      'perceived_rest' => l10n.measurePerceivedRest,
      'perceived_tension' => l10n.measurePerceivedTension,
      _ => measure,
    };

String proposalText(AppLocalizations l10n, ProposalPatch p) =>
    switch (p.action) {
      ProposalAction.keep => l10n.proposalKeep,
      ProposalAction.reduceCap => l10n.proposalReduceCap(p.newCap ?? 0),
      ProposalAction.pause => l10n.proposalPause,
      ProposalAction.advanceStage => l10n.proposalAdvance,
    };

String reasonText(AppLocalizations l10n, ReasonCode r) => switch (r) {
  ReasonCode.safetyHold => l10n.reasonSafetyHold,
  ReasonCode.highBurden => l10n.reasonHighBurden,
  ReasonCode.worseWellbeing => l10n.reasonWorseWellbeing,
  ReasonCode.userEasier => l10n.reasonUserEasier,
  ReasonCode.unknownInput => l10n.reasonUnknownInput,
  ReasonCode.lowCoverage => l10n.reasonLowCoverage,
  ReasonCode.userRepeat => l10n.reasonUserRepeat,
  ReasonCode.stageReady => l10n.reasonStageReady,
  ReasonCode.keep => l10n.reasonKeep,
};
