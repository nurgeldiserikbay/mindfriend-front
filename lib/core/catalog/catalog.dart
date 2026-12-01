import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Program stages (doc 21): selection 1–3, practice 4–7, consolidation 8–10,
/// maintenance 11–12. Advancing requires explicit acceptance (doc 23).
enum Stage {
  selection,
  practice,
  consolidation,
  maintenance;

  Stage? get next =>
      index + 1 < Stage.values.length ? Stage.values[index + 1] : null;
}

enum ReviewStatus { draft, approved, retired }

class CardDef {
  const CardDef({
    required this.id,
    required this.number,
    required this.stage,
    required this.methodId,
    required this.title,
    required this.instruction,
    required this.completionArtifact,
    required this.durationMin,
    required this.durationMax,
    required this.reviewStatus,
  });

  factory CardDef.fromJson(Map<String, dynamic> json) => CardDef(
    id: json['id'] as String,
    number: json['number'] as int,
    stage: Stage.values.byName(json['stage'] as String),
    methodId: json['method_id'] as String,
    title: json['title'] as String,
    instruction: json['instruction'] as String,
    completionArtifact: json['completion_artifact'] as String,
    durationMin: json['duration_min'] as int,
    durationMax: json['duration_max'] as int,
    reviewStatus: ReviewStatus.values.byName(json['review_status'] as String),
  );

  final String id;
  final int number;
  final Stage stage;
  final String methodId;
  final String title;
  final String instruction;
  final String completionArtifact;
  final int durationMin;
  final int durationMax;
  final ReviewStatus reviewStatus;
}

class ProgramDef {
  const ProgramDef({
    required this.id,
    required this.title,
    required this.goal,
    required this.metrics,
    required this.observationMetric,
    required this.checkInMeasure,
    required this.stopConditions,
    required this.cards,
  });

  factory ProgramDef.fromJson(Map<String, dynamic> json) {
    final cards = [
      for (final c
          in (json['cards'] as List<dynamic>).cast<Map<String, dynamic>>())
        CardDef.fromJson(c),
    ]..sort((a, b) => a.number.compareTo(b.number));
    return ProgramDef(
      id: json['id'] as String,
      title: json['title'] as String,
      goal: json['goal'] as String,
      metrics: json['metrics'] as String,
      observationMetric: json['observation_metric'] as String?,
      checkInMeasure: json['check_in_measure'] as String,
      stopConditions: json['stop_conditions'] as String,
      cards: List.unmodifiable(cards),
    );
  }

  final String id;
  final String title;
  final String goal;
  final String metrics;
  final String? observationMetric;
  final String checkInMeasure;
  final String stopConditions;
  final List<CardDef> cards;

  List<CardDef> cardsIn(Stage stage) =>
      cards.where((c) => c.stage == stage).toList();

  CardDef? card(String id) {
    for (final c in cards) {
      if (c.id == id) return c;
    }
    return null;
  }
}

/// An immutable, versioned content package (ADR-07). Hash is sha256 of the
/// exact bytes; signature verification arrives with signed distribution (S5).
class ContentPackage {
  ContentPackage._({
    required this.version,
    required this.locale,
    required this.hash,
    required this.programs,
  });

  factory ContentPackage.parse(String text) {
    final json = jsonDecode(text) as Map<String, dynamic>;
    return ContentPackage._(
      version: json['version'] as String,
      locale: json['locale'] as String,
      hash: sha256.convert(utf8.encode(text)).toString(),
      programs: List.unmodifiable([
        for (final p
            in (json['programs'] as List<dynamic>).cast<Map<String, dynamic>>())
          ProgramDef.fromJson(p),
      ]),
    );
  }

  final String version;
  final String locale;
  final String hash;
  final List<ProgramDef> programs;

  ProgramDef? program(String id) {
    for (final p in programs) {
      if (p.id == id) return p;
    }
    return null;
  }
}
