import 'dart:convert';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../data/workspace/key_store.dart';

/// Refresh credential of one account workspace. Kept in the OS keystore
/// next to the database key, never in the database, settings or logs.
/// The access token lives in memory only.
class CloudCredentials {
  const CloudCredentials({
    required this.accountId,
    required this.sessionId,
    required this.refreshToken,
    required this.absoluteExpiresAt,
  });

  final String accountId;
  final String sessionId;
  final String refreshToken;
  final DateTime absoluteExpiresAt;

  Map<String, Object?> toJson() => {
    'accountId': accountId,
    'sessionId': sessionId,
    'refreshToken': refreshToken,
    'absoluteExpiresAt': absoluteExpiresAt.toIso8601String(),
  };

  static CloudCredentials fromJson(Map<String, Object?> j) => CloudCredentials(
    accountId: j['accountId']! as String,
    sessionId: j['sessionId']! as String,
    refreshToken: j['refreshToken']! as String,
    absoluteExpiresAt: DateTime.parse(j['absoluteExpiresAt']! as String),
  );
}

class CredentialStore {
  CredentialStore(this._keys);

  final KeyStore _keys;

  static String _id(String workspaceId) => '$workspaceId.cloud';
  static const _deviceId = 'device';

  Future<CloudCredentials?> read(String workspaceId) async {
    final raw = await _keys.read(_id(workspaceId));
    if (raw == null) return null;
    try {
      return CloudCredentials.fromJson(
        (jsonDecode(utf8.decode(raw)) as Map).cast<String, Object?>(),
      );
    } catch (_) {
      // Unreadable credential: treat as signed out, never crash local use.
      return null;
    }
  }

  Future<void> write(String workspaceId, CloudCredentials c) => _keys.write(
    _id(workspaceId),
    Uint8List.fromList(utf8.encode(jsonEncode(c.toJson()))),
  );

  Future<void> delete(String workspaceId) => _keys.delete(_id(workspaceId));

  /// Random per-install device id sent with sessions (doc 27). Not derived
  /// from hardware identifiers.
  Future<String> deviceId() async {
    final raw = await _keys.read(_deviceId);
    if (raw != null) return utf8.decode(raw);
    final id = const Uuid().v4();
    await _keys.write(_deviceId, Uint8List.fromList(utf8.encode(id)));
    return id;
  }
}
