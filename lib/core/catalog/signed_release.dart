import 'dart:convert';

import 'package:crypto/crypto.dart' as hashing;
import 'package:cryptography/cryptography.dart';

/// Signed catalog release from the admin service (ADR-14, SEC07; admin
/// S5-02a, back S5-02b). Format `mindfriend.catalog/1`.
class CatalogRevocation {
  const CatalogRevocation({
    required this.programId,
    required this.locale,
    required this.version,
    required this.contentHash,
    required this.revokedAt,
  });

  final String programId;
  final String locale;
  final int version;
  final String contentHash;
  final DateTime revokedAt;
}

/// C56/C60: one card's text inside a signed package (admin CardBody).
class CatalogCardBody {
  const CatalogCardBody({
    required this.id,
    required this.number,
    required this.stage,
    required this.methodId,
    required this.title,
    required this.instruction,
    required this.completionArtifact,
    required this.durationMin,
    required this.durationMax,
    required this.sourceIds,
  });

  final String id;
  final int number;
  final String stage;
  final String methodId;
  final String title;
  final String instruction;
  final String completionArtifact;
  final int durationMin;
  final int durationMax;
  final List<String> sourceIds;
}

/// A10/doc 55: one safety resource row inside a signed release.
class CatalogSafetyEntry {
  const CatalogSafetyEntry({
    required this.country,
    required this.id,
    required this.kind,
    required this.locale,
    required this.label,
    required this.contact,
    required this.hours,
    required this.sourceUrl,
    required this.verifiedAt,
    required this.expiresAt,
    required this.reviewStatus,
  });

  final String country;
  final String id;
  final String kind;
  final String locale;
  final String label;
  final String? contact;
  final String? hours;
  final String sourceUrl;
  final String? verifiedAt;
  final String? expiresAt;
  final String reviewStatus;
}

/// The published safety directory under the release signature. Not
/// installed yet: the bundled package stays the source until production
/// keys are pinned (doc 55, INF07).
class CatalogSafetyDirectory {
  const CatalogSafetyDirectory({
    required this.revision,
    required this.contentHash,
    required this.publishedAt,
    required this.entries,
  });

  final int revision;
  final String contentHash;
  final DateTime publishedAt;
  final List<CatalogSafetyEntry> entries;
}

class CatalogPackageRef {
  const CatalogPackageRef({
    required this.programId,
    required this.locale,
    required this.version,
    required this.contentHash,
    required this.approvalExpiresAt,
    this.cards,
  });

  final String programId;
  final String locale;
  final int version;
  final String contentHash;
  final DateTime approvalExpiresAt;

  /// Card texts under the release signature; null for packages made before
  /// card bodies (C56). Not installed yet: remote content waits for pinned
  /// production keys (INF07).
  final List<CatalogCardBody>? cards;
}

class CatalogRelease {
  const CatalogRelease({
    required this.sequence,
    required this.issuedAt,
    required this.expiresAt,
    required this.keyId,
    required this.packages,
    required this.revocations,
    this.revokedKeyIds = const [],
    this.safetyDirectory,
  });

  final int sequence;
  final DateTime issuedAt;
  final DateTime expiresAt;
  final String keyId;
  final List<CatalogPackageRef> packages;
  final List<CatalogRevocation> revocations;

  /// INF07/ADR-30: content keys revoked for good. The app records them and
  /// refuses any later release signed with one of them.
  final List<String> revokedKeyIds;

  /// A10: absent before the first published directory.
  final CatalogSafetyDirectory? safetyDirectory;
}

class ReleaseRejected implements Exception {
  const ReleaseRejected(this.code);
  final String code;
  @override
  String toString() => 'ReleaseRejected($code)';
}

/// Same canonical form as the services: object keys sorted, no whitespace.
String canonicalJson(Object? v) {
  if (v is Map) {
    final keys = v.keys.cast<String>().toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${canonicalJson(v[k])}').join(',')}}';
  }
  if (v is List) return '[${v.map(canonicalJson).join(',')}]';
  return jsonEncode(v);
}

final _id = RegExp(r'^[A-Z0-9_-]{1,32}$');
final _hash = RegExp(r'^[0-9a-f]{64}$');
final _keyId = RegExp(r'^[a-z0-9-]{1,64}$');
final _sig = RegExp(r'^[A-Za-z0-9_-]{86}$');
final _method = RegExp(r'^M[0-9]{2}$');
final _source = RegExp(r'^E[0-9]{2}$');
const _stages = {'selection', 'practice', 'consolidation', 'maintenance'};

