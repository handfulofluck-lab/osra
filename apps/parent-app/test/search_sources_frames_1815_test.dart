import 'dart:io';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/date_formatting.dart';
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
  });

  Future<void> pumpAndCapture(
    WidgetTester tester, {
    required Locale locale,
    required String engine,
    required bool compact,
    required bool scrollToWords,
    required String filename,
  }) async {
    final isAr = locale.languageCode == 'ar';
    tester.view.physicalSize =
        compact ? const Size(320, 568) : const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = compact ? 2.0 : 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    final alert = Alert(
      id: 'alert-1815-$engine-${locale.languageCode}',
      childId: 'child-1',
      deviceId: 'dev-1',
      severity: 'warning',
      category: 'ai_concern',
      title: engine == 'in_app'
          ? 'Search query concern inside an app'
          : 'Search query concern in the Google app',
      body: engine == 'in_app'
          ? 'A concerning search was made inside an app.'
          : 'A concerning search was made in the Google app.',
      createdAt: DateTime.utc(2026, 12, 13, 10, 0),
      metadata: {
        'engine': engine,
        'bodyKey': 'alertBodySearchFlagged',
        'bodyParams': {'engine': engine},
        'concernTypes': ['substance_use'],
        'primarySocialEventId': 'ev-1815-1',
        'latestSourceEventId': 'ev-1815-1',
        'sourceEventIds': ['ev-1815-1'],
        'flaggedCount': 1,
      },
    );

    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts/${alert.id}/searches': (_) => {
            'alertId': alert.id,
            'childId': 'child-1',
            'engine': engine,
            'items': [
              {
                'id': 'ev-1815-1',
                'engine': engine,
                'query': isAr ? 'أين أشتري فيب' : 'where to buy vape',
                'severity': 'warning',
                'concernTypes': ['substance_use'],
                'createdAt': '2026-12-13T10:00:00Z',
              },
            ],
          },
    });

    final router = GoRouter(
      initialLocation: '/alerts/${alert.id}',
      routes: [
        GoRoute(
          path: '/alerts/:id',
          builder: (_, __) => AlertDetailScreen(
            alertId: alert.id,
            initialAlert: alert,
            nowProvider: () => DateTime.utc(2026, 12, 13, 10, 5),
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
            theme: withFrameFonts(AppTheme.light),
            darkTheme: withFrameFonts(AppTheme.dark),
            themeMode: ThemeMode.light,
            routerConfig: router,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    if (scrollToWords) {
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('searchAlertWordsCard')),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
    }
    expect(find.byKey(const ValueKey('searchAlertWordsCard')), findsOneWidget);
    await maybeCaptureFrame(tester, filename);
    expect(tester.takeException(), isNull);
  }

  for (final engine in const ['google_app', 'in_app']) {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      final lang = locale.languageCode;
      testWidgets('frame $engine $lang 320x568 @ 2.0x body', (tester) async {
        await pumpAndCapture(
          tester,
          locale: locale,
          engine: engine,
          compact: true,
          scrollToWords: false,
          filename: '1815-$engine-$lang-320-2x-body.png',
        );
      });
      testWidgets('frame $engine $lang 320x568 @ 2.0x words', (tester) async {
        await pumpAndCapture(
          tester,
          locale: locale,
          engine: engine,
          compact: true,
          scrollToWords: true,
          filename: '1815-$engine-$lang-320-2x-words.png',
        );
      });
    }
  }
}
