import 'dart:io';

import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

Future<void> _loadFontsAndDates() async {
  await configureDateFormatting();
  await loadFrameFonts();
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? '';
  final sdkArabic = File(
    '$sdk/engine/src/flutter/txt/third_party/fonts/NotoNaskhArabic-Regular.ttf',
  );
  if (sdkArabic.existsSync()) return;
  for (final candidate in const [
    r'C:\Windows\Fonts\segoeui.ttf',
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
  setUpAll(_loadFontsAndDates);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'social_new_apps_banner_dismissed_v1': true});
  });

  Future<void> pumpAndCapture(
    WidgetTester tester, {
    required Locale locale,
    required ThemeMode themeMode,
    required String filename,
  }) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => {
            'id': 'rs-1',
            'childId': 'child-1',
            'screenTime': {'dailyLimitMinutes': 120},
            'webFilter': {'safeSearchEnforced': true, 'youtubeRestrictedMode': 'strict'},
            'appRules': <dynamic>[],
            'routines': <dynamic>[],
            'socialMonitoring': {'whatsapp': true, 'web_search': true, 'in_app_search': false},
          },
      'GET /v1/children/child-1/installed-apps': (_) => {
            'reportedAt': '2026-12-13T10:00:00Z',
            'apps': [
              {'packageId': 'com.whatsapp', 'label': 'WhatsApp', 'isSystem': false},
            ],
          },
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: RepaintBoundary(
          key: const ValueKey('frameRoot'),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: withFrameFonts(AppTheme.light),
            darkTheme: withFrameFonts(AppTheme.dark),
            themeMode: themeMode,
            home: const Scaffold(
              body: SingleChildScrollView(
                padding: EdgeInsets.all(16),
                child: MonitoringTogglesSection(childId: 'child-1'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final switchFinder = find.byKey(const ValueKey('socialInAppSearchSwitch'));
    await tester.scrollUntilVisible(
      switchFinder,
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(switchFinder, findsOneWidget);
    await maybeCaptureFrame(tester, filename);
    expect(tester.takeException(), isNull);
  }

  for (final locale in const [Locale('en'), Locale('ar')]) {
    for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
      final lang = locale.languageCode;
      final themeName = mode == ThemeMode.dark ? 'dark' : 'light';
      testWidgets('frame social in-app search switch $lang $themeName 320x568 @ 2.0x', (tester) async {
        await pumpAndCapture(
          tester,
          locale: locale,
          themeMode: mode,
          filename: '1856-social-switch-$lang-$themeName-320-2x.png',
        );
      });
    }
  }
}
