import 'dart:io';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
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
    required Locale locale,
    required bool dark,
    required bool compact,
    required String filename,
    (String newest, String older)? searched,
  }) async {
    final isAr = locale.languageCode == 'ar';
    tester.view.physicalSize =
        compact ? Size(320, searched == null ? 568 : 1100) : const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = compact ? 2.0 : 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    final alert = Alert(
      id: 'alert-search-1',
      childId: 'child-1',
      deviceId: 'dev-1',
      severity: 'critical',
      category: 'self_harm',
      title: 'Search query concern on google',
      body: 'A concerning search was conducted on google',
      createdAt: DateTime.utc(2026, 12, 5, 18, 0),
      metadata: {
        'engine': 'google',
        'bodyKey': 'alertBodySearchFlagged',
        'bodyParams': {'engine': 'google'},
        'concernTypes': ['self_harm'],
        'primarySocialEventId': 'ev-1',
        'latestSourceEventId': 'ev-2',
        'sourceEventIds': ['ev-1', 'ev-2'],
        'flaggedCount': 2,
        if (searched != null) 'newestMessage': {'at': searched.$1, 'kind': 'read'},
      },
    );

    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts/alert-search-1/searches': (_) => {
            'alertId': 'alert-search-1',
            'childId': 'child-1',
            'engine': 'google',
            'items': [
              {
                'id': 'ev-2',
                'engine': 'google',
                'query': isAr ? 'كيف أؤذي نفسي' : 'how to hurt myself',
                'severity': 'critical',
                'concernTypes': ['self_harm'],
                'createdAt': '2026-12-05T18:02:00Z',
                if (searched != null) 'capturedAt': searched.$1,
              },
              {
                'id': 'ev-1',
                'engine': 'google',
                'query': isAr ? 'أشعر بالوحدة الشديدة' : 'nobody cares about me',
                'severity': 'warning',
                'concernTypes': ['self_harm'],
                'createdAt': '2026-12-05T18:00:00Z',
                if (searched != null) 'capturedAt': searched.$2,
              },
            ],
          },
    });

    final router = GoRouter(
      initialLocation: '/alerts/alert-search-1',
      routes: [
        GoRoute(
          path: '/alerts/:id',
          builder: (_, __) => AlertDetailScreen(
            alertId: alert.id,
            initialAlert: alert,
            nowProvider: () => DateTime.utc(2026, 12, 5, 18, 10),
          ),
        ),
        GoRoute(
          path: '/alerts',
          builder: (_, __) => const Scaffold(body: Text('ALL_ALERTS')),
        ),
        GoRoute(
          path: '/child/:id/searches',
          builder: (_, __) => const Scaffold(body: Text('SEARCH_HISTORY')),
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

    if (compact && searched == null) {
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('searchAlertWordsCard')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
    }
    expect(find.byKey(const ValueKey('searchAlertWordsCard')), findsOneWidget);
    await maybeCaptureFrame(tester, filename);
    expect(tester.takeException(), isNull);
  }

  // A search that came at once, and one that waited on the phone: "Searched yesterday at 15:52", and under it when OSRA
  // recorded it. In every language, also on a small phone with large text.
  for (final locale in AppLocalizations.supportedLocales) {
    for (final (scene, compact) in const [('prompt', false), ('late', false), ('late', true)]) {
      final name = '$scene-search-${locale.languageCode}-${compact ? '320-2x' : '390'}';
      testWidgets('frame $name', (tester) async {
        await pumpAndCapture(tester,
            locale: locale, dark: compact, compact: compact, searched: scene == 'late'
                ? ('2026-12-04T15:52:00Z', '2026-12-04T15:49:00Z')
                : ('2026-12-05T18:02:00Z', '2026-12-05T18:00:00Z'),
            filename: '$name.png');
      });
    }
  }

  for (final locale in const [Locale('en'), Locale('ar')]) {
    final lang = locale.languageCode;
    for (final dark in const [false, true]) {
      final mode = dark ? 'dark' : 'light';
      testWidgets('frame $lang $mode normal (390x844 @ 1.0x)', (tester) async {
        await pumpAndCapture(
          tester,
          locale: locale,
          dark: dark,
          compact: false,
          filename: '1517-search-alert-$lang-$mode-390.png',
        );
      });
      testWidgets('frame $lang $mode compact (320x568 @ 2.0x)', (tester) async {
        await pumpAndCapture(
          tester,
          locale: locale,
          dark: dark,
          compact: true,
          filename: '1517-search-alert-$lang-$mode-320-2x.png',
        );
      });
    }
  }
}
