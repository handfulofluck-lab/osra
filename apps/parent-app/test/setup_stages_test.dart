import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/widgets/setup_stages.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// Karim, 24 Dec 2026 ("Build the whole new way"): four stages above the setup pages, and a pairing page
/// that says which phone to pick up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<void> pump(WidgetTester tester, Widget home,
      {Locale locale = const Locale('en'), bool dark = false, bool narrow = false}) async {
    tester.view.physicalSize = Size(narrow ? 320 : 390, narrow ? 700 : 900);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/devices/pair': (_) => {
            'code': '482916',
            'expiresAt': DateTime(2026, 12, 24, 12, 10).toUtc().toIso8601String(),
          },
      'GET /v1/devices/pair/482916/claim': (_) => {'status': 'waiting'},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
        home: RepaintBoundary(key: const ValueKey('frameRoot'), child: home),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 300));
  }

  PairP05Screen pair({bool inSetup = true}) => PairP05Screen(
        childId: 'child-1',
        childName: 'Omar',
        clock: () => DateTime(2026, 12, 24, 12, 0),
        inSetup: inSetup,
        onContinue: () {},
        onSkip: () {},
      );

  testWidgets('the line names the stage in words, for each of the four', (tester) async {
    const words = ['Account', 'Child', "Child's phone", 'Finish'];
    for (final stage in SetupStage.values) {
      await pump(tester, Scaffold(body: SetupStageLine(stage: stage)));
      final text = tester.widget<Text>(find.byType(Text)).data!.replaceAll(RegExp('[\u2066-\u2069]'), '');
      expect(text, 'Stage ${stage.index + 1} of 4: ${words[stage.index]}');
    }
  });

  testWidgets('in setup the pairing page says which phone to pick up and what to do there', (tester) async {
    await pump(tester, pair());
    expect(find.byKey(const ValueKey('setupStage-phone')), findsOneWidget);
    expect(find.textContaining('Now pick up'), findsOneWidget);
    expect(find.text('Install OSRA Kids.'), findsOneWidget);
    expect(find.byKey(const ValueKey('p05CodeRenews')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('outside setup the pairing page has no stages', (tester) async {
    await pump(tester, pair(inSetup: false));
    expect(find.byType(SetupStageLine), findsNothing);
    expect(find.byKey(const ValueKey('p05PickUpPhone')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  for (final locale in AppLocalizations.supportedLocales) {
    for (final narrow in const [false, true]) {
      final dark = narrow;
      final name = 'setup-pair-${locale.languageCode}-${narrow ? '320-200-dark' : '390'}';
      testWidgets('frame: $name', (tester) async {
        await pump(tester, pair(), locale: locale, dark: dark, narrow: narrow);
        expect(tester.takeException(), isNull);
        // Mutant: a plain AppBar ends the title in "…" at large text.
        final title = tester.renderObject<RenderParagraph>(
            find.descendant(of: find.byType(AppBar), matching: find.byType(RichText)).first);
        expect(title.softWrap || title.getMaxIntrinsicWidth(double.infinity) <= title.size.width + 0.5, isTrue);
        await maybeCaptureFrame(tester, '$name.png');
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
