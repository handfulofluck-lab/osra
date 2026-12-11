import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1293 frames for the UI/UX Bureau: the command snackbar on the child page in its three states
/// (queued, confirmed, failed), EN and AR, light and dark, at 390 and at 320 with 200% text.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  const keys = {
    'queued': 'commandSnackQueued',
    'confirmed': 'commandSnackConfirmed',
    'failed': 'commandSnackFailed',
  };
  const statuses = {'queued': 'pending', 'confirmed': 'acked', 'failed': 'failed'};

  for (final state in keys.keys) {
    for (final locale in [const Locale('en'), const Locale('ar')]) {
      for (final dark in [false, true]) {
        for (final narrow in [false, true]) {
          final name = '$state-${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';
          testWidgets('#1293 frame $name', (tester) async {
            tester.view.physicalSize = narrow ? const Size(320, 1000) : const Size(390, 844);
            tester.view.devicePixelRatio = 1;
            tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
            addTearDown(() {
              tester.view.resetPhysicalSize();
              tester.view.resetDevicePixelRatio();
              tester.platformDispatcher.clearTextScaleFactorTestValue();
            });
            var status = 'pending';
            final api = FakeApiClient({
              ...standardRoutes(),
              'POST /v1/devices/dev-1/command': (_) => {'published': true, 'status': 'pending', 'id': 'cmd-1'},
              'GET /v1/devices/dev-1/commands/history': (_) => {
                    'items': [commandJson('cmd-1', 'lock', status, DateTime.utc(2026, 12, 11, 14))],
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
                builder: (_, child) => RepaintBoundary(key: const ValueKey('frameRoot'), child: child),
                home: const ChildDetailScreen(childId: 'child-1'),
              ),
            ));
            await tester.pumpAndSettle();
            final lock = find.byKey(const ValueKey('deviceAction-lock-dev-1'));
            await tester.ensureVisible(lock);
            await tester.pumpAndSettle();
            await tester.tap(lock);
            for (var i = 0; i < 10; i++) {
              await tester.pump(const Duration(milliseconds: 50));
            }
            if (state != 'queued') {
              status = statuses[state]!;
              ProviderScope.containerOf(tester.element(find.byType(ChildDetailScreen)))
                  .invalidate(deviceCommandHistoryProvider('dev-1'));
              for (var i = 0; i < 10; i++) {
                await tester.pump(const Duration(milliseconds: 50));
              }
            }
            await tester.pump(const Duration(milliseconds: 400)); // the snackbar's entrance

            expect(
              find.descendant(of: find.byType(SnackBar), matching: find.byKey(ValueKey(keys[state]!))),
              findsOneWidget,
            );
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, '1293-$name.png');
          });
        }
      }
    }
  }
}