/// Plain text as the admin service signs it: no markup, no control
/// characters other than a line break, no outer whitespace.
bool _plain(String v, int max) =>
    v.isNotEmpty &&
    v.length <= max &&
    v == v.trim() &&
    !v.runes.any(
      (c) => (c < 0x20 && c != 0x0a) || c == 0x7f || c == 0x3c || c == 0x3e,
    );
const _locales = {'ru', 'kk', 'en'};
const _kinds = {'emergency', 'helpline', 'text', 'web', 'guidance'};
const _reviews = {'pending', 'approved', 'retired'};
final _country = RegExp(r'^[A-Z]{2}$');
final _entryId = RegExp(r'^[a-z0-9-]{1,64}$');
final _date = RegExp(r'^\d{4}-\d{2}-\d{2}$');

bool _https(Object? v) {
  if (v is! String || v.length > 500) return false;
  final u = Uri.tryParse(v);
  return u != null &&
      u.scheme == 'https' &&
      u.host.isNotEmpty &&
      u.userInfo.isEmpty;
}

/// DER prefix of an Ed25519 SubjectPublicKeyInfo; the raw key follows.
const _spkiPrefix = [
  0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00, //
];

List<int> ed25519KeyFromSpki(String base64Spki) {
  final der = base64Decode(base64Spki);
  if (der.length != 44) throw const ReleaseRejected('bad_key');
  for (var i = 0; i < _spkiPrefix.length; i++) {
    if (der[i] != _spkiPrefix[i]) throw const ReleaseRejected('bad_key');
  }
  return der.sublist(12);
}

/// Verifies against pinned keys before reading anything from the body, then
/// requires canonical bytes and the expected shape (doc 33 SEC07).
class CatalogVerifier {
  CatalogVerifier(Map<String, String> pinnedSpki)
    : _keys = {
        for (final e in pinnedSpki.entries) e.key: ed25519KeyFromSpki(e.value),
      };

  final Map<String, List<int>> _keys;
  final _algorithm = Ed25519();

  Future<CatalogRelease> verify(Object? envelope) async {
    if (envelope is! Map ||
        envelope.length != 3 ||
        envelope['body'] is! String ||
        envelope['signature'] is! String ||
        envelope['keyId'] is! String) {
      throw const ReleaseRejected('malformed_release');
    }
    final body = envelope['body'] as String;
    final signature = envelope['signature'] as String;
    final keyId = envelope['keyId'] as String;
    if (!_sig.hasMatch(signature) || !_keyId.hasMatch(keyId)) {
      throw const ReleaseRejected('malformed_release');
    }
    final key = _keys[keyId];
    if (key == null) throw const ReleaseRejected('unknown_key');
    final ok = await _algorithm.verify(
      utf8.encode(body),
      signature: Signature(
        base64Url.decode(base64Url.normalize(signature)),
        publicKey: SimplePublicKey(key, type: KeyPairType.ed25519),
      ),
    );
    if (!ok) throw const ReleaseRejected('bad_signature');
    final Object? doc;
    try {
      doc = jsonDecode(body);
    } on FormatException {
      throw const ReleaseRejected('malformed_body');
    }
    if (canonicalJson(doc) != body)
      throw const ReleaseRejected('not_canonical');
    return _parse(doc, keyId);
  }

