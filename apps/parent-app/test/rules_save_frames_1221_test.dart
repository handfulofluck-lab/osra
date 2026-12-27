import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'rules_editor_dirty.dart';
import 'rules_sections.dart';

/// #1221 frames for the UI/UX Bureau: Save disabled, Save enabled and the leave prompt, in EN and AR,
/// light and dark, at 390 and at 320 with 200% text. Each row also asserts the state it draws.
///
/// Mutant: make "Leave anyway" the filled button and the dialog rows fail (Stay is the default action).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  for (final state in ['save-disabled', 'save-enabled', 'leave-dialog']) {
    for (final locale in [const Locale('en'), const Locale('ar')]) {
      for (final dark in [false, true]) {
        for (final narrow in [false, true]) {
          final name = '$state-${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';
          testWidgets('#1221 frame $name', (tester) async {
            tester.view.physicalSize = narrow ? const Size(320, 1000) : const Size(390, 844);
            tester.view.devicePixelRatio = 1;
            tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
            addTearDown(() {
              tester.view.resetPhysicalSize();
              tester.view.resetDevicePixelRatio();
              tester.platformDispatcher.clearTextScaleFactorTestValue();
            });
            final api = FakeApiClient({
              ...standardRoutes(),
              'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
            });
            await tester.pumpWidget(ProviderScope(
              overrides: [apiClientProvider.overrideWithValue(api)],
              // The boundary wraps the whole Navigator, so the dialog's route is in the frame too.
              child: MaterialApp(
                locale: locale,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                theme: withFrameFonts(AppTheme.light),
                darkTheme: withFrameFonts(AppTheme.dark),
                themeMode: dark ? ThemeMode.dark : ThemeMode.light,
                builder: (_, child) => RepaintBoundary(key: const ValueKey('frameRoot'), child: child),
                home: const RulesEditorScreen(childId: 'child-1'),
              ),
            ));
            await tester.pumpAndSettle();

            final save = find.byKey(const ValueKey('rules-save-button'));
            if (state == 'save-disabled') {
              expect(tester.widget<FilledButton>(save).onPressed, isNull);
            } else {
              await dirtyRulesDraft(tester);
              expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
            }
            if (state == 'leave-dialog') {
              await backToRules(tester);
              await tester.binding.handlePopRoute();
              await tester.pumpAndSettle();
              expect(find.byKey(const ValueKey('rules-discard-dialog')), findsOneWidget);
              expect(tester.widget(find.byKey(const ValueKey('rules-discard-stay'))), isA<FilledButton>(),
                  reason: 'Stay is the default action');
              expect(tester.widget(find.byKey(const ValueKey('rules-discard-leave'))), isA<TextButton>());
            }
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, '1221-$name.png');
          });
        }
      }
    }
  }
}
