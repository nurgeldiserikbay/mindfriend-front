import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/core/catalog/signed_release.dart';

import 'catalog_signing.dart';

void main() {
  late TestSigner signer;
  late CatalogVerifier verifier;

  setUpAll(() async {
    signer = await TestSigner.create();
    verifier = CatalogVerifier({'k-1': signer.spki});
  });

  Matcher rejected(String code) =>
      throwsA(isA<ReleaseRejected>().having((e) => e.code, 'code', code));

  test('accepts a canonical release signed by a pinned key', () async {
    final r = await verifier.verify(
      await signer.sign(
        releaseDoc(
          3,
          revocations: [
            {
              'programId': 'P02',
              'locale': 'ru',
              'version': 1,
              'contentHash': 'a' * 64,
              'revokedAt': '2025-12-01T10:00:00.000Z',
            },
          ],
        ),
      ),
    );
    expect(r.sequence, 3);
    expect(r.revocations.single.programId, 'P02');
  });

  test('canonical JSON matches the services (sorted keys, no spaces)', () {
    expect(
      canonicalJson({
        'b': [1, 'x', null],
        'a': {'d': true, 'c': 'é\n'},
      }),
      '{"a":{"c":"é\\n","d":true},"b":[1,"x",null]}',
    );
  });

  test('SEC07 tampered body, other key, unknown key id are refused', () async {
    final good = await signer.sign(releaseDoc(1));
    final tampered = {
      ...good,
      'body': (good['body']! as String).replaceFirst(
        '"sequence":1',
        '"sequence":9',
      ),
    };
    await expectLater(verifier.verify(tampered), rejected('bad_signature'));
    final other = await TestSigner.create();
    await expectLater(
      verifier.verify(await other.sign(releaseDoc(1))),
      rejected('bad_signature'),
    );
    await expectLater(
      verifier.verify(
        await signer.sign(releaseDoc(1, keyId: 'k-9'), keyId: 'k-9'),
      ),
      rejected('unknown_key'),
    );
  });

  test(
    'non-canonical body, key id mismatch and bad shapes are refused',
    () async {
      final doc = releaseDoc(1);
      await expectLater(
        verifier.verify(await signer.sign(doc, body: '{ "format": 1 }')),
        rejected('not_canonical'),
      );
      await expectLater(
        verifier.verify(await signer.sign(releaseDoc(1, keyId: 'k-2'))),
        rejected('key_mismatch'),
      );
      await expectLater(
        verifier.verify(await signer.sign({...doc, 'sequence': 0})),
        rejected('malformed_body'),
      );
      await expectLater(
        verifier.verify({'body': 'x'}),
        rejected('malformed_release'),
      );
    },
  );

  group('C60 card bodies in a signed package', () {
    Map<String, Object?> card(
      String id,
      int number, [
      Map<String, Object?> over = const {},
    ]) => {
      'id': id,
      'number': number,
      'stage': 'selection',
      'methodId': 'M01',
      'title': 'Синтетическая карточка $id',
      'instruction': 'Тестовая инструкция.\nВторая строка.',
      'completionArtifact': 'Одна запись',
      'durationMin': 2,
      'durationMax': 10,
      'sourceIds': ['E01'],
      ...over,
    };
    Map<String, Object?> withCards(List<Object?>? cards) => {
      ...releaseDoc(1),
      'packages': [
        {
          'programId': 'P01',
          'locale': 'ru',
          'version': 1,
          'draftId': '00000000-0000-4000-8000-000000000001',
          'contentHash': 'a' * 64,
          'manifestHash': 'b' * 64,
          'title': 'Синтетическая программа',
          'cardIds': ['C01', 'C02'],
          'cards': ?cards,
          'publishedAt': '2025-12-01T12:00:00.000Z',
          'approvalExpiresAt': '2026-06-01T12:00:00.000Z',
        },
      ],
    };

    test('bodies are read and validated; older packages have none', () async {
      final r = await verifier.verify(
        await signer.sign(withCards([card('C01', 1), card('C02', 2)])),
      );
      final cards = r.packages.single.cards!;
      expect(cards.map((c) => c.id), ['C01', 'C02']);
      expect(cards.first.instruction, 'Тестовая инструкция.\nВторая строка.');
      expect(cards.first.sourceIds, ['E01']);
      final old = await verifier.verify(await signer.sign(withCards(null)));
      expect(old.packages.single.cards, isNull);
    });

    for (final (name, cards) in [
      ('ids differ', [card('C01', 1), card('C03', 2)]),
      ('missing body', [card('C01', 1)]),
      ('duplicate number', [card('C01', 1), card('C02', 1)]),
      (
        'markup',
        [
          card('C01', 1, {'title': '<b>x</b>'}),
          card('C02', 2),
        ],
      ),
      (
        'outer whitespace',
        [
          card('C01', 1, {'title': ' x'}),
          card('C02', 2),
        ],
      ),
      (
        'bad range',
        [
          card('C01', 1, {'durationMin': 9, 'durationMax': 3}),
          card('C02', 2),
        ],
      ),
      (
        'unknown stage',
        [
          card('C01', 1, {'stage': 'other'}),
          card('C02', 2),
        ],
      ),
      (
        'unknown field',
        [
          card('C01', 1, {'extra': 1}),
          card('C02', 2),
        ],
      ),
    ]) {
      test('$name is refused', () async {
        await expectLater(
          verifier.verify(await signer.sign(withCards(cards))),
          rejected('malformed_body'),
        );
      });
    }
  });

  test(
    'INF07 revokedKeyIds: read when present, own key or bad lists refused',
    () async {
      final r = await verifier.verify(
        await signer.sign(releaseDoc(2, revokedKeyIds: ['old-1'])),
      );
      expect(r.revokedKeyIds, ['old-1']);
      expect(
        (await verifier.verify(await signer.sign(releaseDoc(2)))).revokedKeyIds,
        isEmpty,
      );
      expect(
        verifier.verify(
          await signer.sign(releaseDoc(2, revokedKeyIds: ['k-1'])),
        ),
        rejected('revoked_key'),
      );
      for (final bad in [
        <String>[],
        ['Bad Id'],
      ]) {
        expect(
          verifier.verify(await signer.sign(releaseDoc(2, revokedKeyIds: bad))),
          rejected('malformed_body'),
        );
      }
    },
  );

  group('A10 safety directory in a signed release', () {
    Map<String, Object?> row([Map<String, Object?> over = const {}]) => {
      'country': 'KZ',
      'id': 'test-1',
      'kind': 'emergency',
      'locale': 'ru',
      'label': 'Тестовая запись',
      'contact': '000',
      'hours': null,
      'sourceUrl': 'https://example.test',
      'verifiedAt': null,
      'expiresAt': null,
      'reviewStatus': 'pending',
      ...over,
    };
    Map<String, Object?> dir(List<Object?> entries, {String? hash}) => {
      'revision': 2,
      'contentHash':
          hash ??
          sha256.convert(utf8.encode(canonicalJson(entries))).toString(),
      'publishedAt': '2025-12-01T10:00:00.000Z',
      'entries': entries,
    };
    Future<Map<String, Object?>> release(Map<String, Object?> d) =>
        signer.sign({...releaseDoc(4), 'safetyDirectory': d});

    test('rows are read and the hash is checked', () async {
      final r = await verifier.verify(await release(dir([row()])));
      expect(r.safetyDirectory!.revision, 2);
      expect(r.safetyDirectory!.entries.single.contact, '000');
      expect(
        (await verifier.verify(await signer.sign(releaseDoc(4))))
            .safetyDirectory,
        isNull,
      );
    });

    final bad = <String, Map<String, Object?> Function()>{
      'hash mismatch': () => dir([row()], hash: 'f' * 64),
      'guidance with contact': () => dir([
        row({'kind': 'guidance'}),
      ]),
      'approved without dates': () => dir([
        row({'reviewStatus': 'approved'}),
      ]),
      'http source': () => dir([
        row({'sourceUrl': 'http://example.test'}),
      ]),
      'duplicate row': () => dir([row(), row()]),
      'unknown field': () => dir([
        row({'extra': 1}),
      ]),
      'markup in label': () => dir([
        row({'label': '<b>x</b>'}),
      ]),
    };
    for (final MapEntry(:key, :value) in bad.entries) {
      test('$key is refused', () async {
        expect(
          verifier.verify(await release(value())),
          rejected('malformed_body'),
        );
      });
    }
  });

  test('no keys are pinned in any build until key custody exists', () {
    expect(pinnedContentKeys, isEmpty);
  });
}
