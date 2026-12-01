import '../time/local_date.dart';

/// A coaching reminder candidate for one occurrence revision.
class ReminderCandidate {
  const ReminderCandidate({
    required this.occurrenceId,
    required this.revision,
    required this.localDate,
    required this.localMinute,
    required this.utcMillis,
    this.kind = 'coaching',
  });

  final String occurrenceId;
  final int revision;
  final LocalDate localDate;
  final int localMinute;
  final int utcMillis;

  /// `coaching` (task reminder) or `rule` (restriction window, doc 25).
  /// Both share the daily limit and quiet hours (BR-16, REM-02).
  final String kind;
}

/// BR-16 / doc 23 Notification policy: opt-in, at most [maxPerDay] coaching
/// reminders per local date, none in quiet hours, none in the past (no
/// catch-up burst), deduplicated by occurrence + revision.
List<ReminderCandidate> selectReminders({
  required bool optedIn,
  required bool safetyHold,
  required List<ReminderCandidate> candidates,
  required int nowUtc,
  required bool Function(int minute) isQuiet,
  int maxPerDay = 2,
}) {
  if (!optedIn || safetyHold) return const [];
  final seen = <String>{};
  final perDay = <LocalDate, int>{};
  final sorted = [...candidates]
    ..sort((a, b) => a.utcMillis.compareTo(b.utcMillis));
  final result = <ReminderCandidate>[];
  for (final c in sorted) {
    if (c.utcMillis <= nowUtc) continue;
    if (isQuiet(c.localMinute)) continue;
    final key = c.kind == 'coaching'
        ? '${c.occurrenceId}#${c.revision}'
        : '${c.kind}:${c.occurrenceId}#${c.revision}@${c.utcMillis}';
    if (!seen.add(key)) continue;
    final count = perDay[c.localDate] ?? 0;
    if (count >= maxPerDay) continue;
    perDay[c.localDate] = count + 1;
    result.add(c);
  }
  return result;
}
