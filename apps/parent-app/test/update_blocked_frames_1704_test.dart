import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #1704 (UI/UX Bureau): Parent alert detail and P-14 alerts list frames for `update_blocked`
/// (MIUI/OEM blocked Child Full auto-update).
///
/// Captures 5 frames when `OSRA_FRAME_DIR` is set:
/// 1. Detail EN light 390 (1.0x text scale)
/// 2. Detail AR dark 320 (2.0x text scale)
/// 3. Alerts list EN light 390 (1.0x text scale)
/// 4. Alerts list AR dark 320 (2.0x text scale)
/// 5. Alerts list TR light 390 with a long child name (title wrap check)
///
/// Mutant: drop `update_blocked` branch in `alertTitleFor` or `alertBodyUpdateBlocked` in
/// `formatGeneralAlertBody` -> localized title/body assertions fail on every frame.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Map<String, dynamic> alertJson(String childName) => {
        'id': 'alert-blk-1704',
        'childId': 'child-1',
        'deviceId': 'dev-1',
        'severity': 'warning',
        'category': 'update_declined',
        'title': "OSRA update needed on $childName's phone",
        'body':
            'The phone could not update OSRA by itself. Open OSRA on that phone and tap the update notice to install it.',
        'metadata': {
          'type': 'update_blocked',
          'targetBuild': 1788,
          'reason': 'system_blocked',
          'bodyKey': 'alertBodyUpdateBlocked',
          'bodyParams': {'childName': childName},
        },
        'createdAt': DateTime.utc(2026, 12, 12, 7, 45).toIso8601String(),
        'acknowledged': false,
      };

  Alert alertModel(String childName) => Alert.fromJson(alertJson(childName));

  Future<void> pumpFrame({
    required WidgetTester tester,
    required Widget child,
    required Locale locale,
    required bool dark,
    required bool narrow200,
    required FakeApiClient api,
  }) async {
    tester.view.physicalSize =
        narrow200 ? const Size(320, 1400) : const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = narrow200 ? 2 : 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(
          RepaintBoundary(
            key: const ValueKey('frameRoot'),
            child: child,
          ),
          locale: locale,
          textDirection:
              locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr,
          theme: withFrameFonts(AppTheme.light),
          darkTheme: withFrameFonts(AppTheme.dark),
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  final detailSpecs = [
    (
      name: '1704-detail-en-light-390',
      locale: const Locale('en'),
      dark: false,
      narrow200: false,
      childName: 'Sara',
    ),
    (
      name: '1704-detail-ar-dark-320-200',
      locale: const Locale('ar'),
      dark: true,
      narrow200: true,
      childName: 'سارة',
    ),
  ];

  for (final spec in detailSpecs) {
    testWidgets('#1704 detail frame ${spec.name}', (tester) async {
      final alert = alertModel(spec.childName);
      final api = FakeApiClient(standardRoutes(
        familyMe: familyMeTwoChildren(alexName: spec.childName),
        alerts: [alertJson(spec.childName)],
      ));
      await pumpFrame(
        tester: tester,
        child: AlertDetailScreen(
          alertId: alert.id,
          initialAlert: alert,
          nowProvider: () => DateTime(2026, 12, 12, 12, 5),
        ),
        locale: spec.locale,
        dark: spec.dark,
        narrow200: spec.narrow200,
        api: api,
      );

      final l10n = lookupAppLocalizations(spec.locale);
      final expectedTitle =
          l10n.alertTitleUpdateBlocked(firstStrongIsolate(spec.childName));
      expect(find.byKey(const ValueKey('alertDetailGeneralScroll')),
          findsOneWidget);
      expect(find.text(expectedTitle, skipOffstage: false), findsAtLeastNWidgets(1));
      expect(find.text(l10n.alertBodyUpdateBlockedVersioned(ltrIsolate('1788')), skipOffstage: false),
          findsAtLeastNWidgets(1));
      expect(tester.takeException(), isNull);
      await maybeCaptureFrame(tester, '${spec.name}.png');
    });
  }

  final listSpecs = [
    (
      name: '1704-list-en-light-390',
      locale: const Locale('en'),
      dark: false,
      narrow200: false,
      childName: 'Sara',
    ),
    (
      name: '1704-list-ar-dark-320-200',
      locale: const Locale('ar'),
      dark: true,
      narrow200: true,
      childName: 'سارة',
    ),
    (
      name: '1704-list-tr-light-390-long-name',
      locale: const Locale('tr'),
      dark: false,
      narrow200: false,
      childName: 'Abdurrahman Mustafa',
    ),
  ];

  for (final spec in listSpecs) {
    testWidgets('#1704 list frame ${spec.name}', (tester) async {
      final api = FakeApiClient(standardRoutes(
        familyMe: familyMeTwoChildren(alexName: spec.childName),
        alerts: [alertJson(spec.childName)],
      ));
      await pumpFrame(
        tester: tester,
        child: AlertsP14Screen(
          nowProvider: () => DateTime(2026, 12, 12, 12, 5),
          liveRefreshInterval: Duration.zero,
        ),
        locale: spec.locale,
        dark: spec.dark,
        narrow200: spec.narrow200,
        api: api,
      );

      final l10n = lookupAppLocalizations(spec.locale);
      final expectedTitle =
          l10n.alertTitleUpdateBlocked(firstStrongIsolate(spec.childName));
      expect(find.text(expectedTitle, skipOffstage: false), findsAtLeastNWidgets(1));
      expect(find.text(l10n.alertBodyUpdateBlockedVersioned(ltrIsolate('1788')), skipOffstage: false),
          findsAtLeastNWidgets(1));
      expect(tester.takeException(), isNull);
      await maybeCaptureFrame(tester, '${spec.name}.png');
    });
  }
}
