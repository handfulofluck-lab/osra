import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  for (final locale in [const Locale('en'), const Locale('ar')]) {
    for (final dark in [false, true]) {
      final variant =
          '${locale.languageCode}-${dark ? 'dark' : 'light'}-320-200';
      testWidgets(
          '#1808 Screen Time help fits on the card and toast ($variant)',
          (tester) async {
        tester.view.physicalSize = const Size(320, 1000);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });

        final api = FakeApiClient({
          ...standardRoutes(
            familyMe: familyMeTwoChildren(
                alexPlatform: 'ios', alexModel: 'iPhone 13'),
          ),
          'GET /v1/devices/dev-1/commands/history': (_) => {
                'items': [
                  commandJson('lock-update', 'lock', 'failed',
                      DateTime.utc(2026, 12, 13, 6),
                      result: const {'reason': 'lock_screen_unavailable'}),
                ],
              },
          'POST /v1/devices/dev-1/command': (_) => {
                'status': 'failed',
                'reason': 'lock_screen_unavailable',
              },
        });
        await tester.pumpWidget(ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: withFrameFonts(AppTheme.light),
            darkTheme: withFrameFonts(AppTheme.dark),
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            builder: (_, child) =>
                RepaintBoundary(key: const ValueKey('frameRoot'), child: child),
            home: const ChildDetailScreen(childId: 'child-1'),
          ),
        ));
        await tester.pumpAndSettle();

        final help = lookupAppLocalizations(locale).commandRefusedLockScreenIos;
        final cardHelp = find.text(help);
        expect(cardHelp, findsOneWidget);
          await Scrollable.ensureVisible(tester.element(cardHelp),
              alignment: 0.51);
        await tester.pumpAndSettle();
        expect(tester.widget<Text>(cardHelp).maxLines, isNull);
        await maybeCaptureFrame(tester, 'iphone-card-$variant.png');

        final lock = find.byKey(const ValueKey('deviceAction-lock-dev-1'));
        await tester.ensureVisible(lock);
        await tester.pumpAndSettle();
        await tester.tap(lock);
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pump(const Duration(milliseconds: 400));
        expect(
            find.descendant(
                of: find.byType(SnackBar), matching: find.text(help)),
            findsOneWidget);
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(tester, 'iphone-toast-$variant.png');
      });
    }
  }
}
