import 'package:material_ui/material_ui.dart';

import '../data/settings_repository.dart';

/// Supported UI locales (doc 35 NFR07). Safety resources are chosen by
/// explicit country, never by language (doc 35, 55).
const supportedAppLocales = <Locale>[Locale('ru'), Locale('kk'), Locale('en')];

/// Countries with a candidate crisis-resource package (doc 55). `null` means
/// not selected; [SupportCountry.other] shows only generic guidance.
enum SupportCountry { kz, ru, other }

/// UI settings. Held in memory until a workspace exists (onboarding happens
/// before any data is written), then persisted in the workspace database.
class SettingsController extends ChangeNotifier {
  SettingsController({this._locale, this._country});

  Locale? _locale;
  SupportCountry? _country;
  bool _safetyQuestion = false;
  bool _reminders = false;
  SettingsRepository? _repository;

  /// Binds to a workspace. Values chosen before the workspace existed are
  /// written once; afterwards the stored values win.
  void attach(SettingsRepository repository) {
    _repository = repository;
    final storedLocale = repository.get(SettingsRepository.keyLocale);
    final storedCountry = repository.get(SettingsRepository.keySupportCountry);
    _safetyQuestion =
        repository.get(SettingsRepository.keySafetyQuestion) == 'true';
    _reminders = repository.get(SettingsRepository.keyReminders) == 'true';
    if (storedLocale == null && storedCountry == null) {
      _persist();
      return;
    }
    _locale = storedLocale == null ? null : Locale(storedLocale);
    _country = storedCountry == null
        ? null
        : SupportCountry.values.asNameMap()[storedCountry];
    notifyListeners();
  }

  /// Called when the workspace closes (L06: no in-memory leakage).
  void detach() {
    _repository = null;
    _locale = null;
    _country = null;
    _safetyQuestion = false;
    _reminders = false;
    notifyListeners();
  }

  void _persist() {
    final repo = _repository;
    if (repo == null) return;
    repo.set(SettingsRepository.keyLocale, _locale?.languageCode);
    repo.set(SettingsRepository.keySupportCountry, _country?.name);
  }

  /// `null` follows the system locale.
  Locale? get locale => _locale;
  SupportCountry? get supportCountry => _country;

  /// Off by default; only an explicit user choice enables SIG-B.
  bool get safetyQuestion => _safetyQuestion;

  bool get reminders => _reminders;

  void setReminders(bool value) {
    if (value == _reminders) return;
    _reminders = value;
    _repository?.set(SettingsRepository.keyReminders, value ? 'true' : null);
    notifyListeners();
  }

  void setSafetyQuestion(bool value) {
    if (value == _safetyQuestion) return;
    _safetyQuestion = value;
    _repository?.set(
      SettingsRepository.keySafetyQuestion,
      value ? 'true' : null,
    );
    notifyListeners();
  }

  void setLocale(Locale? value) {
    if (value != null && !supportedAppLocales.contains(value)) {
      throw ArgumentError.value(value, 'value', 'unsupported locale');
    }
    if (value == _locale) return;
    _locale = value;
    _persist();
    notifyListeners();
  }

  void setSupportCountry(SupportCountry? value) {
    if (value == _country) return;
    _country = value;
    _persist();
    notifyListeners();
  }
}
