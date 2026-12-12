import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/time_request_actions.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #1787: an iPhone's daily-limit time request, as the parent sees it, with the grant controls the Android
/// request already had. Light and dark, English and Arabic, card and detail, at 390 px.
const _now = '2026-11-26T16:00:00Z';
const _request = <String, dynamic>{
  'id': 'frame-ios-request',
  'childId': 'child-1',
  'deviceId': 'dev-1',
  'category': 'app_blocked',
  'severity': 'info',
  'createdAt': '2026-11-26T15:00:00Z',
  'metadata': {'requestType': 'time', 'reason': 'daily_limit', 'minutes': 15},
};

Map<String, dynamic> _iphoneFamily() {
  final family = familyMeTwoChildren(alexModel: 'iPhone 13');
  return {
    ...family,
    'devices': [
      for (final d in (family['devices'] as List).cast<Map<String, dynamic>>())
        d['id'] == 'dev-1'
            ? {
                ...d,
                'platform': 'ios',
                'setup': {
                  'reportedAt': _now,
                  'features': {'screen_time': 'ready'},
                },
              }
            : d,
    ],
  };
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final language in ['en', 'ar']) {
    for (final dark in [false, true]) {
      for (final detail in [false, true]) {
        final theme = dark ? 'dark' : 'light';
        final view = detail ? 'detail' : 'card';
        testWidgets('iPhone $view pending $language $theme 390', (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          await tester.runAsync(loadFrameFonts);
          final alert = Alert.fromJson(_request);
          final api = FakeApiClient(
              standardRoutes(familyMe: _iphoneFamily(), alerts: [_request]));
          await tester.pumpWidget(ProviderScope(
            overrides: [
              apiClientProvider.overrideWithValue(api),
              clockProvider.overrideWithValue(() => DateTime.parse(_now)),
            ],
            child: localizedTestApp(
              RepaintBoundary(
                key: const ValueKey('frameRoot'),
                child: detail
                    ? AlertDetailScreen(
                        alertId: alert.id,
                        initialAlert: alert,
                        nowProvider: () => DateTime.parse(_now),
                      )
                    : Scaffold(
                        body: SingleChildScrollView(
                            child: AlertTile(alert: alert))),
              ),
              locale: Locale(language),
              textDirection:
                  language == 'ar' ? TextDirection.rtl : TextDirection.ltr,
              theme: withFrameFonts(AppTheme.light),
              darkTheme: withFrameFonts(AppTheme.dark),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            ),
          ));
          for (var frame = 0; frame < 8; frame++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          for (final action in ['grant-15', 'grant-30', 'grant-60', 'decline']) {
            final button = find.byKey(ValueKey('time-request-$action'));
            if (timeRequestActionsEnabled) {
              expect(button, findsOneWidget);
              final hitTarget = tester.getSize(button);
              expect(hitTarget.width, greaterThanOrEqualTo(48));
              expect(hitTarget.height, greaterThanOrEqualTo(48));
            } else {
              expect(button, findsNothing);
            }
          }
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(
              tester, 'p20-ios-$view-pending-$language-$theme-390.png');
        });
      }
    }
  }
}
