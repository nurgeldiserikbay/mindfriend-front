import 'dart:typed_data';

import 'cloud_api.dart';
import 'cloud_auth.dart';

/// Server-side export job (doc 51). Status values from the API: pending,
/// running, completed, failed, cancelled, expired.
class ExportJob {
  const ExportJob(this.id, this.status);

  factory ExportJob.parse(Map<String, Object?> d) =>
      ExportJob(d['id']! as String, d['status']! as String);

  final String id;
  final String status;

  bool get ready => status == 'completed';
  bool get pending => status == 'pending' || status == 'running';
}

/// Cloud export and account deletion (doc 27, 50, 51). Both need a recent
/// sign-in; the server answers `recent_auth_required` (403) otherwise and
/// the caller asks for a code again.
class AccountClient {
  AccountClient(this._session);

  final CloudSession _session;
  String? _exportKey;
  String? _deleteKey;

  static bool needsRecentAuth(CloudError e) => e.code == 'recent_auth_required';

  /// One key per intent: a retry after a lost response returns the same
  /// job instead of starting a second export.
  Future<ExportJob> requestExport() async {
    final r = await _session.send(
      'POST',
      '/v1/me/export',
      body: const <String, Object?>{},
      idempotencyKey: _exportKey ??= CloudApi.newKey(),
    );
    return ExportJob.parse(r.map);
  }

  Future<ExportJob> exportStatus(String id) async =>
      ExportJob.parse((await _session.send('GET', '/v1/me/export/$id')).map);

  /// Issues a one-time download token and redeems it right away; the
  /// token is never stored.
  Future<Uint8List> download(String id) async {
    final t = await _session.send(
      'POST',
      '/v1/me/export/$id/download',
      idempotencyKey: CloudApi.newKey(),
    );
    final r = await _session.send(
      'POST',
      '/v1/me/export/$id/redeem',
      body: {'downloadToken': t.map['downloadToken']},
    );
    final bytes = r.bytes;
    if (bytes == null) throw const CloudError(502, 'not_an_archive');
    _exportKey = null;
    return Uint8List.fromList(bytes);
  }

  /// `DELETE /v1/me`: the account is marked deleting, every session is
  /// revoked, data is removed by the deletion job (doc 50).
  Future<String> deleteAccount() async {
    final r = await _session.send(
      'DELETE',
      '/v1/me',
      idempotencyKey: _deleteKey ??= CloudApi.newKey(),
    );
    return r.map['status']! as String;
  }
}