  /// A10: strict doc 55 rows; the hash must match the canonical entries.
  CatalogSafetyDirectory _directory(Map<String, Object?> d) {
    const dirKeys = {'revision', 'contentHash', 'publishedAt', 'entries'};
    const entryKeys = {
      'country', 'id', 'kind', 'locale', 'label', 'contact', 'hours', //
      'sourceUrl', 'verifiedAt', 'expiresAt', 'reviewStatus',
    };
    Never bad() => throw const ReleaseRejected('malformed_body');
    if (d.length != dirKeys.length || !d.keys.every(dirKeys.contains)) bad();
    final revision = d['revision'];
    final hash = d['contentHash'];
    final published = d['publishedAt'];
    final raw = d['entries'];
    if (revision is! int ||
        revision < 1 ||
        hash is! String ||
        !_hash.hasMatch(hash) ||
        published is! String ||
        raw is! List<Object?> ||
        raw.length > 500) {
      bad();
    }
    final publishedAt = DateTime.tryParse(published) ?? bad();
    final digest = hashing.sha256
        .convert(utf8.encode(canonicalJson(raw)))
        .toString();
    if (digest != hash) bad();
    String? opt(Object? v, bool Function(String) ok) => v == null
        ? null
        : v is String && ok(v)
        ? v
        : bad();
    final seen = <String>{};
    final entries = <CatalogSafetyEntry>[];
    for (final e in raw) {
      if (e is! Map<String, Object?> ||
          e.length != entryKeys.length ||
          !e.keys.every(entryKeys.contains)) {
        bad();
      }
      final kind = e['kind'];
      final review = e['reviewStatus'];
      final country = e['country'];
      final id = e['id'];
      final locale = e['locale'];
      final label = e['label'];
      if (kind is! String ||
          !_kinds.contains(kind) ||
          review is! String ||
          !_reviews.contains(review) ||
          country is! String ||
          !_country.hasMatch(country) ||
          id is! String ||
          !_entryId.hasMatch(id) ||
          locale is! String ||
          !_locales.contains(locale) ||
          label is! String ||
          !_plain(label, 200) ||
          !_https(e['sourceUrl'])) {
        bad();
      }
      final contact = opt(e['contact'], (v) => v.isNotEmpty && v.length <= 500);
      final hours = opt(e['hours'], (v) => _plain(v, 200));
      final verified = opt(e['verifiedAt'], _date.hasMatch);
      final expires = opt(e['expiresAt'], _date.hasMatch);
      if ((kind == 'guidance') != (contact == null) ||
          (kind == 'web' && !_https(contact)) ||
          (review == 'approved' &&
              (verified == null ||
                  expires == null ||
                  expires.compareTo(verified) <= 0)) ||
          !seen.add('$country|$id|$locale')) {
        bad();
      }
      entries.add(
        CatalogSafetyEntry(
          country: country,
          id: id,
          kind: kind,
          locale: locale,
          label: label,
          contact: contact,
          hours: hours,
          sourceUrl: e['sourceUrl'] as String,
          verifiedAt: verified,
          expiresAt: expires,
          reviewStatus: review,
        ),
      );
    }
    return CatalogSafetyDirectory(
      revision: revision,
      contentHash: hash,
      publishedAt: publishedAt,
      entries: List.unmodifiable(entries),
    );
  }

