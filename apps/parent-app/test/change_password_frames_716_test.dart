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

  for (final state in const ['plain', 'two-step', 'recovery-code-needed']) {
    for (final dark in [false, true]) {
      for (final locale in const [Locale('en'), Locale('ar')]) {
        final name = 'change-password-$state-${locale.languageCode}-${dark ? 'dark' : 'light'}.png';
        testWidgets('frame $name', (tester) async {
          tester.view.physicalSize = const Size(390, 844);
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
          expect(tester.takeException(), isNull);
          expect(find.byKey(const ValueKey('cpSubmit')), findsOneWidget);
          await maybeCaptureFrame(tester, name);
        });
      }
    }
  }
}
