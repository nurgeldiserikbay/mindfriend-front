import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/safety/safety_resources.dart';

String _bundled() => File(bundledSafetyResourcesAsset).readAsStringSync();

void main() {
  test('CR-06 bundled package matches its pinned hash; tampering rejected', () {
    final pkg = SafetyResourcePackage.parse(
      _bundled(),
      expectedSha256: bundledSafetyResourcesSha256,
    );
    expect(pkg.resources, isNotEmpty);
    expect(
      () => SafetyResourcePackage.parse(
        _bundled().replaceFirst('"112"', '"113"'),
        expectedSha256: bundledSafetyResourcesSha256,
      ),
      throwsA(isA<IntegrityError>()),
    );
  });

  test('every bundled entry is pending: nothing is approved yet (doc 55)', () {
    final pkg = SafetyResourcePackage.parse(_bundled());
    expect(
      pkg.resources.every((r) => r.review == ResourceReview.pending),
      isTrue,
    );
    expect(pkg.resources.map((r) => r.contact).whereType<String>().toSet(), {
      '112',
      '111',
    }, reason: 'only numbers listed in doc 55 may appear');
  });

  test('CR-05 public build hides pending; dev shows them', () {
    final pkg = SafetyResourcePackage.parse(_bundled());
    expect(pkg.forCountry('KZ', 'ru', publicBuild: true), isEmpty);
    final dev = pkg.forCountry('KZ', 'ru', publicBuild: false);
    expect(dev.first.id, 'kz-112', reason: 'emergency first');
    expect(dev.map((r) => r.id).toSet(), {'kz-112', 'kz-111', 'kz-helplines'});
  });

  test('CR-03 unsupported country → nothing', () {
    final pkg = SafetyResourcePackage.parse(_bundled());
    expect(pkg.forCountry('DE', 'en', publicBuild: false), isEmpty);
  });

  test('labels follow the UI locale, falling back to RU', () {
    final pkg = SafetyResourcePackage('x', [
      SafetyResource.fromJson(_row('ru', 'Метка')),
      SafetyResource.fromJson(_row('en', 'Label')),
    ]);
    expect(
      pkg.forCountry('KZ', 'en', publicBuild: false).single.label,
      'Label',
    );
    expect(
      pkg.forCountry('KZ', 'kk', publicBuild: false).single.label,
      'Метка',
    );
  });

  test(
    'approved entries show in public builds; retired never; expiry flag',
    () {
      final approved = SafetyResource.fromJson(
        _row('ru', 'A', review: 'approved', expiresAt: 10),
      );
      final retired = SafetyResource.fromJson(
        _row('ru', 'R', id: 'r', review: 'retired'),
      );
      final pkg = SafetyResourcePackage('x', [approved, retired]);
      final shown = pkg.forCountry('KZ', 'ru', publicBuild: true);
      expect(shown.single.label, 'A');
      expect(shown.single.expired(11), isTrue);
      expect(shown.single.expired(9), isFalse);
    },
  );

  test('a phone entry without a contact is rejected', () {
    expect(
      () => SafetyResource.fromJson(_row('ru', 'x', contact: null)),
      throwsFormatException,
    );
  });
}

Map<String, dynamic> _row(
  String locale,
  String label, {
  String id = 'kz-x',
  String review = 'pending',
  int? expiresAt,
  String? contact = '000',
}) => {
  'country': 'KZ',
  'id': id,
  'kind': 'helpline',
  'locale': locale,
  'label': label,
  'contact': contact,
  'hours': null,
  'source_url': 'synthetic',
  'expires_at': expiresAt,
  'review_status': review,
};
