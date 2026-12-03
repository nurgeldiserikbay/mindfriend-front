import 'dart:async';

import 'cloud_api.dart';
import 'credentials.dart';

class TokenGrant {
  const TokenGrant({
    required this.accessToken,
    required this.accessExpiresAt,
    required this.credentials,
  });

  final String accessToken;
  final DateTime accessExpiresAt;
  final CloudCredentials credentials;

  static TokenGrant parse(Map<String, Object?> d, DateTime now) => TokenGrant(
    accessToken: d['accessToken']! as String,
    accessExpiresAt: now.add(
      Duration(seconds: (d['expiresIn']! as num).toInt()),
    ),
    credentials: CloudCredentials(
      accountId: d['accountId']! as String,
      sessionId: d['sessionId']! as String,
      refreshToken: d['refreshToken']! as String,
      absoluteExpiresAt: DateTime.parse(d['absoluteExpiresAt']! as String),
    ),
  );
}

/// Result of entering the e-mail code.
sealed class VerifyOutcome {
  const VerifyOutcome();
}

/// Existing account: signed in.
class SignedIn extends VerifyOutcome {
  const SignedIn(this.grant);
  final TokenGrant grant;
}

/// New account: verified e-mail is not acceptance of cloud terms; the user
/// accepts them explicitly before the account exists (AUTH-26).
class TermsRequired extends VerifyOutcome {
  const TermsRequired(this.enrollmentCredential, this.termsVersion);
  final String enrollmentCredential;
  final String termsVersion;
}

/// Sign-in steps (doc 27). Each step keeps one idempotency key per intent so
/// a retry after a lost response returns the same result (AUTH-24..27).
class CloudAuth {
  CloudAuth(this.api, {DateTime Function()? clock})
    : clock = clock ?? DateTime.now;

  final CloudApi api;
  final DateTime Function() clock;

  Future<String> requestCode({
    required String email,
    required String deviceId,
    required String idempotencyKey,
  }) async {
    final r = await api.send(
      'POST',
      '/v1/auth/challenges',
      body: {'email': email.trim(), 'deviceId': deviceId},
      idempotencyKey: idempotencyKey,
    );
    return r.map['challengeId']! as String;
  }

  Future<VerifyOutcome> verify({
    required String challengeId,
    required String code,
    required String deviceId,
    required String idempotencyKey,
  }) async {
    final r = await api.send(
      'POST',
      '/v1/auth/verify',
      body: {
        'challengeId': challengeId,
        'code': code.trim(),
        'deviceId': deviceId,
        'termsVersion': api.config.termsVersion,
        'adultConfirmed': true,
      },
      idempotencyKey: idempotencyKey,
    );
    if (r.status == 202) {
      return TermsRequired(
        r.map['enrollmentCredential']! as String,
        r.map['termsVersion']! as String,
      );
    }
    return SignedIn(TokenGrant.parse(r.map, clock()));
  }

  Future<TokenGrant> acceptTerms({
    required TermsRequired terms,
    required String deviceId,
    required String idempotencyKey,
  }) async {
    final r = await api.send(
      'POST',
      '/v1/auth/enroll',
      body: {
        'enrollmentCredential': terms.enrollmentCredential,
        'deviceId': deviceId,
        'termsVersion': terms.termsVersion,
        'accepted': true,
      },
      idempotencyKey: idempotencyKey,
    );
    return TokenGrant.parse(r.map, clock());
  }
}

/// Signed-in session of one account workspace: hands out a fresh access
/// token, rotating the refresh token at most once at a time (AUTH-06).
/// A rejected refresh means signed out; local data stays (AUTH-11).
class CloudSession {
  CloudSession({
    required this.api,
    required this.store,
    required this.workspaceId,
    required this.deviceId,
    DateTime Function()? clock,
    TokenGrant? initial,
  }) : clock = clock ?? DateTime.now,
       _access = initial?.accessToken,
       _accessExpiresAt = initial?.accessExpiresAt;

  final CloudApi api;
  final CredentialStore store;
  final String workspaceId;
  final String deviceId;
  final DateTime Function() clock;

  String? _access;
  DateTime? _accessExpiresAt;
  Future<String>? _refreshing;
  bool _signedOut = false;

  bool get signedOut => _signedOut;

  Future<String> accessToken() async {
    if (_signedOut) throw const CloudError(401, 'signed_out');
    final exp = _accessExpiresAt;
    if (_access != null &&
        exp != null &&
        clock().isBefore(exp.subtract(const Duration(seconds: 30)))) {
      return _access!;
    }
    return _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  }

  Future<String> _refresh() async {
    final creds = await store.read(workspaceId);
    if (creds == null) {
      _signedOut = true;
      throw const CloudError(401, 'signed_out');
    }
    // One key per refresh attempt chain: an exact retry after a lost
    // response returns the same rotated pair (AUTH-07).
    final key = CloudApi.newKey();
    for (var attempt = 0; ; attempt++) {
      try {
        final r = await api.send(
          'POST',
          '/v1/auth/refresh',
          body: {'refreshToken': creds.refreshToken, 'deviceId': deviceId},
          idempotencyKey: key,
        );
        final grant = TokenGrant.parse(r.map, clock());
        await store.write(workspaceId, grant.credentials);
        _access = grant.accessToken;
        _accessExpiresAt = grant.accessExpiresAt;
        return grant.accessToken;
      } on CloudError catch (e) {
        if (e.isUnauthorized) {
          await _forget();
          rethrow;
        }
        if (!e.isTransient || attempt >= 2) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 200 << attempt));
      }
    }
  }

  /// Authorized call; on 401 the access token is refreshed once and the
  /// same request (same idempotency key) is repeated.
  Future<CloudResponse> send(
    String method,
    String path, {
    Object? body,
    String? idempotencyKey,
  }) async {
    var token = await accessToken();
    try {
      return await api.send(
        method,
        path,
        body: body,
        idempotencyKey: idempotencyKey,
        accessToken: token,
      );
    } on CloudError catch (e) {
      if (!e.isUnauthorized || e.code == 'recent_auth_required') rethrow;
      _access = null;
      token = await accessToken();
      return api.send(
        method,
        path,
        body: body,
        idempotencyKey: idempotencyKey,
        accessToken: token,
      );
    }
  }

  /// Ends the session on the server when reachable; credentials are removed
  /// locally either way (AUTH-11 offline logout).
  Future<void> signOut() async {
    try {
      if (!_signedOut) {
        await send(
          'POST',
          '/v1/auth/logout',
          idempotencyKey: CloudApi.newKey(),
        );
      }
    } on CloudError {
      // Offline or already revoked: the local credential is still removed.
    }
    await _forget();
  }

  /// Step-up (C65): an e-mail code to this session's own account. With it
  /// the same session regains recent authentication for export, deletion
  /// and session revocation (doc 27); no new session, no new tokens.
  Future<String> requestStepUp({required String idempotencyKey}) async {
    final r = await send(
      'POST',
      '/v1/auth/step-up/challenge',
      idempotencyKey: idempotencyKey,
    );
    return r.map['challengeId']! as String;
  }

  /// Confirms a step-up code; `invalid_code` (409) when it is wrong, used
  /// or expired, while the session itself stays valid.
  Future<void> confirmStepUp({
    required String challengeId,
    required String code,
    required String idempotencyKey,
  }) async {
    await send(
      'POST',
      '/v1/auth/step-up/verify',
      body: {'challengeId': challengeId, 'code': code.trim()},
      idempotencyKey: idempotencyKey,
    );
  }

  Future<void> _forget() async {
    _signedOut = true;
    _access = null;
    await store.delete(workspaceId);
  }
}
