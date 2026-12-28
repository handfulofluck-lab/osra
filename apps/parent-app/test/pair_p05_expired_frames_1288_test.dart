import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_qr_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1288 frames for the UI/UX Bureau: P-05 with a dead code (the server answered 404), in EN and AR,
/// light and dark, at 390 and at 320 with 200% text. Each row asserts the state it draws.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  for (final locale in [const Locale('en'), const Locale('ar')]) {
    for (final dark in [false, true]) {
      for (final narrow in [false, true]) {
        final name = 'expired-${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';
        testWidgets('#1288 frame $name', (tester) async {
          tester.view.physicalSize = narrow ? const Size(320, 1400) : const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
            tester.platformDispatcher.clearTextScaleFactorTestValue();
          });
          final now = DateTime(2026, 11, 28, 12, 0);
          final api = FakeApiClient({
            ...standardRoutes(),
            'POST /v1/devices/pair': (_) => {
                  'code': '482913',
                  'expiresAt': now.add(const Duration(minutes: 10)).toUtc().toIso8601String(),
                },
            'GET /v1/devices/pair/482913/claim': (_) =>
                const FakeHttpError(404, {'error': 'invalid_or_expired_code'}),
          });
          await tester.pumpWidget(ProviderScope(
            overrides: [
              apiClientProvider.overrideWithValue(api),
              p05PairEnabledProvider.overrideWithValue(true),
            ],
            child: MaterialApp(
              locale: locale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: withFrameFonts(AppTheme.light),
              darkTheme: withFrameFonts(AppTheme.dark),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
              builder: (_, child) => RepaintBoundary(key: const ValueKey('frameRoot'), child: child),
              home: PairingQrScreen(childId: 'child-1', childName: 'Alex', clock: () => now),
            ),
          ));
          await tester.pump();
          await tester.pump(const Duration(seconds: 2));
          await tester.pump(const Duration(milliseconds: 50));

          final l10n = lookupAppLocalizations(locale);
          expect(find.text(l10n.pairP05CodeExpired), findsOneWidget);
          expect(find.byKey(const ValueKey('p05PollErrorCard')), findsNothing);
          expect(find.text(l10n.errorNoConnection), findsNothing);
          expect(find.byKey(const ValueKey('p05NewCodeButton')), findsOneWidget);
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, '1288-$name.png');
        });
      }
    }
  }
}
