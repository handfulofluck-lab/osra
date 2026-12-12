import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// `shared_preferences` key for the parent's language choice. The value is
/// `system` or one of [kSupportedLanguageCodes]; an unknown or missing value
/// means `system` (`null` locale, so `MaterialApp` follows the device).
const kAppLocaleKey = 'app_locale';

/// The seven BCP-47 language codes shipped in the OSRA Parent app (#1148).
const List<String> kSupportedLanguageCodes = <String>[
  'en',
  'ar',
  'tr',
  'ur',
  'id',
  'ms',
  'fr',
];

/// Right-to-left languages supported by OSRA Parent (`ar` and `ur`).
const Set<String> kRtlLanguageCodes = <String>{'ar', 'ur'};

/// Native autonym for each supported language code, shown in its own script so
/// a parent who picked an unfamiliar language can always recognise their own.
const Map<String, String> kLanguageAutonyms = <String, String>{
  'en': 'English',
  'ar': 'العربية',
  'tr': 'Türkçe',
  'ur': 'اردو',
  'id': 'Bahasa Indonesia',
  'ms': 'Bahasa Melayu',
  'fr': 'Français',
};

/// Returns true when [languageCodeOrTag] uses an RTL language (`ar` or `ur`).
bool isRtlLanguageCode(String languageCodeOrTag) {
  final primary = languageCodeOrTag.trim().toLowerCase().split(RegExp(r'[-_]')).first;
  return kRtlLanguageCodes.contains(primary);
}

/// Native display label for [languageCode], falling back to `'English'`.
String languageAutonym(String? languageCode) {
  if (languageCode == null) return kLanguageAutonyms['en']!;
  final primary = languageCode.trim().toLowerCase().split(RegExp(r'[-_]')).first;
  return kLanguageAutonyms[primary] ?? kLanguageAutonyms['en']!;
}

/// Short toggle label shown on the coaching card's inline language switch.
/// Keeps `'EN'` and `'عربي'` for the English/Arabic toggle (#16 / coach_test)
/// and uses the native autonym when switching back to another shipped locale.
String coachToggleLabel(String targetLanguageCode) {
  return switch (targetLanguageCode.trim().toLowerCase()) {
    'en' => 'EN',
    'ar' => 'عربي',
    final code => languageAutonym(code),
  };
}

/// Persisted locale override, matching the `ThemeModeNotifier` pattern in
/// `theme_provider.dart` (same async read, same silent fallback when prefs are
/// unavailable in a test).
final localeProvider = StateNotifierProvider<AppLocaleNotifier, Locale?>((ref) {
  final notifier = AppLocaleNotifier();
  notifier.load();
  return notifier;
});

String appLocaleName(Locale? locale) => locale?.languageCode ?? 'system';

Locale? appLocaleFromName(String? name) {
  if (name == null) return null;
  final primary = name.trim().toLowerCase().split(RegExp(r'[-_]')).first;
  if (kSupportedLanguageCodes.contains(primary)) {
    return Locale(primary);
  }
  return null;
}

class AppLocaleNotifier extends StateNotifier<Locale?> {
  AppLocaleNotifier() : super(null);

  bool _disposed = false;
  bool _userChose = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Reads the persisted choice. A failure (prefs unavailable, e.g. in a unit
  /// test without the mock) leaves the system default in place. A choice the
  /// user made while the read was in flight wins over the persisted value.
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = appLocaleFromName(prefs.getString(kAppLocaleKey));
      if (!_disposed && !_userChose) state = saved;
    } catch (_) {
      // keep following the device locale
    }
  }

  /// Applies and persists [locale]; `null` follows the device locale.
  Future<void> setLocale(Locale? locale) async {
    _userChose = true;
    state = locale;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kAppLocaleKey, appLocaleName(locale));
    } catch (_) {
      // the in-memory choice still applies for this session
    }
  }
}
