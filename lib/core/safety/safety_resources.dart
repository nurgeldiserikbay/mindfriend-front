import 'dart:convert';

import 'package:crypto/crypto.dart';

/// SHA-256 of the bundled package. Integrity pin until signed packages
/// arrive with S5-02 (CR-06); a changed file is rejected.
const bundledSafetyResourcesAsset = 'assets/safety/resources-0.1.0.json';
const bundledSafetyResourcesSha256 =
    '8206014b6bf5b2289a7704c82b4a7468c94966a32189c86f003bea7d562fa2de';

enum ResourceKind { emergency, helpline, text, web, guidance }

enum ResourceReview { pending, approved, retired }

class SafetyResource {
  const SafetyResource({
    required this.country,
    required this.id,
    required this.kind,
    required this.locale,
    required this.label,
    required this.contact,
    required this.hours,
    required this.sourceUrl,
    required this.expiresAt,
    required this.review,
  });

  factory SafetyResource.fromJson(Map<String, dynamic> j) {
    final kind = ResourceKind.values.byName(j['kind'] as String);
    final contact = j['contact'] as String?;
    if (kind != ResourceKind.guidance && (contact == null || contact.isEmpty)) {
      throw const FormatException('contact required unless guidance');
    }
    final country = j['country'] as String;
    if (country.length != 2) throw const FormatException('country');
    return SafetyResource(
      country: country,
      id: j['id'] as String,
      kind: kind,
      locale: j['locale'] as String,
      label: j['label'] as String,
      contact: contact,
      hours: j['hours'] as String?,
      sourceUrl: j['source_url'] as String,
      expiresAt: j['expires_at'] as int?,
      review: ResourceReview.values.byName(j['review_status'] as String),
    );
  }

  final String country;
  final String id;
  final ResourceKind kind;
  final String locale;
  final String label;
  final String? contact;
  final String? hours;
  final String sourceUrl;
  final int? expiresAt;
  final ResourceReview review;

  bool expired(int nowMillis) => expiresAt != null && expiresAt! <= nowMillis;
}

class IntegrityError implements Exception {
  const IntegrityError();
}

/// Offline crisis resources (doc 55). Country is chosen explicitly; nothing
/// is shown for a country without entries; public builds show approved only.
class SafetyResourcePackage {
  const SafetyResourcePackage(this.version, this.resources);

  static SafetyResourcePackage parse(String text, {String? expectedSha256}) {
    if (expectedSha256 != null &&
        sha256.convert(utf8.encode(text)).toString() != expectedSha256) {
      throw const IntegrityError();
    }
    final json = jsonDecode(text) as Map<String, dynamic>;
    return SafetyResourcePackage(json['package_version'] as String, [
      for (final r in (json['resources'] as List).cast<Map<String, dynamic>>())
        SafetyResource.fromJson(r),
    ]);
  }

  static const empty = SafetyResourcePackage('none', []);

  final String version;
  final List<SafetyResource> resources;

  /// Entries for [country] (ISO alpha-2) in [locale], falling back to RU
  /// labels per entry. Retired entries never show; pending only outside
  /// public builds (CR-05). Emergency first.
  List<SafetyResource> forCountry(
    String country,
    String locale, {
    required bool publicBuild,
  }) {
    final visible = resources.where(
      (r) =>
          r.country == country &&
          r.review != ResourceReview.retired &&
          (!publicBuild || r.review == ResourceReview.approved),
    );
    final groups = <String, List<SafetyResource>>{};
    for (final r in visible) {
      (groups[r.id] ??= []).add(r);
    }
    SafetyResource pick(List<SafetyResource> g) =>
        g.where((r) => r.locale == locale).firstOrNull ??
        g.where((r) => r.locale == 'ru').firstOrNull ??
        g.first;
    final byId = {for (final e in groups.entries) e.key: pick(e.value)};
    final list = byId.values.toList()
      ..sort((a, b) => a.kind.index.compareTo(b.kind.index));
    return list;
  }
}
