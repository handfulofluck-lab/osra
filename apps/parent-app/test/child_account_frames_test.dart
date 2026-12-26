// The child's account on a Windows computer: the setup list on the child's page, in English and Arabic, light and
// dark, at normal and at 200 % text. Every run checks that nothing overflows. To save the pictures for the Bureaus:
//   OSRA_FRAME_DIR=build/frames-account flutter test test/child_account_frames_test.dart
import 'package:familyshield_parent/features/settings/permissions_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: false,
      kOnboardingStepKey: 'done',
      kOnboardingChildIdKey: 'child-1',
    });
  });

  FakeApiClient api(String childAccount) => FakeApiClient(standardRoutes(familyMe: {
        ...familyMeTwoChildren(),
        'children': [
          {'id': 'child-1', 'familyId': 'fam-1', 'displayName': 'Alex', 'birthYear': 2014},
        ],
        'devices': [
          {
            'id': 'dev-1',
            'childId': 'child-1',
            'platform': 'windows',
            'model': "Alex's laptop",
            'osVersion': '11',
            'status': 'online',
            'setup': {
              'reportedAt': DateTime.now().toUtc().toIso8601String(),
              'stale': false,
              'features': {'lock_screen': 'ready', 'app_blocking': 'ready', 'web_filter': 'degraded', 'child_account_admin': 'unavailable'},
              'missing': <String>[],
              'childAccount': childAccount,
            },
          },
        ],
      }));

  for (final locale in const [Locale('en'), Locale('ar')]) {
    for (final dark in const [false, true]) {
      for (final (name, scale, height) in const [('not_named', 1.0, 700.0), ('no_answer', 1.0, 700.0), ('not_named', 2.0, 1300.0), ('no_answer', 2.0, 1300.0)]) {
        final frame = '${locale.languageCode}-$name${scale > 1 ? '-large' : ''}${dark ? '-dark' : ''}';
        testWidgets(frame, (tester) async {
          tester.view.devicePixelRatio = 2;
          tester.view.physicalSize = Size(scale > 1 ? 640 : 780, height * 2);
          addTearDown(tester.view.reset);
          await tester.pumpWidget(ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api(name))],
            child: MaterialApp.router(
              debugShowCheckedModeBanner: false,
              theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
              locale: locale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
                child: RepaintBoundary(key: const ValueKey('frameRoot'), child: child!),
              ),
              routerConfig: GoRouter(routes: [GoRoute(path: '/', builder: (_, __) => const PermissionsScreen())]),
            ),
          ));
          for (var i = 0; i < 20; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, '$frame.png');
          await tester.pumpWidget(const SizedBox());
        });
      }
    }
  }
}
