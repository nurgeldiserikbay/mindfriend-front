import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'schema_v1.g.dart';

/// A forward-only, transactional schema migration (doc 28 Migration).
class Migration {
  const Migration(this.version, this.name, this.sql);

  final int version;
  final String name;
  final String sql;

  String get checksum => sha256.convert(utf8.encode(sql)).toString();
}

/// App-only tables that are not part of the shared contract. Kept separate
/// so contract drift is visible in review.
const String _appTablesV1 = r'''
CREATE TABLE app_setting(key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at INTEGER NOT NULL);
''';

/// Ordered list of all migrations. Never edit an entry after release; append.
final List<Migration> appMigrations = List.unmodifiable([
  const Migration(
    1,
    'reference schema + app settings',
    '$schemaV1ReferenceSql\n$_appTablesV1',
  ),
]);

int get latestSchemaVersion => appMigrations.last.version;
