import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/settings/change_password_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #716 review frames: the Change password screen in three states, light and dark, English and Arabic.
/// Set `OSRA_FRAME_DIR` to write the PNG files; without it the rows only check that each state renders.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({'jwt': 'old-jwt', 'refresh': 'old-refresh'});
    SharedPreferences.setMockInitialValues({});
  });

  // (state, width, height, text scale). The last row is the worst case: the longest sentence on the narrowest
  // phone at 200 % text. The scale is applied here, through MediaQuery, so the file name cannot lie about it.
  const variants = <(String, double, double, double)>[
    ('plain', 390, 844, 1),
    ('two-step', 390, 844, 1),
    ('recovery-code-needed', 390, 844, 1),
    ('recovery-code-needed', 320, 2200, 2),
  ];
  for (final (state, width, height, scale) in variants) {
    for (final dark in [false, true]) {
      for (final locale in const [Locale('en'), Locale('ar')]) {
        final size = scale == 1 ? '' : '-${width.toInt()}-${(scale * 100).toInt()}';
        final name = 'change-password-$state$size-${locale.languageCode}-${dark ? 'dark' : 'light'}.png';
        testWidgets('frame $name', (tester) async {
          tester.view.physicalSize = Size(width, height);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final me = familyMeTwoChildren();
          (me['parent'] as Map<String, dynamic>)['mfaEnabled'] = state != 'plain';
          final client = FakeApiClient({
            ...standardRoutes(familyMe: me),
            'POST /v1/auth/password': (_) => state == 'recovery-code-needed'
                ? const FakeHttpError(401, {'error': 'mfa_recovery_code_required'})
                : {'ok': true, 'token': 'new-jwt', 'refreshToken': 'new-refresh'},
          });
          await tester.pumpWidget(ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(client)],
            child: RepaintBoundary(
              key: const ValueKey('frameRoot'),
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                locale: locale,
                theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                builder: (context, inner) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
                  child: inner!,
                ),
                home: const ChangePasswordScreen(),
              ),
            ),
          ));
          await tester.pumpAndSettle();
          if (state == 'recovery-code-needed') {
            await tester.enterText(find.byKey(const ValueKey('cpCurrent')), 'old-password-1');
            await tester.enterText(find.byKey(const ValueKey('cpNew')), 'brand-new-password');
            await tester.enterText(find.byKey(const ValueKey('cpAgain')), 'brand-new-password');
            await tester.enterText(find.byKey(const ValueKey('cpCode')), '123456');
            await tester.pump();
            await tester.tap(find.byKey(const ValueKey('cpSubmit')));
            await tester.pumpAndSettle();
            expect(find.byKey(const ValueKey('cpOpenTwoStep')), findsOneWidget);
          }
          // The scale really is in force: the intro's text scaler reports it.
          expect(
            MediaQuery.textScalerOf(tester.element(find.byKey(const ValueKey('cpIntro')))).scale(10),
            10 * scale,
          );
          expect(tester.takeException(), isNull);
          expect(find.byKey(const ValueKey('cpSubmit')), findsOneWidget);
          await maybeCaptureFrame(tester, name);
        });
      }
    }
  }
}
