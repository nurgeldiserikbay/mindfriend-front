import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:mindfriend/core/catalog/signed_release.dart';

/// Test-only signer mirroring the admin service: canonical body, Ed25519.
class TestSigner {
  TestSigner._(this._pair, this.spki);

  final SimpleKeyPair _pair;
  final String spki;

  static Future<TestSigner> create() async {
    final pair = await Ed25519().newKeyPair();
    final pub = await pair.extractPublicKey();
    final der = [
      0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00, //
      ...pub.bytes,
    ];
    return TestSigner._(pair, base64Encode(der));
  }

  Future<Map<String, Object?>> sign(
    Map<String, Object?> doc, {
    String keyId = 'k-1',
    String? body,
  }) async {
    final text = body ?? canonicalJson(doc);
    final sig = await Ed25519().sign(utf8.encode(text), keyPair: _pair);
    return {
      'body': text,
      'signature': base64Url.encode(sig.bytes).replaceAll('=', ''),
      'keyId': keyId,
    };
  }
}

Map<String, Object?> releaseDoc(
  int sequence, {
  List<Map<String, Object?>> revocations = const [],
  DateTime? issuedAt,
  DateTime? expiresAt,
  String keyId = 'k-1',
  List<String>? revokedKeyIds,
}) {
  final now = issuedAt ?? DateTime.utc(2025, 12, 1, 12);
  return {
    'format': 'mindfriend.catalog/1',
    'sequence': sequence,
    'issuedAt': now.toIso8601String(),
    'expiresAt': (expiresAt ?? now.add(const Duration(days: 30)))
        .toIso8601String(),
    'keyId': keyId,
    'packages': <Object?>[],
    'revocations': revocations,
    'revokedKeyIds': ?revokedKeyIds,
  };
}
