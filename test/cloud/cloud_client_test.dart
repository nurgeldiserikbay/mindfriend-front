import 'package:flutter_test/flutter_test.dart';
import 'package:mindfriend/cloud/cloud_api.dart';
import 'package:mindfriend/cloud/cloud_auth.dart';
import 'package:mindfriend/cloud/cloud_config.dart';
import 'package:mindfriend/cloud/credentials.dart';
import 'package:mindfriend/data/workspace/key_store.dart';

import 'fake_cloud.dart';

const ws = 'ws-1';

void main() {
  group('CloudConfig', () {
    test('off without an address and for anything but https', () {
      expect(CloudConfig.parse('', publicBuild: false).enabled, isFalse);
      expect(
        CloudConfig.parse('ftp://x.test', publicBuild: false).enabled,
        isFalse,
      );
      expect(
        CloudConfig.parse(
          'http://api.example.test',
          publicBuild: false,
        ).enabled,
        isFalse,
      );
      expect(
        CloudConfig.parse(
          'https://api.example.test?x=1',
          publicBuild: false,
        ).enabled,
        isFalse,
      );
    });

    test('plain http only for a local dev server, never in public builds', () {
      expect(
        CloudConfig.parse('http://localhost:3000', publicBuild: false).enabled,
        isTrue,
      );
      expect(
        CloudConfig.parse('http://10.0.2.2:3000', publicBuild: true).enabled,
        isFalse,
      );
    });

    test('resolves paths under a base path', () {
      final c = CloudConfig.parse(
        'https://api.example.test/mf/',
        publicBuild: true,
      );
      expect(
        c.resolve('/v1/sync').toString(),
        'https://api.example.test/mf/v1/sync',
      );
    });
  });

  group('CloudApi', () {
    test(
      'maps the error envelope to code and status, no body echoed',
      () async {
        final cloud = FakeCloud({
          'POST /v1/x': (_) => error(409, 'stale_revision'),
        });
        await expectLater(
          cloud.api.send('POST', '/v1/x', body: {'a': 1}),
          throwsA(
            isA<CloudError>()
                .having((e) => e.status, 'status', 409)
                .having((e) => e.code, 'code', 'stale_revision')
                .having(
                  (e) => e.toString(),
                  'text',
                  'CloudError(409, stale_revision)',
                ),
          ),
        );
      },
    );

    test('reads Retry-After on throttling', () async {
      final cloud = FakeCloud({
        'GET /v1/x': (_) => json(
          429,
          {
            'error': {'code': 'throttled'},
          },
          headers: {'retry-after': '30'},
        ),
      });
      await expectLater(
        cloud.api.send('GET', '/v1/x'),
        throwsA(
          isA<CloudError>().having(
            (e) => e.retryAfter,
            'retryAfter',
            const Duration(seconds: 30),
          ),
        ),
      );
    });

    test('disabled config never sends', () async {
      final api = CloudApi(CloudConfig.disabled);
      await expectLater(
        api.send('GET', '/v1/x'),
        throwsA(
          isA<CloudError>().having((e) => e.code, 'code', 'cloud_disabled'),
        ),
      );
    });
  });

  group('CloudAuth', () {
    test(
      'existing account signs in; new account needs explicit terms',
      () async {
        var known = true;
        final cloud = FakeCloud({
          'POST /v1/auth/challenges': (_) => json(200, {
            'data': {'challengeId': 'c-1'},
          }),
          'POST /v1/auth/verify': (_) => known
              ? json(201, tokens())
              : json(202, {
                  'data': {
                    'enrollmentCredential': 'e' * 40,
                    'expiresAt': '2026-12-01T06:00:00Z',
                    'termsVersion': 'terms-1',
                  },
                }),
          'POST /v1/auth/enroll': (_) => json(200, tokens()),
        });
        final auth = CloudAuth(
          cloud.api,
          clock: () => DateTime.utc(2026, 12, 1),
        );
        final id = await auth.requestCode(
          email: ' person@example.test ',
          deviceId: 'd',
          idempotencyKey: 'k1',
        );
        expect(id, 'c-1');
        final challenge = cloud.to('/v1/auth/challenges').single;
        expect(challenge.body, {
          'email': 'person@example.test',
          'deviceId': 'd',
        });
        expect(challenge.headers['Idempotency-Key'], 'k1');

        final ok = await auth.verify(
          challengeId: id,
          code: '123456',
          deviceId: 'd',
          idempotencyKey: 'k2',
        );
        expect(ok, isA<SignedIn>());
        expect(cloud.to('/v1/auth/verify').single.body, {
          'challengeId': 'c-1',
          'code': '123456',
          'deviceId': 'd',
          'termsVersion': 'terms-1',
          'adultConfirmed': true,
        });

        known = false;
        final pending = await auth.verify(
          challengeId: id,
          code: '123456',
          deviceId: 'd',
          idempotencyKey: 'k3',
        );
        expect(pending, isA<TermsRequired>());
        final grant = await auth.acceptTerms(
          terms: pending as TermsRequired,
          deviceId: 'd',
          idempotencyKey: 'k4',
        );
        expect(grant.credentials.accountId, endsWith('a001'));
        expect(cloud.to('/v1/auth/enroll').single.body!['accepted'], true);
      },
    );
  });

  group('CloudSession', () {
    late InMemoryKeyStore keys;
    late CredentialStore store;
    var now = DateTime.utc(2026, 12, 1, 12);

    setUp(() async {
      keys = InMemoryKeyStore();
      store = CredentialStore(keys);
      now = DateTime.utc(2026, 12, 1, 12);
      await store.write(
        ws,
        CloudCredentials(
          accountId: 'a',
          sessionId: 's',
          refreshToken: 'refresh-0',
          absoluteExpiresAt: DateTime.utc(2027),
        ),
      );
    });

    CloudSession session(FakeCloud cloud) => CloudSession(
      api: cloud.api,
      store: store,
      workspaceId: ws,
      deviceId: 'd',
      clock: () => now,
    );

    test(
      'AUTH-06 concurrent callers share one refresh; rotation persisted',
      () async {
        final cloud = FakeCloud({
          'POST /v1/auth/refresh': (_) =>
              json(200, tokens(refresh: 'refresh-1', access: 'access-1')),
        });
        final s = session(cloud);
        final tokensOut = await Future.wait([s.accessToken(), s.accessToken()]);
        expect(tokensOut, ['access-1', 'access-1']);
        expect(cloud.to('/v1/auth/refresh'), hasLength(1));
        expect(cloud.to('/v1/auth/refresh').single.body, {
          'refreshToken': 'refresh-0',
          'deviceId': 'd',
        });
        expect((await store.read(ws))!.refreshToken, 'refresh-1');
        // Still valid: no new refresh.
        await s.accessToken();
        expect(cloud.to('/v1/auth/refresh'), hasLength(1));
        // Near expiry: refreshes with the rotated token.
        now = now.add(const Duration(minutes: 9, seconds: 45));
        await s.accessToken();
        expect(
          cloud.to('/v1/auth/refresh').last.body!['refreshToken'],
          'refresh-1',
        );
      },
    );

    test('rejected refresh signs out and removes the credential', () async {
      final cloud = FakeCloud({
        'POST /v1/auth/refresh': (_) => error(401, 'invalid_or_expired'),
      });
      final s = session(cloud);
      await expectLater(s.accessToken(), throwsA(isA<CloudError>()));
      expect(s.signedOut, isTrue);
      expect(await store.read(ws), isNull);
    });

    test('transient refresh failure keeps the credential and retries with the same key', () async {
      var n = 0;
      final cloud = FakeCloud({
        'POST /v1/auth/refresh': (_) =>
            ++n == 1 ? error(503, 'unavailable') : json(200, tokens()),
      });
      final s = session(cloud);
      expect(await s.accessToken(), 'access-1');
      final keysUsed = cloud
          .to('/v1/auth/refresh')
          .map((c) => c.headers['Idempotency-Key'])
          .toSet();
      expect(keysUsed, hasLength(1));
    });

    test(
      '401 on a call refreshes once and repeats it with the same key',
      () async {
        var first = true;
        final cloud = FakeCloud({
          'POST /v1/auth/refresh': (_) => json(200, tokens()),
          'POST /v1/thing': (c) {
            if (first) {
              first = false;
              return error(401, 'unauthenticated');
            }
            return json(200, {
              'data': {'ok': true},
            });
          },
        });
        final s = session(cloud);
        final r = await s.send('POST', '/v1/thing', idempotencyKey: 'op-1');
        expect(r.map['ok'], true);
        final things = cloud.to('/v1/thing').toList();
        expect(things, hasLength(2));
        expect(things.map((c) => c.headers['Idempotency-Key']).toSet(), {
          'op-1',
        });
        expect(
          things.every((c) => c.headers['Authorization'] == 'Bearer access-1'),
          isTrue,
        );
      },
    );

    test(
      'AUTH-11 sign-out offline still removes the local credential',
      () async {
        final cloud = FakeCloud({
          'POST /v1/auth/refresh': (_) => json(200, tokens()),
          'POST /v1/auth/logout': (_) => error(503, 'unavailable'),
        });
        final s = session(cloud);
        await s.signOut();
        expect(s.signedOut, isTrue);
        expect(await store.read(ws), isNull);
        await expectLater(s.accessToken(), throwsA(isA<CloudError>()));
      },
    );
  });

  test('device id is random and stable per install', () async {
    final store = CredentialStore(InMemoryKeyStore());
    final a = await store.deviceId();
    expect(a, matches(RegExp(r'^[0-9a-f-]{36}$')));
    expect(await store.deviceId(), a);
  });

  test('C65 step-up keeps the session and its tokens', () async {
    final cloud = FakeCloud({
      'POST /v1/auth/step-up/challenge': (_) => json(200, {
        'data': {
          'challengeId': '00000000-0000-4000-8000-0000000000c9',
          'expiresAt': '2026-12-01T05:10:00Z',
        },
      }),
      'POST /v1/auth/step-up/verify': (_) => json(200, {
        'data': {'recentAuthAt': '2026-12-01T05:00:00Z'},
      }),
    });
    final store = CredentialStore(InMemoryKeyStore());
    final first = TokenGrant.parse(
      tokens()['data']! as Map<String, Object?>,
      DateTime.utc(2026, 12, 1, 5),
    );
    await store.write('ws', first.credentials);
    final session = CloudSession(
      api: cloud.api,
      store: store,
      workspaceId: 'ws',
      deviceId: '00000000-0000-4000-8000-0000000000d1',
      clock: () => DateTime.utc(2026, 12, 1, 5),
      initial: first,
    );
    final id = await session.requestStepUp(idempotencyKey: 'k1');
    expect(id, '00000000-0000-4000-8000-0000000000c9');
    await session.confirmStepUp(
      challengeId: id,
      code: ' 123456 ',
      idempotencyKey: 'k2',
    );
    final verify = cloud.to('/v1/auth/step-up/verify').single;
    expect(verify.body, {'challengeId': id, 'code': '123456'});
    expect(verify.headers['authorization'], 'Bearer ${first.accessToken}');
    expect(cloud.to('/v1/auth/logout'), isEmpty);
    expect(
      (await store.read('ws'))!.refreshToken,
      first.credentials.refreshToken,
    );
    expect(await session.accessToken(), first.accessToken);
  });
}