  CatalogRelease _parse(Object? doc, String keyId) {
    T need<T>(Map<String, Object?> m, String k) {
      final v = m[k];
      if (v is! T) throw const ReleaseRejected('malformed_body');
      return v;
    }

    DateTime time(Map<String, Object?> m, String k) =>
        DateTime.tryParse(need<String>(m, k)) ??
        (throw const ReleaseRejected('malformed_body'));
    String match(Map<String, Object?> m, String k, RegExp re) {
      final v = need<String>(m, k);
      if (!re.hasMatch(v)) throw const ReleaseRejected('malformed_body');
      return v;
    }

    String locale(Map<String, Object?> m) {
      final v = need<String>(m, 'locale');
      if (!_locales.contains(v)) throw const ReleaseRejected('malformed_body');
      return v;
    }

    String plain(Map<String, Object?> m, String k, int max) {
      final v = need<String>(m, k);
      if (!_plain(v, max)) throw const ReleaseRejected('malformed_body');
      return v;
    }

    int range(Map<String, Object?> m, String k, int lo, int hi) {
      final v = need<int>(m, k);
      if (v < lo || v > hi) throw const ReleaseRejected('malformed_body');
      return v;
    }

    const cardKeys = {
      'id', 'number', 'stage', 'methodId', 'title', 'instruction', //
      'completionArtifact', 'durationMin', 'durationMax', 'sourceIds',
    };
    // Bodies, when present, are exactly the listed cards in order.
    List<CatalogCardBody> cardsOf(Map<String, Object?> p) {
      final ids = need<List<Object?>>(p, 'cardIds');
      final raw = need<List<Object?>>(p, 'cards');
      if (raw.length != ids.length) {
        throw const ReleaseRejected('malformed_body');
      }
      final numbers = <int>{};
      final out = <CatalogCardBody>[];
      for (var i = 0; i < raw.length; i++) {
        final c = raw[i];
        if (c is! Map<String, Object?> ||
            c.length != cardKeys.length ||
            !c.keys.every(cardKeys.contains)) {
          throw const ReleaseRejected('malformed_body');
        }
        final stage = need<String>(c, 'stage');
        final sources = [
          for (final s in need<List<Object?>>(c, 'sourceIds'))
            if (s is String && _source.hasMatch(s))
              s
            else
              throw const ReleaseRejected('malformed_body'),
        ];
        final body = CatalogCardBody(
          id: match(c, 'id', _id),
          number: range(c, 'number', 1, 100),
          stage: _stages.contains(stage)
              ? stage
              : throw const ReleaseRejected('malformed_body'),
          methodId: match(c, 'methodId', _method),
          title: plain(c, 'title', 200),
          instruction: plain(c, 'instruction', 2000),
          completionArtifact: plain(c, 'completionArtifact', 200),
          durationMin: range(c, 'durationMin', 1, 120),
          durationMax: range(c, 'durationMax', 1, 120),
          sourceIds: List.unmodifiable(sources),
        );
        if (body.id != ids[i] ||
            body.durationMax < body.durationMin ||
            !numbers.add(body.number) ||
            sources.length > 20 ||
            sources.toSet().length != sources.length) {
          throw const ReleaseRejected('malformed_body');
        }
        out.add(body);
      }
      return List.unmodifiable(out);
    }

    if (doc is! Map<String, Object?> ||
        need<String>(doc, 'format') != 'mindfriend.catalog/1') {
      throw const ReleaseRejected('malformed_body');
    }
    if (need<String>(doc, 'keyId') != keyId) {
      throw const ReleaseRejected('key_mismatch');
    }
    final sequence = need<int>(doc, 'sequence');
    final issuedAt = time(doc, 'issuedAt');
    final expiresAt = time(doc, 'expiresAt');
    if (sequence < 1 || !expiresAt.isAfter(issuedAt)) {
      throw const ReleaseRejected('malformed_body');
    }
    final revokedKeyIds = <String>[];
    if (doc.containsKey('revokedKeyIds')) {
      final raw = need<List<Object?>>(doc, 'revokedKeyIds');
      if (raw.isEmpty || raw.length > 100) {
        throw const ReleaseRejected('malformed_body');
      }
      for (final k in raw) {
        if (k is! String || !_keyId.hasMatch(k)) {
          throw const ReleaseRejected('malformed_body');
        }
        revokedKeyIds.add(k);
      }
      if (revokedKeyIds.contains(keyId)) {
        throw const ReleaseRejected('revoked_key');
      }
    }
    CatalogSafetyDirectory? directory;
    if (doc.containsKey('safetyDirectory')) {
      directory = _directory(
        need<Map<String, Object?>>(doc, 'safetyDirectory'),
      );
    }
    return CatalogRelease(
      safetyDirectory: directory,
      revokedKeyIds: List.unmodifiable(revokedKeyIds),
      sequence: sequence,
      issuedAt: issuedAt,
      expiresAt: expiresAt,
      keyId: keyId,
      packages: [
        for (final p in need<List<Object?>>(doc, 'packages'))
          if (p is Map<String, Object?>)
            CatalogPackageRef(
              programId: match(p, 'programId', _id),
              locale: locale(p),
              version: need<int>(p, 'version'),
              contentHash: match(p, 'contentHash', _hash),
              approvalExpiresAt: time(p, 'approvalExpiresAt'),
              cards: p.containsKey('cards') ? cardsOf(p) : null,
            )
          else
            throw const ReleaseRejected('malformed_body'),
      ],
      revocations: [
        for (final r in need<List<Object?>>(doc, 'revocations'))
          if (r is Map<String, Object?>)
            CatalogRevocation(
              programId: match(r, 'programId', _id),
              locale: locale(r),
              version: need<int>(r, 'version'),
              contentHash: match(r, 'contentHash', _hash),
              revokedAt: time(r, 'revokedAt'),
            )
          else
            throw const ReleaseRejected('malformed_body'),
      ],
    );
  }
}

/// Pinned content signing keys (SPKI, base64) by key id: the active key and
/// the `next` one, so a compromised key can be revoked by a release signed
/// with the other (INF07, ADR-30; runbook in mindfriend-admin
/// api/docs/inf07-content-keys.md). Empty until the owner runs the key
/// ceremony: no release verifies, so remote catalog updates stay off in
/// every build.
const Map<String, String> pinnedContentKeys = {};
