@Tags(['e2e'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mindfriend/cloud/cloud_api.dart';
import 'package:mindfriend/cloud/cloud_auth.dart';
import 'package:mindfriend/cloud/cloud_config.dart';
import 'package:mindfriend/cloud/credentials.dart';
import 'package:mindfriend/data/workspace/key_store.dart';

/// Against a locally running mindfriend-back (development mailer). Skipped
/// unless MF_E2E_URL and MF_E2E_OUTBOX are set; see docs/s4-05-cloud-client.md.
final _url = Platform.environment['MF_E2E_URL'];
final _outbox = Platform.environment['MF_E2E_OUTBOX'];
final skip = _url == null || _outbox == null
    ? 'set MF_E2E_URL and MF_E2E_OUTBOX'
    : null;

String lastCode(String email) {
  final lines = File('$_outbox/otp.jsonl').readAsLinesSync().reversed;
  for (final l in lines) {
    final j = jsonDecode(l) as Map;
    if (j['email'] == email) return j['code'] as String;
  }
  throw StateError('no code');
}

late CloudApi api;
late CredentialStore store;

Future<CloudSession> signIn(String email) async {
  final auth = CloudAuth(api);
  final device = await store.deviceId();
  final challenge = await auth.requestCode(
    email: email,
    deviceId: device,
    idempotencyKey: CloudApi.newKey(),
  );
  final outcome = await auth.verify(
    challengeId: challenge,
    code: lastCode(email),
    deviceId: device,
    idempotencyKey: CloudApi.newKey(),
  );
  final grant = switch (outcome) {
    SignedIn(:final grant) => grant,
    TermsRequired() => await auth.acceptTerms(
      terms: outcome,
      deviceId: device,
      idempotencyKey: CloudApi.newKey(),
    ),
  };
  await store.write('ws', grant.credentials);
  return CloudSession(
    api: api,
    store: store,
    workspaceId: 'ws',
    deviceId: device,
    initial: grant,
  );
}

void main() {
  setUp(() {
    api = CloudApi(
      CloudConfig.parse(
        _url ?? '',
        publicBuild: false,
        termsVersion: 'terms-dev',
      ),
      client: http.Client(),
    );
    store = CredentialStore(InMemoryKeyStore());
  });

  test('sign-in, refresh rotation and sign-out against the real API', () async {
    final email = 'e2e-${DateTime.now().microsecondsSinceEpoch}@example.test';
    final s = await signIn(email);
    final first = (await store.read('ws'))!.refreshToken;
    final sessions = await s.send('GET', '/v1/me/sessions');
    expect(sessions.data, isA<List<Object?>>());
    // Force a refresh: a fresh session from stored credentials only.
    final again = CloudSession(
      api: api,
      store: store,
      workspaceId: 'ws',
      deviceId: s.deviceId,
    );
    await again.accessToken();
    expect((await store.read('ws'))!.refreshToken, isNot(first));
    await again.signOut();
    expect(await store.read('ws'), isNull);
    // The old refresh token is dead on the server (AUTH-08).
    await expectLater(
      api.send(
        'POST',
        '/v1/auth/refresh',
        body: {'refreshToken': first, 'deviceId': s.deviceId},
        idempotencyKey: CloudApi.newKey(),
      ),
      throwsA(isA<CloudError>().having((e) => e.status, 'status', 401)),
    );
  }, skip: skip);
}
