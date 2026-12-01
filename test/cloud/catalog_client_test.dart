import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mindfriend/cloud/catalog_client.dart';
import 'package:mindfriend/core/catalog/signed_release.dart';

import '../app/session_harness.dart';
import '../core/catalog_signing.dart';
import 'fake_cloud.dart';

void main() {
  test('content keys: dev keys only outside public builds', () {
    const raw = '{"dev-1":"AAAA"}';
    expect(contentKeys(publicBuild: true, raw: raw), isEmpty);
    expect(contentKeys(publicBuild: false, raw: raw), {'dev-1': 'AAAA'});
    expect(contentKeys(publicBuild: false, raw: 'not json'), isEmpty);
    expect(contentKeys(publicBuild: false, raw: ''), isEmpty);
  });

  group('fetch', () {
    late TestSigner signer;
    late Map<String, Object?> envelope;
    late FakeCloud cloud;

    setUp(() async {
      signer = await TestSigner.create();
      envelope = await signer.sign(
        releaseDoc(3, issuedAt: DateTime.now().toUtc()),
      );
      cloud = FakeCloud({
        'GET /v1/catalog': (c) => c.headers['if-none-match'] == '"catalog-3"'
            ? json(304, null)
            : json(200, {'data': envelope}),
      });
    });

    CatalogClient client([String key = 'k-1']) =>
        CatalogClient(cloud.api, CatalogVerifier({key: signer.spki}));

    test(
      'verified on the device; unchanged and older releases ignored',
      () async {
        final r = await client().fetch(lastSequence: 2);
        expect(r!.sequence, 3);
        expect(cloud.calls.last.headers['if-none-match'], '"catalog-2"');
        expect(cloud.calls.last.headers['authorization'], isNull);
        expect(await client().fetch(lastSequence: 3), isNull, reason: '304');
        cloud.routes['GET /v1/catalog'] = (_) => json(200, {'data': envelope});
        expect(await client().fetch(lastSequence: 5), isNull, reason: 'older');
      },
    );

    test('unknown key or tampered body is rejected', () async {
      await expectLater(client('k-9').fetch(), throwsA(isA<ReleaseRejected>()));
      envelope = {...envelope, 'body': '${envelope['body']} '};
      await expectLater(client().fetch(), throwsA(isA<ReleaseRejected>()));
    });
  });

  testWidgets('a fetched revocation stops the program on this device', (
    tester,
  ) async {
    final signer = (await tester.runAsync(TestSigner.create))!;
    final cloud = FakeCloud({});
    final session = await pumpSessionApp(
      tester,
      locale: const Locale('en'),
      cloudApi: cloud.api,
      contentKeys: {'k-1': signer.spki},
    );
    final e = session.programs!.enroll(
      programId: 'P02',
      withBaseline: false,
      today: session.today,
      timezone: 'Asia/Almaty',
    );
    final hash =
        session.database!.db
                .select(
                  "SELECT hash FROM content_package WHERE program_id = 'P02'",
                )
                .first['hash']
            as String;
    final envelope = await tester.runAsync(
      () => signer.sign(
        releaseDoc(
          1,
          issuedAt: DateTime.now().toUtc(),
          revocations: [
            {
              'programId': 'P02',
              'locale': 'ru',
              'version': 1,
              'contentHash': hash,
              'revokedAt': DateTime.now().toUtc().toIso8601String(),
            },
          ],
        ),
      ),
    );
    cloud.routes['GET /v1/catalog'] = (_) => json(200, {'data': envelope});
    final applied = await tester.runAsync(session.refreshCatalog);
    expect(applied!.revokedPackages, 1);
    expect(session.programs!.contentUsable(e.id), isFalse);
    expect(session.catalogError, isNull);

    // Offline: nothing changes, local use continues.
    cloud.routes.remove('GET /v1/catalog');
    expect(await tester.runAsync(session.refreshCatalog), isNull);
    expect(session.catalogError, 'not_found');
  });
}
