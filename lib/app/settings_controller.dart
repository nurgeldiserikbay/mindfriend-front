import 'package:material_ui/material_ui.dart';

/// Supported UI locales (doc 35 NFR07). Safety resources are chosen by
/// explicit country, never by language (doc 35, 55).
const supportedAppLocales = <Locale>[Locale('ru'), Locale('kk'), Locale('en')];

/// Countries with a candidate crisis-resource package (doc 55). `null` means
/// not selected; [SupportCountry.other] shows only generic guidance.
enum SupportCountry { kz, ru, other }

/// In-memory UI settings. Persistence arrives with the local workspace (S1-02).
class SettingsController extends ChangeNotifier {
  SettingsController({this._locale, this._country});

  Locale? _locale;
  SupportCountry? _country;

  /// `null` follows the system locale.
  Locale? get locale => _locale;
  SupportCountry? get supportCountry => _country;

  void setLocale(Locale? value) {
    if (value != null && !supportedAppLocales.contains(value)) {
      throw ArgumentError.value(value, 'value', 'unsupported locale');
    }
    if (value == _locale) return;
    _locale = value;
    notifyListeners();
  }

  void setSupportCountry(SupportCountry? value) {
    if (value == _country) return;
    _country = value;
    notifyListeners();
  }
}
