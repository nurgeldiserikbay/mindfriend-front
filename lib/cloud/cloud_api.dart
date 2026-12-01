import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'cloud_config.dart';

/// Failure from the cloud API. [code] is the contract error code (doc 27
/// Errors); [status] 0 means the request did not complete (offline, timeout).
class CloudError implements Exception {
  const CloudError(this.status, this.code, {this.retryAfter});

  final int status;
  final String code;
  final Duration? retryAfter;

  bool get isNetwork => status == 0;
  bool get isUnauthorized => status == 401;

  /// Worth retrying with the same idempotency key (doc 28: bounded backoff).
  bool get isTransient =>
      status == 0 || status == 429 || status == 503 || status >= 500;

  @override
  String toString() => 'CloudError($status, $code)';
}

class CloudResponse {
  const CloudResponse(this.status, this.data, this.headers, {this.bytes});

  final int status;
  final Object? data;
  final Map<String, String> headers;

  /// Raw body of a non-JSON success (the export archive).
  final List<int>? bytes;

  Map<String, Object?> get map => (data as Map).cast<String, Object?>();
}

/// Thin JSON client for `/v1`. Never logs bodies, tokens or e-mail (NFR08):
/// errors carry only status and code.
class CloudApi {
  CloudApi(
    this.config, {
    http.Client? client,
    this.timeout = const Duration(seconds: 20),
  }) : _client = client ?? http.Client();

  final CloudConfig config;
  final http.Client _client;
  final Duration timeout;

  static String newKey() => const Uuid().v4();

  Future<CloudResponse> send(
    String method,
    String path, {
    Object? body,
    String? idempotencyKey,
    String? accessToken,
    Map<String, String> headers = const {},
  }) async {
    if (!config.enabled) throw const CloudError(0, 'cloud_disabled');
    final request = http.Request(method, config.resolve(path))
      ..followRedirects = false
      ..headers.addAll({
        'Accept': 'application/json',
        if (body != null) 'Content-Type': 'application/json',
        'Idempotency-Key': ?idempotencyKey,
        if (accessToken != null) 'Authorization': 'Bearer $accessToken',
        ...headers,
      });
    if (body != null) request.body = jsonEncode(body);
    final http.Response res;
    try {
      res = await http.Response.fromStream(
        await _client.send(request).timeout(timeout),
      ).timeout(timeout);
    } on TimeoutException {
      throw const CloudError(0, 'timeout');
    } on http.ClientException {
      throw const CloudError(0, 'network');
    }
    if (res.statusCode == 304) {
      return CloudResponse(304, null, res.headers);
    }
    final binary =
        res.statusCode == 200 &&
        (res.headers['content-type'] ?? '').startsWith('application/zip');
    if (binary) {
      return CloudResponse(200, null, res.headers, bytes: res.bodyBytes);
    }
    Object? json;
    if (res.bodyBytes.isNotEmpty) {
      try {
        json = jsonDecode(utf8.decode(res.bodyBytes));
      } on FormatException {
        json = null;
      }
    }
    if (res.statusCode >= 200 && res.statusCode < 300) {
      final data = json is Map ? json['data'] : null;
      return CloudResponse(res.statusCode, data, res.headers);
    }
    final error = json is Map && json['error'] is Map
        ? json['error'] as Map
        : const {};
    final retry = int.tryParse(res.headers['retry-after'] ?? '');
    throw CloudError(
      res.statusCode,
      error['code'] is String ? error['code'] as String : 'error',
      retryAfter: retry == null ? null : Duration(seconds: retry),
    );
  }

  void close() => _client.close();
}
