import 'package:sqlite3/sqlite3.dart';

extension Transactions on Database {
  /// Runs [body] atomically. Nested calls join the outer transaction, so a
  /// composite operation (event + projection + intents) commits or rolls
  /// back as a whole (doc 28, IT17).
  T transaction<T>(T Function() body) {
    if (!autocommit) return body();
    execute('BEGIN IMMEDIATE');
    try {
      final result = body();
      execute('COMMIT');
      return result;
    } catch (_) {
      execute('ROLLBACK');
      rethrow;
    }
  }
}
