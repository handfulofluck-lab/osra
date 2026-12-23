// Frames for the UI/UX Bureau: osra#2016, notifications off. Not part of CI: run with
//   flutter test tool/frames/notifications_off_frames_test.dart
// Writes PNGs to build/frames-notifications/. 320 px wide, 200 % text, the whole page in one tall picture.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_done_screen.dart';
import 'package:familyshield_parent/features/settings/permissions_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test/fake_api_client.dart';
import '../../test/frame_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: false,
      kOnboardingStepKey: 'done',
      kOnboardingChildIdKey: 'child-1',
    });
  });

  const required = ['accessibility', 'usage_access', 'overlay', 'device_admin', 'web_filter', 'location', 'private_dns'];
  FakeApiClient api() => FakeApiClient(standardRoutes(familyMe: {
        ...familyMeTwoChildren(),
        'children': [
          {'id': 'child-1', 'familyId': 'fam-1', 'displayName': 'Alex', 'birthYear': 2014},
        ],
        'devices': [
          {
            'id': 'dev-1',
            'childId': 'child-1',
            'platform': 'android',
            'model': 'Galaxy S23',
            'osVersion': '15',
            'status': 'online',
            'batteryPct': 80,
            'capabilities': {
              'client': {'app': 'child-android', 'flavour': 'play'},
              'grants': {for (final g in required) g: 'granted', 'notifications': 'missing'},
            },
            'setup': {
              'reportedAt': DateTime.now().toUtc().toIso8601String(),
              'stale': false,
              'features': {'lock_screen': 'ready', 'web_filter': 'ready'},
              'missing': ['notifications'],
              'notificationsOffSince': '2026-12-23T08:00:00.000Z',
            },
          },
        ],
      }));

  final alert = Alert(
    id: 'alert-1',
    childId: 'child-1',
    deviceId: 'dev-1',
    severity: 'warning',
    category: 'tamper',
    title: 'Notifications off',
    body: 'OSRA notifications are turned off on this phone.',
    acknowledged: false,
    createdAt: DateTime.utc(2026, 12, 23, 8, 0),
    metadata: const {'type': 'notifications_off'},
  );

  final pages = <String, (Widget Function(), double)>{
    'child-page': (() => const PermissionsScreen(), 1500),
    'alert': (() => AlertDetailScreen(alertId: 'alert-1', initialAlert: alert, nowProvider: () => DateTime.utc(2026, 12, 23, 9)), 1500),
    'setup': (() => const SetupDoneScreen(liveRefreshInterval: Duration.zero), 2600),
  };

  for (final locale in const [Locale('en'), Locale('ar')]) {
    for (final MapEntry(key: name, value: (page, height)) in pages.entries) {
      testWidgets('$name ${locale.languageCode}', (tester) async {
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = Size(640, height * 2);
        addTearDown(tester.view.reset);
        final key = GlobalKey();
        await tester.pumpWidget(ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api())],
          child: MaterialApp.router(
            debugShowCheckedModeBanner: false,
            theme: withFrameFonts(AppTheme.light),
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
              child: RepaintBoundary(key: key, child: child!),
            ),
            routerConfig: GoRouter(routes: [GoRoute(path: '/', builder: (_, __) => page())]),
          ),
        ));
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final out = File('build/frames-notifications/${locale.languageCode}-$name.png');
          out.parent.createSync(recursive: true);
          out.writeAsBytesSync(bytes!.buffer.asUint8List());
        });
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
