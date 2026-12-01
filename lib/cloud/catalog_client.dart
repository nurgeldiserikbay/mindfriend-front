import 'dart:convert';

import '../core/catalog/signed_release.dart';
import 'cloud_api.dart';

/// Content signing keys this build trusts: the pinned ones, plus
/// development keys from `--dart-define=MF_CONTENT_KEYS='{"id":"<SPKI>"}'`
/// in non-public builds only (key custody is an owner decision, INF07).
Map<String, String> contentKeys({
  required bool publicBuild,
  String raw = const String.fromEnvironment('MF_CONTENT_KEYS'),
}) {
  final keys = {...pinnedContentKeys};
  if (publicBuild || raw.isEmpty) return keys;
  final Object? parsed;
  try {
    parsed = jsonDecode(raw);
  } on FormatException {
    return keys;
  }
  if (parsed is Map) {
    for (final e in parsed.entries) {
      if (e.key is String && e.value is String) {
        keys[e.key as String] = e.value as String;
      }
    }
  }
  return keys;
}

/// Fetches the signed catalog (`GET /v1/catalog`, public, no account) and
/// verifies it on the device; the server is never trusted for integrity
/// (back S5-02b). Nothing about the user is sent.
class CatalogClient {
  CatalogClient(this._api, this._verifier);

  final CloudApi _api;
  final CatalogVerifier _verifier;

  /// Null when the server has nothing newer than [lastSequence].
  Future<CatalogRelease?> fetch({int? lastSequence}) async {
    final r = await _api.send(
      'GET',
      '/v1/catalog',
      headers: {
        if (lastSequence != null) 'If-None-Match': '"catalog-$lastSequence"',
      },
    );
    if (r.status == 304) return null;
    final release = await _verifier.verify(r.data);
    if (lastSequence != null && release.sequence <= lastSequence) return null;
    return release;
  }
}
