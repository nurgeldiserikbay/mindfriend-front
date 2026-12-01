import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mindfriend/cloud/cloud_api.dart';
import 'package:mindfriend/cloud/cloud_config.dart';

class Call {
  Call(this.method, this.path, this.headers, this.body);
  final String method;
  final String path;
  final Map<String, String> headers;
  final Map<String, Object?>? body;
}

typedef Handler = http.Response Function(Call call);

http.Response json(int status, Object? body, {Map<String, String>? headers}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json', ...?headers},
    );

http.Response error(int status, String code) => json(status, {
  'error': {'code': code, 'message': 'x'},
});

/// In-memory stand-in for the user API (synthetic data only). Routes by
/// "METHOD /path"; records every call.
class FakeCloud {
  FakeCloud(this.routes);

  final Map<String, Handler> routes;
  final calls = <Call>[];

  late final CloudApi api = CloudApi(
    CloudConfig.parse(
      'https://cloud.example.test/',
      publicBuild: false,
      termsVersion: 'terms-1',
    ),
    client: MockClient((req) async {
      final body = req.body.isEmpty
          ? null
          : (jsonDecode(req.body) as Map).cast<String, Object?>();
      final call = Call(req.method, req.url.path, req.headers, body);
      calls.add(call);
      final h = routes['${req.method} ${req.url.path}'];
      if (h == null) return error(404, 'not_found');
      return h(call);
    }),
  );

  Iterable<Call> to(String path) => calls.where((c) => c.path == path);
}

/// Token body as the API returns it (doc 27).
Map<String, Object?> tokens({
  String account = '00000000-0000-4000-8000-00000000a001',
  String session = '00000000-0000-4000-8000-00000000b001',
  String refresh = 'refresh-1-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx',
  String access = 'access-1',
  int expiresIn = 600,
}) => {
  'data': {
    'accessToken': access,
    'refreshToken': refresh,
    'expiresIn': expiresIn,
    'sessionId': session,
    'idleExpiresAt': '2026-12-31T00:00:00Z',
    'absoluteExpiresAt': '2027-01-30T00:00:00Z',
    'accountId': account,
  },
};
