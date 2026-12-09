// #1635 (#1148 / #1617 UI/UX follow-up): light/dark × 390x844 @ 1.0x and
// 320x568 @ 2.0x frame harness for `AppearanceScreen` across ALL 7 shipped
// locales (`en`, `ar`, `tr`, `ur`, `id`, `ms`, `fr`), verifying the localized
// `languageAlwaysOn(name)` status sentence for all 5 parameterised languages
// alongside English and Arabic.
//
// Mutant:
// - Remove the `kSupportedLanguageCodes.contains(code)` branch in
//   `appearance_screen.dart` -> fails the Turkish (`Türkçe her zaman açık.`),
//   Urdu (`اردو ہمیشہ فعال ہے۔`), Indonesian, Malay, and French assertions.
import 'dart:io';

import 'package:familyshield_parent/features/settings/appearance_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/locale_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

Future<void> _loadFontsWithArabicFallback() async {
  await loadFrameFonts();
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? '';
  final sdkArabic = File(
    '$sdk/engine/src/flutter/txt/third_party/fonts/NotoNaskhArabic-Regular.ttf',
  );
  if (sdkArabic.existsSync()) return;
  for (final candidate in const [
    r'C:\Windows\Fonts\tahoma.ttf',
    r'C:\Windows\Fonts\arial.ttf',
    '/usr/share/fonts/truetype/noto/NotoNaskhArabic-Regular.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
  ]) {
    final file = File(candidate);
    if (file.existsSync()) {
      final loader = FontLoader('NotoNaskhArabic');
      loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
      await loader.load();
      return;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFontsWithArabicFallback);

  Future<void> pumpAndCapture(
    WidgetTester tester, {
    required Locale locale,
    required String expectedSentence,
    required bool dark,
    required bool compact,
    required String filename,
  }) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kAppLocaleKey: locale.languageCode});
    tester.view.physicalSize =
        compact ? const Size(320, 568) : const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = compact ? 2.0 : 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    final api = FakeApiClient(standardRoutes());
    final light = withFrameFonts(AppTheme.light);
    final darkTheme = withFrameFonts(AppTheme.dark);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: RepaintBoundary(
          key: const ValueKey('frameRoot'),
          child: Consumer(
            builder: (context, ref, _) {
              final current = ref.watch(localeProvider) ?? locale;
              return MaterialApp(
                debugShowCheckedModeBanner: false,
                locale: current,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                theme: light,
                darkTheme: darkTheme,
                themeMode: dark ? ThemeMode.dark : ThemeMode.light,
                home: const AppearanceScreen(),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text(expectedSentence),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.text(expectedSentence), findsOneWidget);
    await maybeCaptureFrame(tester, filename);
    expect(tester.takeException(), isNull);
  }

  const cases = <(Locale, String)>[
    (Locale('en'), 'English is always on.'),
    (Locale('ar'), 'اللغة العربية مفعّلة دائمًا.'),
    (Locale('tr'), 'Türkçe her zaman açık.'),
    (Locale('ur'), 'اردو ہمیشہ فعال ہے۔'),
    (Locale('id'), 'Bahasa Indonesia selalu aktif.'),
    (Locale('ms'), 'Bahasa Melayu sentiasa diaktifkan.'),
    (Locale('fr'), 'Langue toujours activée : Français.'),
  ];

  for (final (locale, expected) in cases) {
    final lang = locale.languageCode;
    for (final dark in const [false, true]) {
      final mode = dark ? 'dark' : 'light';
      testWidgets('AppearanceScreen $lang $mode normal (390x844 @ 1.0x)', (tester) async {
        await pumpAndCapture(
          tester,
          locale: locale,
          expectedSentence: expected,
          dark: dark,
          compact: false,
          filename: '1635-appearance-$lang-$mode-390.png',
        );
      });
      testWidgets('AppearanceScreen $lang $mode compact (320x568 @ 2.0x)', (tester) async {
        await pumpAndCapture(
          tester,
          locale: locale,
          expectedSentence: expected,
          dark: dark,
          compact: true,
          filename: '1635-appearance-$lang-$mode-320-2x.png',
        );
      });
    }
  }
}
