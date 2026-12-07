import 'dart:io';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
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
import 'test_app.dart';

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

Map<String, dynamic> _familyFixture({
  required bool isAr,
  String? displayName,
}) {
  final base = familyMeTwoChildren();
  final children = [
    for (final c in (base['children'] as List).cast<Map>())
      if (c['id'] == 'child-1')
        {...c, 'displayName': isAr ? 'سارة' : 'Alex'}
      else
        Map<String, dynamic>.from(c),
  ];
  final devices = [
    for (final d in (base['devices'] as List).cast<Map>())
      if (d['id'] == 'dev-1')
        {
          ...d,
          'model': 'Pixel 7a',
          'displayName': displayName,
          'platform': 'android',
          'osVersion': '14',
          'status': 'online',
        }
      else
        Map<String, dynamic>.from(d),
  ];
  return {...base, 'children': children, 'devices': devices};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFontsWithArabicFallback);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> configureViewport(
    WidgetTester tester, {
    required bool compact,
    required bool keyboardUp,
  }) async {
    tester.view.physicalSize =
        compact ? const Size(320, 568) : const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = compact ? 2.0 : 1.0;
    tester.view.viewInsets = keyboardUp
        ? const FakeViewPadding(bottom: 220)
        : FakeViewPadding.zero;
    addTearDown(() {
      tester.view.resetViewInsets();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
  }

  Widget wrapRoot({
    required FakeApiClient api,
    required Widget child,
    required Locale locale,
    required bool dark,
  }) {
    final isAr = locale.languageCode == 'ar';
    return ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: RepaintBoundary(
        key: const ValueKey('frameRoot'),
        child: localizedTestApp(
          child,
          locale: locale,
          theme: withFrameFonts(AppTheme.light),
          darkTheme: withFrameFonts(AppTheme.dark),
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
        ),
      ),
    );
  }

  for (final locale in const [Locale('en'), Locale('ar')]) {
    final isAr = locale.languageCode == 'ar';
    final lang = locale.languageCode;
    final customName = isAr ? 'هاتف المدرسة' : 'Kids tablet';

    for (final dark in const [false, true]) {
      final mode = dark ? 'dark' : 'light';
      for (final compact in const [false, true]) {
        final sizeTag = compact ? '320_200' : '390_100';

        testWidgets('frame $lang $mode $sizeTag menu', (tester) async {
          await configureViewport(tester, compact: compact, keyboardUp: false);
          final api = FakeApiClient({
            ...standardRoutes(),
            'GET /v1/family/me': (_) => _familyFixture(isAr: isAr),
          });
          await tester.pumpWidget(wrapRoot(
            api: api,
            child: const ChildDetailScreen(childId: 'child-1'),
            locale: locale,
            dark: dark,
          ));
          await tester.pumpAndSettle();

          final menuFinder = find.byKey(const ValueKey('deviceActionsMenu-dev-1'));
          await tester.ensureVisible(menuFinder);
          await tester.pumpAndSettle();
          await tester.tap(menuFinder);
          await tester.pumpAndSettle();

          await maybeCaptureFrame(tester, '1574_${lang}_${mode}_${sizeTag}_menu.png');
          expect(tester.takeException(), isNull);
        });

        testWidgets('frame $lang $mode $sizeTag sheet empty-error', (tester) async {
          await configureViewport(tester, compact: compact, keyboardUp: false);
          final api = FakeApiClient({
            ...standardRoutes(),
            'GET /v1/family/me': (_) => _familyFixture(isAr: isAr),
          });
          await tester.pumpWidget(wrapRoot(
            api: api,
            child: const ChildDetailScreen(childId: 'child-1'),
            locale: locale,
            dark: dark,
          ));
          await tester.pumpAndSettle();

          final menuFinder = find.byKey(const ValueKey('deviceActionsMenu-dev-1'));
          await tester.ensureVisible(menuFinder);
          await tester.pumpAndSettle();
          await tester.tap(menuFinder);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('renameDeviceMenuItem-dev-1')));
          await tester.pumpAndSettle();
          tester.view.viewInsets = const FakeViewPadding(bottom: 220);
          await tester.pumpAndSettle();
          await tester.enterText(find.byKey(const ValueKey('renameDeviceTextField')), '');
          await tester.pumpAndSettle();

          await maybeCaptureFrame(tester, '1574_${lang}_${mode}_${sizeTag}_sheet_error.png');
          expect(tester.takeException(), isNull);
        });

        testWidgets('frame $lang $mode $sizeTag sheet filled above keyboard', (tester) async {
          await configureViewport(tester, compact: compact, keyboardUp: false);
          final api = FakeApiClient({
            ...standardRoutes(),
            'GET /v1/family/me': (_) =>
                _familyFixture(isAr: isAr, displayName: isAr ? 'جهاز قديم' : 'Old tablet'),
          });
          await tester.pumpWidget(wrapRoot(
            api: api,
            child: const ChildDetailScreen(childId: 'child-1'),
            locale: locale,
            dark: dark,
          ));
          await tester.pumpAndSettle();

          final menuFinder = find.byKey(const ValueKey('deviceActionsMenu-dev-1'));
          await tester.ensureVisible(menuFinder);
          await tester.pumpAndSettle();
          await tester.tap(menuFinder);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('renameDeviceMenuItem-dev-1')));
          await tester.pumpAndSettle();
          tester.view.viewInsets = const FakeViewPadding(bottom: 220);
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey('renameDeviceTextField')),
            customName,
          );
          await tester.pumpAndSettle();

          final saveFinder = find.byKey(const ValueKey('renameDeviceSaveButton'));
          final saveRect = tester.getRect(saveFinder);
          final visibleBottom = (compact ? 568.0 : 844.0) - 220.0;
          expect(saveRect.bottom, lessThanOrEqualTo(visibleBottom + 1.0));

          await maybeCaptureFrame(tester, '1574_${lang}_${mode}_${sizeTag}_sheet_filled.png');
          expect(tester.takeException(), isNull);
        });

        testWidgets('frame $lang $mode $sizeTag card saved with Undo snackbar', (tester) async {
          await configureViewport(tester, compact: compact, keyboardUp: false);
          String? serverName;
          final api = FakeApiClient({
            ...standardRoutes(),
            'GET /v1/family/me': (_) =>
                _familyFixture(isAr: isAr, displayName: serverName),
            'PATCH /v1/devices/dev-1': (req) {
              serverName = (req.body as Map)['displayName'] as String?;
              return {
                'id': 'dev-1',
                'childId': 'child-1',
                'platform': 'android',
                'model': 'Pixel 7a',
                'displayName': serverName,
                'osVersion': '14',
                'status': 'online',
              };
            },
          });
          await tester.pumpWidget(wrapRoot(
            api: api,
            child: const ChildDetailScreen(childId: 'child-1'),
            locale: locale,
            dark: dark,
          ));
          await tester.pumpAndSettle();

          final menuFinder = find.byKey(const ValueKey('deviceActionsMenu-dev-1'));
          await tester.ensureVisible(menuFinder);
          await tester.pumpAndSettle();
          await tester.tap(menuFinder);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('renameDeviceMenuItem-dev-1')));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey('renameDeviceTextField')),
            customName,
          );
          await tester.pump();
          final saveFinder = find.byKey(const ValueKey('renameDeviceSaveButton'));
          await tester.ensureVisible(saveFinder);
          await tester.pumpAndSettle();
          await tester.tap(saveFinder);
          await tester.pumpAndSettle();

          await maybeCaptureFrame(tester, '1574_${lang}_${mode}_${sizeTag}_saved_undo.png');
          expect(tester.takeException(), isNull);
        });

        testWidgets('frame $lang $mode $sizeTag alert header', (tester) async {
          await configureViewport(tester, compact: compact, keyboardUp: false);
          final api = FakeApiClient({
            ...standardRoutes(),
            'GET /v1/family/me': (_) =>
                _familyFixture(isAr: isAr, displayName: customName),
          });
          final alert = Alert(
            id: 'alert-1574',
            childId: 'child-1',
            deviceId: 'dev-1',
            category: 'device_restarted',
            severity: 'warning',
            title: 'Device restarted',
            body: '$customName restarted at 14:00 and was back after 5 minutes.',
            metadata: {
              'bodyKey': 'alertBodyDeviceRestarted',
              'bodyParams': {
                'model': customName,
                'bootedAt': '2026-12-07T10:00:00.000Z',
                'gapMinutes': 5,
                'timeZone': 'Asia/Dubai',
              },
            },
            createdAt: DateTime.utc(2026, 12, 7, 10, 0),
          );
          await tester.pumpWidget(wrapRoot(
            api: api,
            child: AlertDetailScreen(
              alertId: alert.id,
              initialAlert: alert,
              nowProvider: () => DateTime.utc(2026, 12, 7, 10, 15),
            ),
            locale: locale,
            dark: dark,
          ));
          await tester.pumpAndSettle();

          await maybeCaptureFrame(tester, '1574_${lang}_${mode}_${sizeTag}_alert_header.png');
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
