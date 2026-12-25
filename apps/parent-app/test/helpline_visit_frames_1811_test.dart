import 'dart:io';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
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

  final alert = Alert(
    id: 'alert-helpline-1',
    childId: 'child-1',
    deviceId: 'dev-1',
    severity: 'warning',
    category: 'helpline_visit',
    title: 'Help or crisis service visited',
    body: 'Childline was visited. This service always stays open.',
    createdAt: DateTime.utc(2026, 12, 13, 1, 0),
    metadata: const {
      'serviceId': 'childline_uk',
      'serviceName': 'Childline',
      'topic': 'abuse',
      'bodyKey': 'alertBodyHelplineVisit',
      'bodyParams': {'service': 'Childline'},
    },
  );

  Map<String, dynamic> alertJson() => {
        'id': alert.id,
        'childId': alert.childId,
        'deviceId': alert.deviceId,
        'severity': alert.severity,
        'category': alert.category,
        'title': alert.title,
        'body': alert.body,
        'metadata': alert.metadata,
        'acknowledged': false,
        'createdAt': alert.createdAt!.toIso8601String(),
        'attemptCount': 1,
      };

  Future<void> pumpAlertRow(
    WidgetTester tester, {
    required Locale locale,
    required String filename,
    Size size = const Size(320, 568),
    double textScale = 2.0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => {
            'family': {'id': 'fam-1', 'name': 'Sample Family'},
            'children': [
              {'id': 'child-1', 'displayName': 'Alex', 'devices': []},
            ],
          },
      'GET /v1/alerts': (_) => {
            'items': [alertJson()],
            'total': 1,
            'page': 1,
            'limit': 20,
          },
      'GET /v1/access-requests': (_) => {'requests': []},
    });

    final router = GoRouter(
      initialLocation: '/alerts',
      routes: [
        GoRoute(
          path: '/alerts',
          builder: (_, __) => const AlertsP14Screen(),
        ),
        GoRoute(
          path: '/alerts/:id',
          builder: (_, __) => AlertDetailScreen(
            alertId: alert.id,
            initialAlert: alert,
            nowProvider: () => DateTime.utc(2026, 12, 13, 1, 10),
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p14AlertsEnabledProvider.overrideWithValue(true),
        ],
        child: RepaintBoundary(
          key: const ValueKey('frameRoot'),
          child: MaterialApp.router(
            debugShowCheckedModeBanner: false,
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: withFrameFonts(AppTheme.light),
            themeMode: ThemeMode.light,
            routerConfig: router,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final l10n = lookupAppLocalizations(locale);
    expect(find.text(l10n.alertTitleHelplineVisit), findsOneWidget);
    await maybeCaptureFrame(tester, filename);
    expect(tester.takeException(), isNull);
  }

  Future<void> pumpAlertDetail(
    WidgetTester tester, {
    required Locale locale,
    required String filename,
    Size size = const Size(320, 568),
    double textScale = 2.0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => {
            'family': {'id': 'fam-1', 'name': 'Sample Family'},
            'children': [
              {'id': 'child-1', 'displayName': 'Alex', 'devices': []},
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
            nowProvider: () => DateTime.utc(2026, 12, 13, 1, 10),
          ),
        ),
        GoRoute(
          path: '/alerts',
          builder: (_, __) => const Scaffold(body: Text('ALERTS')),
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
            themeMode: ThemeMode.light,
            routerConfig: router,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final l10n = lookupAppLocalizations(locale);
    expect(find.text(l10n.alertTitleHelplineVisit), findsOneWidget);
    await maybeCaptureFrame(tester, filename);
    expect(tester.takeException(), isNull);
  }

  for (final locale in AppLocalizations.supportedLocales) {
    final lang = locale.languageCode;
    testWidgets('frame alert row $lang light (320x568 @ 2.0x)', (tester) async {
      await pumpAlertRow(
        tester,
        locale: locale,
        filename: '1811-alert-row-$lang-light-320-200.png',
      );
    });
    testWidgets('frame alert detail $lang light (320x568 @ 2.0x)', (tester) async {
      await pumpAlertDetail(
        tester,
        locale: locale,
        filename: '1811-alert-detail-$lang-light-320-200.png',
      );
    });
    testWidgets('frame alert row and detail $lang light (390x844)', (tester) async {
      await pumpAlertRow(
        tester,
        locale: locale,
        filename: '1811-alert-row-$lang-light-390.png',
        size: const Size(390, 844),
        textScale: 1,
      );
      await tester.pumpWidget(const SizedBox());
      await pumpAlertDetail(
        tester,
        locale: locale,
        filename: '1811-alert-detail-$lang-light-390.png',
        size: const Size(390, 844),
        textScale: 1,
      );
    });
  }
}
