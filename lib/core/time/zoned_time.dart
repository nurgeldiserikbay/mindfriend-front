import 'package:timezone/timezone.dart' as tz;

import 'local_date.dart';

/// A local wall-clock time resolved to a UTC instant in an IANA zone.
class ResolvedInstant {
  const ResolvedInstant(this.utcMillis, this.offsetMinutes);

  final int utcMillis;
  final int offsetMinutes;

  @override
  bool operator ==(Object other) =>
      other is ResolvedInstant &&
      other.utcMillis == utcMillis &&
      other.offsetMinutes == offsetMinutes;

  @override
  int get hashCode => Object.hash(utcMillis, offsetMinutes);

  @override
  String toString() =>
      'ResolvedInstant(${DateTime.fromMillisecondsSinceEpoch(utcMillis, isUtc: true)}, $offsetMinutes)';
}

/// Resolves local [date] + [minuteOfDay] in [location] (doc 23 Time).
/// Returns null for a nonexistent local time (DST gap). For an ambiguous
/// local time (DST overlap) returns the earlier instant only.
ResolvedInstant? resolveLocalTime(
  tz.Location location,
  LocalDate date,
  int minuteOfDay,
) {
  if (minuteOfDay < 0 || minuteOfDay >= 24 * 60) {
    throw RangeError.range(minuteOfDay, 0, 24 * 60 - 1, 'minuteOfDay');
  }
  final naive = DateTime.utc(
    date.year,
    date.month,
    date.day,
    minuteOfDay ~/ 60,
    minuteOfDay % 60,
  ).millisecondsSinceEpoch;
  const day = 24 * 60 * 60 * 1000;
  final offsets = {
    location.timeZone(naive - day).offset.inMilliseconds,
    location.timeZone(naive).offset.inMilliseconds,
    location.timeZone(naive + day).offset.inMilliseconds,
  };
  final valid = <ResolvedInstant>[];
  for (final offset in offsets) {
    final instant = naive - offset;
    if (location.timeZone(instant).offset.inMilliseconds == offset) {
      valid.add(ResolvedInstant(instant, offset ~/ 60000));
    }
  }
  if (valid.isEmpty) return null;
  valid.sort((a, b) => a.utcMillis.compareTo(b.utcMillis));
  return valid.first;
}

/// Local calendar date of a UTC instant in [location].
LocalDate localDateOf(tz.Location location, int utcMillis) {
  final local = tz.TZDateTime.fromMillisecondsSinceEpoch(location, utcMillis);
  return LocalDate(local.year, local.month, local.day);
}
