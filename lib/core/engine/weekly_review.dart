import '../catalog/catalog.dart';

enum Burden { low, medium, high, unknown }

enum Wellbeing { worse, same, better, unknown }

/// Doc 54 §3 mapping (ADR-23, proposed): latest value in the review window.
Burden burdenFrom(int? perceivedBurden) => switch (perceivedBurden) {
  null => Burden.unknown,
  3 || 4 => Burden.high,
  2 => Burden.medium,
  0 || 1 => Burden.low,
  _ => throw RangeError.range(perceivedBurden, 0, 4, 'perceived_burden'),
};

Wellbeing wellbeingFrom(int? wellbeingChange) => switch (wellbeingChange) {
  null => Wellbeing.unknown,
  0 || 1 => Wellbeing.worse,
  2 => Wellbeing.same,
  3 || 4 => Wellbeing.better,
  _ => throw RangeError.range(wellbeingChange, 0, 4, 'wellbeing_change'),
};

/// Reason codes from doc 44. Never a diagnostic interpretation.
enum ReasonCode {
  safetyHold,
  highBurden,
  worseWellbeing,
  userEasier,
  unknownInput,
  lowCoverage,
  userRepeat,
  stageReady,
  keep,
}

enum ProposalAction { keep, reduceCap, pause, advanceStage }

/// Exact patch shown to the user before acceptance (U10).
class ProposalPatch {
  const ProposalPatch(this.action, {this.newCap, this.toStage});

  final ProposalAction action;
  final int? newCap;
  final Stage? toStage;

  Map<String, Object?> toJson() => {
    'action': action.name,
    'new_cap': ?newCap,
    'to_stage': ?toStage?.name,
  };

  factory ProposalPatch.fromJson(Map<String, dynamic> json) => ProposalPatch(
    ProposalAction.values.byName(json['action'] as String),
    newCap: json['new_cap'] as int?,
    toStage: json['to_stage'] == null
        ? null
        : Stage.values.byName(json['to_stage'] as String),
  );
}

class ReviewInput {
  const ReviewInput({
    required this.safetyHold,
    required this.burden,
    required this.wellbeing,
    required this.userPrefersEasier,
    required this.taskCap,
    required this.stage,
    required this.stageComplete,
    required this.coverageAdequate,
  });

  final bool safetyHold;
  final Burden burden;
  final Wellbeing wellbeing;
  final bool userPrefersEasier;
  final int taskCap;
  final Stage stage;
  final bool stageComplete;

  /// At least one check-in or ended task in the window.
  final bool coverageAdequate;
}

class ReviewDecision {
  const ReviewDecision(this.reasons, this.patch);

  final List<ReasonCode> reasons;
  final ProposalPatch patch;
}

ProposalPatch _reduceOrPause(int cap) => cap > 1
    ? ProposalPatch(ProposalAction.reduceCap, newCap: cap - 1)
    : const ProposalPatch(ProposalAction.pause);

/// Doc 44 Weekly review priority: (danger handled by hold) > hold > high
/// burden or worse wellbeing > explicit easier > unknown/low coverage >
/// stage ready / keep. Never proposes an increase.
ReviewDecision decideReview(ReviewInput input) {
  if (input.safetyHold) {
    return const ReviewDecision([
      ReasonCode.safetyHold,
    ], ProposalPatch(ProposalAction.keep));
  }
  final reasons = <ReasonCode>[
    if (input.burden == Burden.high) ReasonCode.highBurden,
    if (input.wellbeing == Wellbeing.worse) ReasonCode.worseWellbeing,
  ];
  if (reasons.isNotEmpty)
    return ReviewDecision(reasons, _reduceOrPause(input.taskCap));
  if (input.userPrefersEasier) {
    return ReviewDecision([
      ReasonCode.userEasier,
    ], _reduceOrPause(input.taskCap));
  }
  if (!input.coverageAdequate) {
    return const ReviewDecision([
      ReasonCode.lowCoverage,
    ], ProposalPatch(ProposalAction.keep));
  }
  if (input.burden == Burden.unknown || input.wellbeing == Wellbeing.unknown) {
    return const ReviewDecision([
      ReasonCode.unknownInput,
    ], ProposalPatch(ProposalAction.keep));
  }
  final next = input.stage.next;
  if (input.stageComplete && next != null) {
    return ReviewDecision([
      ReasonCode.stageReady,
    ], ProposalPatch(ProposalAction.advanceStage, toStage: next));
  }
  return const ReviewDecision([
    ReasonCode.keep,
  ], ProposalPatch(ProposalAction.keep));
}
