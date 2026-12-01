import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Stores per-workspace database keys in the OS keystore (doc 28: key in OS
/// keystore, no plaintext fallback, excluded from cloud backup).
abstract interface class KeyStore {
  Future<Uint8List?> read(String workspaceId);
  Future<void> write(String workspaceId, Uint8List key);
  Future<void> delete(String workspaceId);
}

Uint8List generateDatabaseKey([Random? random]) {
  final rng = random ?? Random.secure();
  return Uint8List.fromList(List<int>.generate(32, (_) => rng.nextInt(256)));
}

class SecureKeyStore implements KeyStore {
  SecureKeyStore([FlutterSecureStorage? storage])
    : _storage =
          storage ??
          const FlutterSecureStorage(
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.first_unlock_this_device,
            ),
          );

  final FlutterSecureStorage _storage;

  static String _name(String id) => 'mf.workspace.$id.dbkey';

  @override
  Future<Uint8List?> read(String workspaceId) async {
    final value = await _storage.read(key: _name(workspaceId));
    return value == null ? null : base64Decode(value);
  }

  @override
  Future<void> write(String workspaceId, Uint8List key) =>
      _storage.write(key: _name(workspaceId), value: base64Encode(key));

  @override
  Future<void> delete(String workspaceId) =>
      _storage.delete(key: _name(workspaceId));
}

/// Test double; also documents the contract.
class InMemoryKeyStore implements KeyStore {
  final Map<String, Uint8List> keys = {};

  @override
  Future<Uint8List?> read(String workspaceId) async => keys[workspaceId];

  @override
  Future<void> write(String workspaceId, Uint8List key) async =>
      keys[workspaceId] = key;

  @override
  Future<void> delete(String workspaceId) async => keys.remove(workspaceId);
}
