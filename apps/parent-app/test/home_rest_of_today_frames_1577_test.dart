import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geocoding/geocoding.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/map/child_location_view.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1577 / #1703 (UI/UX Bureau): 8 frames of the Home card showing the full-width
/// "Rest of today" extra below the four duration extras.
///
/// EN and AR, light and dark, 390 at 100 % and 320 with text really at 200 %.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
  });

  final weekdayNow = DateTime.utc(2026, 11, 26, 12, 30);

  for (final locale in const [Locale('en'), Locale('ar')]) {
    for (final dark in const [false, true]) {
      for (final narrow in const [false, true]) {
        final suffix =
            '${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';
        testWidgets('#1703 frame: home-rest-of-today-$suffix', (tester) async {
          final logicalSize = narrow ? const Size(320, 1100) : const Size(390, 844);
          tester.view.physicalSize = logicalSize * 2;
          tester.view.devicePixelRatio = 2;
          tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2.0 : 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
            tester.platformDispatcher.clearTextScaleFactorTestValue();
          });

          final baseFamily = familyMeTwoChildren(
            alexName: locale.languageCode == 'ar' ? 'محمد مصطفى' : 'Alex',
          );
          final singleChildFamily = {
            ...baseFamily,
            'children': [(baseFamily['children'] as List).first],
          };
          final api = FakeApiClient({
            ...standardRoutes(familyMe: singleChildFamily),
            'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
            'GET /v1/location/child-1/latest': (_) => {
                  'latest': {
                    'lat': 25.1124,
                    'lng': 55.1980,
                    'accuracyMeters': 18.0,
                    'timestamp':
                        weekdayNow.subtract(const Duration(minutes: 4)).toIso8601String(),
                    'recordedAt':
                        weekdayNow.subtract(const Duration(minutes: 4)).toIso8601String(),
                  },
                },
          });

          final router = GoRouter(
            initialLocation: '/',
            routes: [
              GoRoute(path: '/', builder: (_, __) => const DashboardScreen()),
            ],
          );

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                apiClientProvider.overrideWithValue(api),
                p07HomeEnabledProvider.overrideWithValue(true),
                clockProvider.overrideWithValue(() => weekdayNow),
                placemarkLookupProvider.overrideWithValue(
                  (lat, lng, loc) async => [
                    Placemark(
                      subLocality: loc.languageCode == 'ar' ? 'البرشاء' : 'Al Barsha',
                      locality: loc.languageCode == 'ar' ? 'دبي' : 'Dubai',
                    ),
                  ],
                ),
              ],
              child: RepaintBoundary(
                key: const ValueKey('frameRoot'),
                child: MaterialApp.router(
                  debugShowCheckedModeBanner: false,
                  locale: locale,
                  theme: withFrameFonts(AppTheme.light),
                  darkTheme: withFrameFonts(AppTheme.dark),
                  themeMode: dark ? ThemeMode.dark : ThemeMode.light,
                  localizationsDelegates: AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  routerConfig: router,
                  builder: (context, child) => Directionality(
                    textDirection: locale.languageCode == 'ar'
                        ? TextDirection.rtl
                        : TextDirection.ltr,
                    child: child!,
                  ),
                ),
              ),
            ),
          );

          for (var i = 0; i < 12; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          await tester.pumpAndSettle();

          final tile = find.byKey(const ValueKey('homeActionRestOfToday-child-1'));
          final scrollable = find.descendant(
            of: find.byKey(const ValueKey('p07HomeList')),
            matching: find.byType(Scrollable),
          );
          await tester.scrollUntilVisible(tile, 120, scrollable: scrollable);
          await tester.pumpAndSettle();

          expect(tile, findsOneWidget);
          final tileCtx = tester.element(tile);
          expect(
            MediaQuery.textScalerOf(tileCtx).scale(1.0),
            closeTo(narrow ? 2.0 : 1.0, 0.01),
            reason: '320-200 frames must render with text really at 200%',
          );

          final tileRect = tester.getRect(tile);
          final groupRect = tester.getRect(find.byKey(const ValueKey('homeActionGroup-child-1')));
          expect(tileRect.left, greaterThanOrEqualTo(0));
          expect(tileRect.right, lessThanOrEqualTo(logicalSize.width + 0.5));
          // Mutant: drop `SizedBox(width: double.infinity)` around the Rest of today button
          // and the tile shrinks to its text width instead of spanning the card's action width.
          expect(
            tileRect.width,
            closeTo(groupRect.width, 1.0),
            reason: 'Rest of today must span the full width of the Home card action group',
          );
          expect(
            find.descendant(
              of: tile,
              matching: find.text(lookupAppLocalizations(locale).homeBonusRestOfToday),
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          await maybeCaptureFrame(tester, '1703-home-rest-of-today-$suffix.png');
        });
      }
    }
  }
}
