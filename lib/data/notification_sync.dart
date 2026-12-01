import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/engine/notification_policy.dart';
import '../platform/reminder_platform.dart';

/// Reconciles desired coaching reminders with what the OS has scheduled,
/// recorded in `notification_job` (doc 28). Runs after commits, never
/// inside a transaction; the database stays the source of truth (BR-16).
class NotificationSync {
  NotificationSync(this._db, this._platform, {required this.now});

  final Database _db;
  final ReminderPlatform _platform;
  final int Function() now;
  Future<void> _last = Future.value();

  static String jobId(String occurrenceId, int revision) =>
      '$occurrenceId#$revision';

  /// Stable 31-bit OS id for a job.
  static int osId(String jobId) => int.parse(
    sha256.convert(utf8.encode(jobId)).toString().substring(0, 7),
    radix: 16,
  );

  /// Serialized so overlapping calls cannot double-schedule.
  Future<void> reconcile(
    List<ReminderCandidate> desired, {
    required String title,
    required String body,
  }) => _last = _last.then((_) => _run(desired, title, body));

  Future<void> _run(
    List<ReminderCandidate> desired,
    String title,
    String body,
  ) async {
    final wanted = {
      for (final d in desired) jobId(d.occurrenceId, d.revision): d,
    };
    final active = {
      for (final r in _db.select(
        "SELECT id FROM notification_job WHERE status IN ('pending','scheduled')",
      ))
        r['id'] as String,
    };
    for (final id in active.difference(wanted.keys.toSet())) {
      await _platform.cancel(osId(id));
      _setStatus(id, 'cancelled');
    }
    for (final entry in wanted.entries) {
      if (active.contains(entry.key)) continue;
      final c = entry.value;
      _db.execute(
        'INSERT OR REPLACE INTO notification_job(id, occurrence_id, revision, scheduled_at, status) '
        "VALUES (?, ?, ?, ?, 'pending')",
        [entry.key, c.occurrenceId, c.revision, c.utcMillis],
      );
      try {
        await _platform.schedule(osId(entry.key), c.utcMillis, title, body);
        _setStatus(entry.key, 'scheduled');
      } catch (_) {
        _setStatus(entry.key, 'failed');
      }
    }
  }

  void _setStatus(String id, String status) => _db.execute(
    'UPDATE notification_job SET status = ? WHERE id = ?',
    [status, id],
  );
}
