import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/rules/screen_time_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #1677 (UI/UX Bureau, Claude 22:10): the frames the Bureau reviews for P-10 after the four fixes.
///
/// Two states per variant, because they are the two the fixes changed: a limited day (the switch off,
/// steppers live) and a stored `kNoLimitMinutes` (the switch on, steppers greyed, ring reads No limit).
/// EN and AR, light and dark, 390/100 % and 320/200 % — eight frames per state.
/// #1960 added the states for a limit lifted today and for recorded time that isn't available.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Map<String, dynamic> rules({required int daily, required int weekend}) {
    final r = ruleSetPayload('child-1');
    r['screenTime'] = {
      ...(r['screenTime'] as Map<String, dynamic>),
      'dailyLimitMinutes': daily,
      'weekendLimitMinutes': weekend,
    };
    return r;
  }

  final states = <String, ({int daily, int weekend})>{
    'limited': (daily: 120, weekend: 240),
    'nolimit': (daily: 1440, weekend: 1440),
    // Claude 23:01 point 2: the weekend is its own limit, so this state must show school days at
    // No limit and the weekend at 2 h with its own switch off.
    'mixed': (daily: 1440, weekend: 120),
    // Bureau 23:50: the ring after a rest-of-today grant, which is the one thing the other frames
    // cannot show.
    'granted': (daily: 120, weekend: 240),
    // #1960: the limit lifted for the rest of today, and recorded time from a day that has passed.
    'restoftoday': (daily: 120, weekend: 240),
    'unavailable': (daily: 120, weekend: 240),
  };

  // Alex, with recorded time dated yesterday in the family's own calendar.
  Map<String, dynamic> staleFamily() {
    final me = familyMeTwoChildren();
    me['children'] = [
      for (final child in me['children'] as List)
        {...(child as Map<String, dynamic>), 'screenTimeUsageDay': '2026-12-10'},
    ];
    return me;
  }

  for (final locale in const [Locale('en'), Locale('ar')]) {
    for (final dark in const [false, true]) {
      for (final narrow in const [false, true]) {
        for (final entry in states.entries) {
          final suffix = '${entry.key}-${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';
          testWidgets('frame: p10-$suffix', (tester) async {
            tester.view.physicalSize = Size(narrow ? 320 : 390, 2400) * 3;
            tester.view.devicePixelRatio = 3;
            addTearDown(tester.view.reset);
            // The "320-200" frames are at 200 % text; without this they were drawn at 100 %.
            tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2.0 : 1.0;
            addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
            final api = FakeApiClient({
              ...standardRoutes(familyMe: entry.key == 'unavailable' ? staleFamily() : null),
              'GET /v1/rules/child-1': (_) => rules(daily: entry.value.daily, weekend: entry.value.weekend),
              'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
              'GET /v1/devices/dev-1/commands/history': (_) => {
                    'items': entry.key == 'granted' || entry.key == 'restoftoday'
                        ? [
                            {
                              'id': 'cmd-30',
                              'type': 'bonus_time',
                              'status': 'acked',
                              'payload': {'minutes': entry.key == 'granted' ? 30 : 1440},
                              'createdAt': '2026-12-11T09:00:00.000Z',
                              'ackedAt': '2026-12-11T09:00:00.000Z',
                            }
                          ]
                        : <dynamic>[],
                  },
              'GET /v1/reports/usage': (_) => {
                    'childId': 'child-1',
                    'days': 1,
                    'totalMinutes': 75,
                    'series': [
                      {'day': '2026-12-11', 'minutes': 75, 'apps': <dynamic>[]},
                    ],
                  },
            });
            await tester.pumpWidget(ProviderScope(
              overrides: [
                apiClientProvider.overrideWithValue(api),
                clockProvider.overrideWithValue(() => DateTime(2026, 12, 11, 14)),
              ],
              child: localizedTestApp(
                RepaintBoundary(
                  key: const ValueKey('frameRoot'),
                  child: const ScreenTimeScreen(childId: 'child-1'),
                ),
                locale: locale,
                textDirection: locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr,
                theme: withFrameFonts(AppTheme.light),
                darkTheme: withFrameFonts(AppTheme.dark),
                themeMode: dark ? ThemeMode.dark : ThemeMode.light,
              ),
            ));
            for (var i = 0; i < 12; i++) {
              await tester.pump(const Duration(milliseconds: 50));
            }
            expect(tester.takeException(), isNull);
            expect(find.byKey(const ValueKey('screenTimeNoLimit-schoolDays')), findsOneWidget);
            await maybeCaptureFrame(tester, 'p10-$suffix.png');
          });
        }
      }
    }
  }
}
