import 'package:sqlite3/sqlite3.dart';

import 'cloud_api.dart';
import 'cloud_auth.dart';
import 'sync_engine.dart';

/// Categories a guest can bring into an account (doc 38). Journal,
/// restrictions and credentials are never categories. Enrollments and tasks
/// stay local for now: the account workspace does not receive them through
/// sync yet (see docs/s4-05-cloud-client.md).
abstract final class ImportCategory {
  static const observations = 'observations';
  static const checkIns = 'checkIns';
}

const _tables = {
  ImportCategory.observations: 'observation',
  ImportCategory.checkIns: 'check_in',
};

/// What the guest workspace holds that the account does not have yet.
class GuestImportSelection {
  const GuestImportSelection(this.guestWorkspaceId, this.records);

  final String guestWorkspaceId;

  /// category → records ({category, localId, payload}).
  final Map<String, List<Map<String, Object?>>> records;

  int count(String category) => records[category]?.length ?? 0;
  bool get isEmpty => records.values.every((r) => r.isEmpty);
}

/// Explicit guest → account import (doc 27 Guest import, doc 38): nothing
/// moves until the user picks categories and confirms. The guest copy stays
/// on the device; the account receives the records back through sync.
class GuestImport {
  GuestImport(this._session, {this.chunk = 500});

  final CloudSession _session;

  /// Server limit per preview (doc 38: at most 500 records).
  final int chunk;

  /// Reads [guest] and leaves out entries the account already has (a
  /// retried import does not duplicate what already arrived).
  static GuestImportSelection select(
    String guestWorkspaceId,
    Database guest,
    Database account,
  ) {
    final out = <String, List<Map<String, Object?>>>{};
    for (final MapEntry(key: category, value: table) in _tables.entries) {
      final have = {
        for (final r in account.select('SELECT id FROM $table')) r['id'],
      };
      out[category] = [
        for (final r in guest.select('SELECT * FROM $table ORDER BY id'))
          if (!have.contains(r['id']))
            {
              'category': category,
              'localId': r['id'],
              'payload': SyncEngine.syncWire(table, r),
            },
      ];
    }
    return GuestImportSelection(guestWorkspaceId, out);
  }

  /// Previews and commits [categories] of [selection] in chunks. Returns the
  /// number of records committed. Each chunk is all-or-nothing on the
  /// server; a retry after a failure re-reads the selection first.
  Future<int> run(
    GuestImportSelection selection, {
    required Set<String> categories,
    required String consentVersion,
  }) async {
    final records = [for (final c in categories) ...?selection.records[c]];
    var done = 0;
    for (var i = 0; i < records.length; i += chunk) {
      final part = records.sublist(
        i,
        i + chunk > records.length ? records.length : i + chunk,
      );
      final preview = await _session.send(
        'POST',
        '/v1/me/import/preview',
        body: {
          'categories': {for (final r in part) r['category']}.toList(),
          'workspaceId': selection.guestWorkspaceId,
          'records': part,
          'consentVersion': consentVersion,
        },
        idempotencyKey: CloudApi.newKey(),
      );
      final p = preview.data as Map<String, Object?>;
      await _session.send(
        'POST',
        '/v1/me/import/commit',
        body: {
          'previewId': p['previewId'],
          'decision': 'noConflict',
          'selectionHash': p['selectionHash'],
        },
        idempotencyKey: CloudApi.newKey(),
      );
      done += part.length;
    }
    return done;
  }
}
