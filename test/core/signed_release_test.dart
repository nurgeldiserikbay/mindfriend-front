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

  test('no keys are pinned in any build until key custody exists', () {
    expect(pinnedContentKeys, isEmpty);
  });
}
