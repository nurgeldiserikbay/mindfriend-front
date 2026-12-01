import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// NFR07: no missing keys in RU/KK/EN; no empty strings.
void main() {
  Map<String, dynamic> load(String code) =>
      jsonDecode(File('lib/l10n/app_$code.arb').readAsStringSync())
          as Map<String, dynamic>;

  Set<String> messageKeys(Map<String, dynamic> arb) =>
      arb.keys.where((k) => !k.startsWith('@')).toSet();

  test('all locales define the same message keys', () {
    final ru = messageKeys(load('ru'));
    for (final code in ['kk', 'en']) {
      expect(messageKeys(load(code)), ru, reason: code);
    }
  });

  test('no empty messages', () {
    for (final code in ['ru', 'kk', 'en']) {
      final arb = load(code);
      for (final key in messageKeys(arb)) {
        expect((arb[key] as String).trim(), isNotEmpty, reason: '$code:$key');
      }
    }
  });
}
