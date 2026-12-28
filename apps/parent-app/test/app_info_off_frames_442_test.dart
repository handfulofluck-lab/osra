import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/rules/app_picker.dart';
import 'package:familyshield_parent/features/rules/screen_time_screen.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #442: the notice "Not receiving apps and screen time" on its three pages, for the UI/UX and language Bureaus.
/// English, Arabic and French (the longest text), 360 px at normal text size and 320 px at 200 %.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  final pages = <String, Widget Function()>{
    'screen-time': () => const ScreenTimeScreen(childId: 'child-1'),
    'social': () => const SocialScreen(childId: 'child-1'),
    'picker': () => const AppPicker(childId: 'child-1'),
  };

  for (final code in const ['en', 'ar', 'fr']) {
    for (final narrow in const [false, true]) {
      for (final page in pages.entries) {
        final name = '442-off-${page.key}-$code-${narrow ? '320-200' : '360'}';
        testWidgets('frame: $name', (tester) async {
          tester.view.physicalSize = Size(narrow ? 320 : 360, narrow ? 1600 : 1000) * 3;
          tester.view.devicePixelRatio = 3;
          addTearDown(tester.view.reset);
          tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2.0 : 1.0;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final api = FakeApiClient({
            ...standardRoutes(familyMe: familyMeTwoChildren(alexAppInfoShared: false)),
            'GET /v1/devices/dev-1/apps': (_) => installedAppsPayload(apps: const [], reportedAt: null),
            'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
            'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
            'GET /v1/reports/usage': (_) =>
                {'childId': 'child-1', 'days': 1, 'totalMinutes': 0, 'series': <dynamic>[]},
          });
          await tester.pumpWidget(ProviderScope(
            overrides: [
              apiClientProvider.overrideWithValue(api),
              clockProvider.overrideWithValue(() => DateTime(2026, 12, 11, 14)),
            ],
            child: localizedTestApp(
              RepaintBoundary(key: const ValueKey('frameRoot'), child: page.value()),
              locale: Locale(code),
              theme: withFrameFonts(AppTheme.light),
            ),
          ));
          for (var i = 0; i < 12; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          expect(tester.takeException(), isNull);
          expect(find.text(lookupAppLocalizations(Locale(code)).appInfoOffTitle), findsOneWidget);
          await maybeCaptureFrame(tester, '$name.png');
        });
      }
    }
  }
}
