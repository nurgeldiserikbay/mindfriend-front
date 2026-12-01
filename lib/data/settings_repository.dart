import 'package:sqlite3/sqlite3.dart';

/// Key/value app settings inside the workspace database.
class SettingsRepository {
  SettingsRepository(this._db, {required this.now});

  final Database _db;
  final int Function() now;

  static const keyLocale = 'locale';
  static const keySupportCountry = 'support_country';

  /// SIG-B opt-in: ask the safety question in the check-in (doc 54).
  static const keySafetyQuestion = 'safety_question';

  /// Coaching reminders opt-in (BR-16); off until the user enables them.
  static const keyReminders = 'reminders';

  /// BR-01: only the fact and time of adult confirmation; never a birth date.
  static const keyAdultConfirmedAt = 'adult_confirmed_at';

  String? get(String key) {
    final rows = _db.select('SELECT value FROM app_setting WHERE key = ?', [
      key,
    ]);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  void set(String key, String? value) {
    if (value == null) {
      _db.execute('DELETE FROM app_setting WHERE key = ?', [key]);
    } else {
      _db.execute(
        'INSERT INTO app_setting(key, value, updated_at) VALUES (?, ?, ?) '
        'ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at',
        [key, value, now()],
      );
    }
  }
}
