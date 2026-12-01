import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

class JournalDecryptError implements Exception {
  const JournalDecryptError();
}

/// AES-256-GCM for journal fields. Layout: format byte (1) | nonce (12) |
/// ciphertext with 16-byte tag. The associated data binds the ciphertext to
/// its row (id, kind, occurrence, key version) so rows cannot be swapped.
class JournalCipher {
  JournalCipher(Uint8List key, {Random? random})
    : _key = Uint8List.fromList(key),
      _random = random ?? Random.secure() {
    if (key.length != 32) throw ArgumentError('journal key must be 32 bytes');
  }

  static const _format = 1;
  static const _nonceLength = 12;
  static const _tagBits = 128;

  final Uint8List _key;
  final Random _random;

  Uint8List encrypt(Uint8List plaintext, Uint8List aad) {
    final nonce = Uint8List.fromList(
      List<int>.generate(_nonceLength, (_) => _random.nextInt(256)),
    );
    final body = _run(true, nonce, aad, plaintext);
    return Uint8List.fromList([_format, ...nonce, ...body]);
  }

  Uint8List decrypt(Uint8List data, Uint8List aad) {
    if (data.length < 1 + _nonceLength + _tagBits ~/ 8 || data[0] != _format) {
      throw const JournalDecryptError();
    }
    final nonce = Uint8List.sublistView(data, 1, 1 + _nonceLength);
    try {
      return _run(
        false,
        nonce,
        aad,
        Uint8List.sublistView(data, 1 + _nonceLength),
      );
    } on InvalidCipherTextException {
      throw const JournalDecryptError();
    } on ArgumentError {
      throw const JournalDecryptError();
    }
  }

  Uint8List _run(
    bool forEncryption,
    Uint8List nonce,
    Uint8List aad,
    Uint8List input,
  ) {
    final gcm = GCMBlockCipher(AESEngine())
      ..init(
        forEncryption,
        AEADParameters(KeyParameter(_key), _tagBits, nonce, aad),
      );
    return gcm.process(input);
  }
}
