import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/child_shortcuts_bar.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// Karim 24 Dec: the four main jobs stand above the tabs of a child's page with their names. Run with
/// `OSRA_FRAME_DIR` set to write the review pictures.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Real letter widths: the row or grid choice depends on them.
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<GoRouter> pump(WidgetTester tester, {required Size size, String lang = 'en', double scale = 1, bool dark = false, String? name}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final router = GoRouter(initialLocation: '/', routes: [
      GoRoute(path: '/', builder: (_, __) => const SizedBox.shrink()),
      GoRoute(path: '/child/:id', builder: (_, s) => ChildDetailScreen(childId: s.pathParameters['id']!)),
      for (final route in const ['screen-time', 'reports', 'searches', 'rules'])
        GoRoute(path: '/child/:id/$route', builder: (_, __) => Scaffold(body: Text('opened $route'))),
    ]);
    addTearDown(router.dispose);
    final rtl = lang == 'ar' || lang == 'ur';
    final api = FakeApiClient(standardRoutes(familyMe: familyMeTwoChildren(alexName: name ?? (rtl ? 'سارة' : 'Sara'))));
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: RepaintBoundary(
        key: const ValueKey('frameRoot'),
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          routerConfig: router,
          locale: Locale(lang),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: withFrameFonts(AppTheme.light),
          darkTheme: withFrameFonts(AppTheme.dark),
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        ),
      ),
    ));
    router.push('/child/child-1');
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(tester.takeException(), isNull);
    return router;
  }

  for (final lang in const ['en', 'ar', 'tr', 'fr', 'id', 'ms', 'ur']) {
    for (final width in const <double>[320, 360, 390]) {
      // Indonesian needs three lines at 320 px, so that one uses the menu and the Overview buttons.
      if (lang == 'id' && width == 320) continue;
      testWidgets('$lang at ${width.toInt()} px: four whole names above the tabs', (tester) async {
        await pump(tester, size: Size(width, width == 320 ? 568 : 800), lang: lang);
        final l10n = AppLocalizations.of(tester.element(find.byType(ChildDetailScreen)));
        expect(find.byKey(const ValueKey('childActionsMenu')), findsNothing);
        for (final s in childShortcuts(l10n)) {
          final label = find.descendant(of: find.byKey(ValueKey(s.id)), matching: find.text(s.label));
          final text = tester.renderObject<RenderParagraph>(label);
          expect(text.didExceedMaxLines, isFalse, reason: '${s.label} is cut');
          // Mutant: dropping the minIntrinsicWidth check breaks "Keselamatan" in the middle of the word.
          expect(text.getMinIntrinsicWidth(double.infinity), lessThanOrEqualTo(text.constraints.maxWidth),
              reason: '${s.label} breaks inside a word');
          expect(tester.getBottomLeft(find.byKey(ValueKey(s.id))).dy, lessThan(tester.getTopLeft(find.byType(TabBar)).dy));
        }
      });
    }
  }

  for (final lang in const ['en', 'ar']) {
    testWidgets('$lang at 390 px: the Alerts tab is whole on screen', (tester) async {
      await pump(tester, size: const Size(390, 844), lang: lang);
      final l10n = AppLocalizations.of(tester.element(find.byType(ChildDetailScreen)));
      final tab = tester.getRect(find.descendant(of: find.byType(TabBar), matching: find.text(l10n.tabAlerts)));
      expect(tab.left, greaterThanOrEqualTo(0));
      expect(tab.right, lessThanOrEqualTo(390));
    });
  }

  for (final scale in const <double>[1, 2]) {
    for (final entry in const {
      'screenTimeButton': 'screen-time',
      'reportsButton': 'reports',
      'searchSafetyButton': 'searches',
      'editRulesButton': 'rules',
    }.entries) {
      testWidgets('${entry.key} opens ${entry.value} at ${scale}x text', (tester) async {
        await pump(tester, size: scale == 1 ? const Size(390, 844) : const Size(320, 568), scale: scale);
        final button = find.byKey(ValueKey(scale == 1 ? entry.key : 'overview-${entry.key}'));
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(find.text('opened ${entry.value}'), findsOneWidget);
      });
    }
  }

  testWidgets('a phone on its side uses the menu', (tester) async {
    await pump(tester, size: const Size(844, 390));
    expect(find.byKey(const ValueKey('childActionsMenu')), findsOneWidget);
    expect(find.byKey(const ValueKey('reportsButton')), findsNothing);
  });

  testWidgets('each job is on the page once', (tester) async {
    await pump(tester, size: const Size(390, 2400));
    final l10n = AppLocalizations.of(tester.element(find.byType(ChildDetailScreen)));
    expect(find.text(l10n.editRules), findsOneWidget);
    expect(find.text(l10n.screenTime), findsOneWidget);
    expect(find.text('Sara'), findsOneWidget);
  });

  for (final lang in const ['en', 'ar']) {
    for (final dark in const [false, true]) {
      for (final large in const [false, true]) {
        testWidgets('frame: $lang dark=$dark large=$large', (tester) async {
          debugDisableShadows = false;
          await pump(tester,
              size: large ? const Size(320, 1600) : const Size(390, 844), lang: lang, scale: large ? 2 : 1, dark: dark);
          await maybeCaptureFrame(tester,
              'child-top-$lang-${dark ? 'dark' : 'light'}-${large ? '320-200' : '390'}.png');
          debugDisableShadows = true;
        });
      }
    }
  }

  // About 30 letters: too long for the top bar, so the whole name stands in the card on Overview.
  const longNames = {'en': 'Alexandra Maria Papadopoulos-Lee', 'ar': 'عبد الرحمن محمد عبد العزيز السويدي'};
  for (final MapEntry(key: lang, value: name) in longNames.entries) {
    testWidgets('$lang: a long name is whole in the Overview card', (tester) async {
      debugDisableShadows = false;
      await pump(tester, size: const Size(360, 1000), lang: lang, name: name);
      final inCard = find.descendant(of: find.byKey(const ValueKey('overviewNameCard')), matching: find.text(name));
      expect(tester.renderObject<RenderParagraph>(inCard).didExceedMaxLines, isFalse);
      await maybeCaptureFrame(tester, 'child-top-$lang-long-name-360.png');
      debugDisableShadows = true;
    });
  }

  // Urdu words are short enough for one row at this width; Turkish and Malay need two.
  for (final MapEntry(key: lang, value: shape) in const {
    'tr': ChildShortcutsShape.grid,
    'ms': ChildShortcutsShape.grid,
    'ur': ChildShortcutsShape.row,
  }.entries) {
    testWidgets('$lang at 360 px: ${shape.name}', (tester) async {
      debugDisableShadows = false;
      await pump(tester, size: const Size(360, 800), lang: lang);
      expect(ChildShortcutsLayout.of(tester.element(find.byType(ChildShortcutsBar))).shape, shape);
      await maybeCaptureFrame(tester, 'child-top-$lang-360.png');
      debugDisableShadows = true;
    });
  }

  // #1372: the pencil for the date of birth is on the page once, beside the date it corrects.
  for (final MapEntry(key: name, value: inCard) in const {'Sara': false, 'سارة': false, 'Alexandra Maria Papadopoulos-Lee': true}.entries) {
    final lang = name == 'سارة' ? 'ar' : 'en';
    testWidgets('$name: one pencil, ${inCard ? 'on the name card' : 'in the top bar'}', (tester) async {
      debugDisableShadows = false;
      await pump(tester, size: const Size(360, 1000), lang: lang, name: name);
      const pencil = ValueKey('editBirthDate');
      final home = inCard ? find.byKey(const ValueKey('overviewNameCard')) : find.byType(AppBar);
      expect(find.byKey(pencil), findsOneWidget);
      expect(find.descendant(of: home, matching: find.byKey(pencil)), findsOneWidget);
      await maybeCaptureFrame(tester, 'child-top-pencil-$lang-${inCard ? 'card' : 'bar'}-360.png');
      debugDisableShadows = true;
    });
  }
}
