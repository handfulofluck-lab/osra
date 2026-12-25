import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/features/rules/screen_time_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #1627: iOS gives OSRA Kids no way to keep an app open by its name, so no always-allowed app works on an iPhone.
/// The Parent app must not promise it. Mutants: the old sentence or a button back for an iPhone-only child; the
/// Android-only line missing beside an iPhone; deciding by the empty app list instead of the platform; touching the
/// saved list on Save.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  final en = lookupAppLocalizations(const Locale('en'));
  final families = <String, Map<String, dynamic> Function()>{
    'iphone': () => familyMeTwoChildren(alexPlatform: 'ios', alexModel: 'iPhone 13'),
    'both': familyMeMixedDevices,
    'android': familyMeTwoChildren,
  };

  Future<FakeApiClient> pump(
    WidgetTester tester,
    String family, {
    Widget screen = const RulesEditorScreen(childId: 'child-1'),
    Locale locale = const Locale('en'),
    Size size = const Size(390, 4000),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final api = FakeApiClient({
      ...standardRoutes(familyMe: families[family]!()),
      // A name saved while an Android device was in use.
      'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1', alwaysAllowedApps: ['com.example.reader']),
    });
    final rtl = const ['ar', 'ur'].contains(locale.languageCode);
    await tester.pumpWidget(RepaintBoundary(
      key: const ValueKey('frameRoot'),
      child: ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(
          screen,
          locale: locale,
          textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
          theme: withFrameFonts(AppTheme.light),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  Future<void> openTab(WidgetTester tester, String label) async {
    final tab = find.descendant(of: find.byType(TabBar), matching: find.text(label));
    await tester.ensureVisible(tab);
    await tester.tap(tab);
    await tester.pumpAndSettle();
  }

  Future<void> openRoutine(WidgetTester tester, AppLocalizations l10n) async {
    await openTab(tester, l10n.tabRoutines);
    await tester.tap(find.text(l10n.addRoutine));
    await tester.pumpAndSettle();
  }

  testWidgets('only an iPhone: one plain line, no promise and no button', (tester) async {
    final api = await pump(tester, 'iphone');
    await openTab(tester, en.tabApps);
    expect(find.text(en.alwaysAllowedNotOnIphone), findsOneWidget);
    expect(find.text(en.alwaysAllowedDesc), findsNothing);
    expect(find.text(en.addApp), findsNothing);
    expect(find.byKey(const ValueKey('add-payment-app')), findsNothing);
    expect(find.text(en.alwaysAllowedAndroidOnly), findsNothing);

    await openRoutine(tester, en);
    final note = find.byKey(const ValueKey('routineAllowed-note'));
    expect(tester.widget<Text>(note).data, en.alwaysAllowedNotOnIphone);
    expect(find.byKey(const ValueKey('routineAllowed-pick')), findsNothing);
    expect(find.byKey(const ValueKey('routineBlocked-pick')), findsOneWidget);

    // Saving something else keeps the hidden list for a later Android device.
    await tester.enterText(find.byType(TextField).first, 'Homework');
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.save));
    await tester.pumpAndSettle();
    // The save sends only what changed, so the server's list is left alone.
    final sent = api.calls('PATCH', '/v1/rules/child-1').single.data as Map;
    expect(sent.keys, contains('routines'));
    expect(sent.keys, isNot(contains('alwaysAllowedApps')));
  });

  testWidgets('an iPhone and an Android device: all stays, and says where it applies', (tester) async {
    await pump(tester, 'both');
    await openTab(tester, en.tabApps);
    expect(find.text(en.alwaysAllowedDesc), findsOneWidget);
    expect(find.text(en.alwaysAllowedAndroidOnly), findsOneWidget);
    expect(find.text(en.addApp), findsOneWidget);
    expect(find.text(en.alwaysAllowedNotOnIphone), findsNothing);

    await openRoutine(tester, en);
    final note = find.byKey(const ValueKey('routineAllowed-note'));
    expect(tester.widget<Text>(note).data, en.routineAllowedBlocksIphone);
    expect(find.byKey(const ValueKey('routineAllowed-pick')), findsOneWidget);
  });

  testWidgets('only Android, no app list reported yet: the page is unchanged', (tester) async {
    await pump(tester, 'android');
    await openTab(tester, en.tabApps);
    expect(find.text(en.alwaysAllowedDesc), findsOneWidget);
    expect(find.text(en.addApp), findsOneWidget);
    expect(find.byKey(const ValueKey('add-payment-app')), findsOneWidget);
    expect(find.text(en.alwaysAllowedAndroidOnly), findsNothing);
    expect(find.text(en.alwaysAllowedNotOnIphone), findsNothing);

    await openRoutine(tester, en);
    expect(find.byKey(const ValueKey('routineAllowed-note')), findsNothing);
    expect(find.byKey(const ValueKey('routineAllowed-pick')), findsOneWidget);
  });

  testWidgets('the Screen time page counts no always-allowed app for an iPhone', (tester) async {
    await pump(tester, 'iphone', screen: const ScreenTimeScreen(childId: 'child-1'));
    expect(find.text(en.alwaysAllowedNotOnIphone), findsOneWidget);
    expect(find.text(en.stNeverCountedCount(1)), findsNothing);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('frame: always-allowed-iphone-${locale.languageCode}-screentime at 320 px and 200 % text', (tester) async {
      await pump(tester, 'iphone',
          screen: const ScreenTimeScreen(childId: 'child-1'), locale: locale, size: const Size(320, 3200), textScale: 2);
      expect(tester.takeException(), isNull);
      expect(find.text(lookupAppLocalizations(locale).alwaysAllowedNotOnIphone), findsOneWidget);
      await maybeCaptureFrame(tester, 'aa-iphone-${locale.languageCode}-screentime.png');
    });
    for (final family in const ['iphone', 'both']) {
      testWidgets('frame: always-allowed-$family-${locale.languageCode} at 320 px and 200 % text', (tester) async {
        final l10n = lookupAppLocalizations(locale);
        await pump(tester, family, locale: locale, size: const Size(320, 2400), textScale: 2);
        await openTab(tester, l10n.tabApps);
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(tester, 'aa-$family-${locale.languageCode}-apps.png');
        await openRoutine(tester, l10n);
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(tester, 'aa-$family-${locale.languageCode}-routine.png');
      });
    }
  }
}
