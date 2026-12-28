// #1626 (#1148 / #1619 / #1010): EN/AR × light/dark × 390x844 @ 1.0x and
// 320x568 @ 2.0x frame harness for the longest localized server alert body
// (`alertBodyDeviceReplaced` with two LTR-isolated device names) and `#1010`
// specific tamper title + `#1619` body (`protection_screen_opened` /
// `alertBodyProtectionRemovedForUninstall`).
//
// Mutant:
// - Remove `alertBodyDeviceReplaced` or `protection_screen_opened` resolution
//   in `alert_detail_screen.dart` / `l10n.dart` -> fails the Arabic localized
//   text assertions (and leaks `SERVER ENGLISH BODY`).
import 'dart:io';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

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

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  Future<void> pumpAndCapture(
    WidgetTester tester, {
    required Alert alert,
    required Locale locale,
    required bool dark,
    required bool compact,
    required String filename,
  }) async {
    tester.view.physicalSize =
        compact ? const Size(320, 568) : const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = compact ? 2.0 : 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    final l10n = await AppLocalizations.delegate.load(locale);
    final expectedBody = formatGeneralAlertBody(
      alert,
      l10n: l10n,
      localeName: locale.languageCode,
      now: DateTime.utc(2026, 12, 9, 18, 10),
    );
    final api = FakeApiClient(standardRoutes());
    final router = GoRouter(
      initialLocation: '/alerts/${alert.id}',
      routes: [
        GoRoute(
          path: '/alerts/:id',
          builder: (_, __) => AlertDetailScreen(
            alertId: alert.id,
            initialAlert: alert,
            nowProvider: () => DateTime.utc(2026, 12, 9, 18, 10),
          ),
        ),
        GoRoute(
          path: '/alerts',
          builder: (_, __) => const Scaffold(body: Text('ALL_ALERTS')),
        ),
      ],
    );

    final light = withFrameFonts(AppTheme.light);
    final darkTheme = withFrameFonts(AppTheme.dark);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: RepaintBoundary(
          key: const ValueKey('frameRoot'),
          child: MaterialApp.router(
            debugShowCheckedModeBanner: false,
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: light,
            darkTheme: darkTheme,
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            routerConfig: router,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(expectedBody, isNot('SERVER ENGLISH BODY'));
    if (compact) {
      await tester.scrollUntilVisible(
        find.text(expectedBody),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
    }
    expect(find.text(expectedBody), findsOneWidget);
    expect(find.text('SERVER ENGLISH BODY'), findsNothing);
    await maybeCaptureFrame(tester, filename);
    expect(tester.takeException(), isNull);
  }

  final cases = <(String, Alert)>[
    (
      'device-replaced',
      Alert(
        id: 'alert-replaced-1626',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'critical',
        category: 'tamper',
        title: 'SERVER ENGLISH TITLE',
        body: 'SERVER ENGLISH BODY',
        createdAt: DateTime.utc(2026, 12, 9, 18, 0),
        metadata: const {
          'type': 'device_replaced',
          'bodyKey': 'alertBodyDeviceReplaced',
          'bodyParams': {
            'newModel': 'Pixel 9',
            'replacedModel': 'Redmi Note 13',
          },
        },
      ),
    ),
    (
      'tamper-protection-screen',
      Alert(
        id: 'alert-tamper-1626',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'critical',
        category: 'tamper',
        title: 'SERVER ENGLISH TITLE',
        body: 'SERVER ENGLISH BODY',
        createdAt: DateTime.utc(2026, 12, 9, 18, 0),
        metadata: const {
          'type': 'protection_screen_opened',
          'bodyKey': 'alertBodyProtectionRemovedForUninstall',
          'bodyParams': <String, dynamic>{},
        },
      ),
    ),
    // #628: the lock screen was missing half an hour ago, and the sentence says when.
    (
      'lock-screen-late',
      Alert(
        id: 'alert-lock-screen-628',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'warning',
        category: 'tamper',
        title: 'SERVER ENGLISH TITLE',
        body: 'SERVER ENGLISH BODY',
        createdAt: DateTime.utc(2026, 12, 9, 18, 0),
        metadata: const {
          'type': 'lock_screen_missing',
          'bodyKey': 'alertBodyLockScreenMissingAt',
          'bodyParams': {'model': 'Mac', 'missingAt': '2026-12-09T17:40:00.000Z'},
        },
      ),
    ),
  ];

  for (final (slug, alert) in cases) {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      final lang = locale.languageCode;
      for (final dark in const [false, true]) {
        final mode = dark ? 'dark' : 'light';
        testWidgets('$slug frame $lang $mode normal (390x844 @ 1.0x)', (tester) async {
          await pumpAndCapture(
            tester,
            alert: alert,
            locale: locale,
            dark: dark,
            compact: false,
            filename: '1626-$slug-$lang-$mode-390.png',
          );
        });
        testWidgets('$slug frame $lang $mode compact (320x568 @ 2.0x)', (tester) async {
          await pumpAndCapture(
            tester,
            alert: alert,
            locale: locale,
            dark: dark,
            compact: true,
            filename: '1626-$slug-$lang-$mode-320-2x.png',
          );
        });
      }
    }
  }
}
