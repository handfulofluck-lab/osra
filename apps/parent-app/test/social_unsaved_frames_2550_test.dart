import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #2550 frames for the UI/UX Bureau: "Save monitoring" greyed out, and the question, in English and Arabic.
void main() {
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'social_new_apps_banner_dismissed_v1': true});
  });

  for (final state in ['save-greyed-out', 'question']) {
    for (final language in ['en', 'ar']) {
      for (final (size, dark, scale) in [
        (const Size(390, 844), false, 1.0),
        (const Size(390, 844), true, 1.0),
        (const Size(320, 700), false, 2.0),
      ]) {
        final name = '$state-$language-${dark ? 'dark' : 'light'}-${size.width.round()}${scale > 1 ? '-200' : ''}';
        testWidgets('#2550 frame $name', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(() {
            tester.view.reset();
            tester.platformDispatcher.clearTextScaleFactorTestValue();
          });
          await tester.pumpWidget(ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(FakeApiClient(standardRoutes()))],
            child: MaterialApp(
              locale: Locale(language),
              debugShowCheckedModeBanner: false,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: withFrameFonts(AppTheme.light),
              darkTheme: withFrameFonts(AppTheme.dark),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
              builder: (_, child) => RepaintBoundary(key: const ValueKey('frameRoot'), child: child),
              home: const SocialScreen(childId: 'child-1'),
            ),
          ));
          await tester.pumpAndSettle();
          final save = find.byKey(const ValueKey('socialSaveMonitoring'));
          final search = find.byKey(const ValueKey('socialInAppSearchSwitch'));
          await tester.scrollUntilVisible(save, 100, scrollable: find.byType(Scrollable).first);
          await tester.pumpAndSettle();
          expect(tester.widget<FilledButton>(save).onPressed, isNull);
          if (state == 'question') {
            await tester.ensureVisible(search);
            await tester.pumpAndSettle();
            await tester.tap(search);
            await tester.pumpAndSettle();
            expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
            expect(find.byKey(const ValueKey('rules-discard-dialog')), findsOneWidget);
          }
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, '2550-$name.png');
        });
      }
    }
  }
}
