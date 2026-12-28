import 'dart:ui' show Tristate;

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:familyshield_parent/features/rules/web_filter_p12_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/widgets/play_protect_update_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// Karim, 25 Dec: the optional web-filter category isn't part of a store build. Only a build that goes with
/// OSRA Kids Full (`--dart-define=OSRA_FULL_CHILD_HELP=true`, refused in store builds) offers it.
void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => debugFullChildHelp = false);

  for (final (:name, :p12, :prefix) in [
    (name: 'the web filter screen', p12: true, prefix: 'p12-category-'),
    (name: 'the older web filter tab', p12: false, prefix: 'category-'),
  ]) {
    for (final (:build, :full, :stored, :listed) in [
      (build: 'a normal build', full: false, stored: false, listed: false),
      (build: 'a normal build, turned on before', full: false, stored: true, listed: true),
      (build: 'a build that goes with Full', full: true, stored: false, listed: true),
    ]) {
      // Mutants: listing kOptionalWebCategories directly fails the first row; listing it only with the switch
      // fails the second, where a parent could no longer switch it off.
      testWidgets('$name, $build: the optional category is ${listed ? 'listed' : 'absent'}', (tester) async {
        tester.view.physicalSize = const Size(420, 6000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        debugFullChildHelp = full;
        final api = FakeApiClient(standardRoutes(blockedCategories: ['pornography', if (stored) 'lgbt']));
        await tester.pumpWidget(ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            p12WebFilterEnabledProvider.overrideWithValue(p12),
          ],
          child: localizedTestApp(
            const RulesEditorScreen(childId: 'child-1', initialSection: RulesSection.webFilter),
          ),
        ));
        await tester.pumpAndSettle();

        // The list itself is there, so an absent row is not an empty page.
        expect(find.byKey(ValueKey('${prefix}ai_chatbots')), findsOneWidget);
        expect(find.byKey(ValueKey('$prefix${kOptionalWebCategories.single}')), listed ? findsOneWidget : findsNothing);

        if (!stored) return;
        await tester.tap(find.byKey(ValueKey('${prefix}lgbt')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        final saved = api.calls('PATCH', '/v1/rules/child-1').single.body['webFilter'] as Map;
        expect(saved['blockedCategories'], ['pornography']);
      });
    }

    // Mutants: naming every phone fails the Full and never-reported rows; ignoring the state fails "allowed".
    for (final (:child, :flavour, :on, :noted) in [
      (child: 'a phone with the store edition', flavour: 'play', on: true, noted: true),
      (child: 'a phone with Full', flavour: 'full', on: true, noted: false),
      (child: 'a phone that never reported', flavour: null, on: true, noted: false),
      (child: 'a phone with the store edition, category allowed', flavour: 'play', on: false, noted: false),
    ]) {
      testWidgets('$name, $child: ${noted ? 'says' : "doesn't say"} "Not blocked on"', (tester) async {
        tester.view.physicalSize = const Size(420, 6000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        debugFullChildHelp = true;
        final family = familyMeTwoChildren(alexModel: 'Redmi 15C');
        final alex = (family['devices'] as List).firstWhere((d) => (d as Map)['childId'] == 'child-1') as Map;
        final sam = (family['devices'] as List).firstWhere((d) => (d as Map)['childId'] == 'child-2') as Map;
        if (flavour != null) alex['clientFlavour'] = flavour;
        // Another child's phone never counts.
        sam['clientFlavour'] = 'play';
        final api = FakeApiClient(standardRoutes(
          familyMe: family,
          blockedCategories: ['pornography', if (on) 'lgbt'],
        ));
        await tester.pumpWidget(ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            p12WebFilterEnabledProvider.overrideWithValue(p12),
          ],
          child: localizedTestApp(
            const RulesEditorScreen(childId: 'child-1', initialSection: RulesSection.webFilter),
          ),
        ));
        await tester.pumpAndSettle();

        expect(find.byKey(ValueKey('${prefix}lgbt')), findsOneWidget);
        // One line in the whole list: a category that phone does block never gets it.
        expect(find.textContaining('Not blocked on'), noted ? findsOneWidget : findsNothing);
        if (noted) {
          expect(
            find.descendant(of: find.byKey(ValueKey('${prefix}lgbt')), matching: find.textContaining('Redmi 15C')),
            findsOneWidget,
          );
        }
      });
    }
  }

  // UI/UX Bureau and Kimi-Mac, #2254. Mutants: keeping the word fails the first three rows; dropping it whenever a
  // phone is named fails the rest; not counting an iPhone fails the rows with one.
  const play = (platform: 'android', flavour: 'play');
  const iphone = (platform: 'ios', flavour: null);
  for (final (:child, :first, :second, :green) in [
    (child: 'one phone, store edition', first: play, second: null, green: false),
    (child: 'only an iPhone', first: iphone, second: null, green: false),
    (child: 'a store phone and an iPhone', first: play, second: iphone, green: false),
    (child: 'a store phone and one with Full', first: play, second: (platform: 'android', flavour: 'full'), green: true),
    (child: 'a store phone and one unknown', first: play, second: (platform: 'android', flavour: null), green: true),
    (child: 'an iPhone and one with Full', first: iphone, second: (platform: 'android', flavour: 'full'), green: true),
  ]) {
    // At 200 % text the tile has its own layout, which must say the same.
    for (final scale in [1.0, 2.0]) {
      testWidgets('$child, text × $scale: the row ${green ? 'says' : "doesn't say"} "Blocked", a tap switches it off',
          (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        tester.view.physicalSize = const Size(420, 9000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final semantics = tester.ensureSemantics();
        final family = familyMeTwoChildren(alexModel: 'Redmi 15C');
        final devices = family['devices'] as List;
        final alex = devices.firstWhere((d) => (d as Map)['childId'] == 'child-1') as Map<String, dynamic>;
        void set(Map<String, dynamic> d, ({String platform, String? flavour}) phone) {
          d['platform'] = phone.platform;
          d.remove('clientFlavour');
          if (phone.flavour != null) d['clientFlavour'] = phone.flavour;
        }

        final other = {...alex, 'id': 'dev-second', 'model': 'Second phone'};
        set(alex, first);
        if (second != null) {
          set(other, second);
          family['devices'] = [...devices, other];
        }
        final api = FakeApiClient(standardRoutes(familyMe: family, blockedCategories: ['pornography', 'lgbt']));
        await tester.pumpWidget(ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            p12WebFilterEnabledProvider.overrideWithValue(true),
          ],
          child: localizedTestApp(
            const RulesEditorScreen(childId: 'child-1', initialSection: RulesSection.webFilter),
          ),
        ));
        await tester.pumpAndSettle();

        final row = find.byKey(const ValueKey('p12-category-lgbt'));
        expect(find.descendant(of: row, matching: find.text('Blocked')), green ? findsOneWidget : findsNothing);
        expect(find.descendant(of: row, matching: find.text('Allowed')), findsNothing);
        expect(find.descendant(of: row, matching: find.textContaining('Redmi 15C')), findsOneWidget);
        expect(find.descendant(of: row, matching: find.textContaining('Second phone')),
            second?.platform == 'ios' ? findsOneWidget : findsNothing);
        if (!green) {
          final node = tester.getSemantics(row);
          expect(node.label, allOf(contains('LGBT'), contains('Not blocked on')));
          expect(node.flagsCollection.isToggled, Tristate.isTrue);
          expect(node.flagsCollection.isButton, isTrue);
        }
        semantics.dispose();

        await tester.tap(row);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        final saved = api.calls('PATCH', '/v1/rules/child-1').single.body['webFilter'] as Map;
        expect(saved['blockedCategories'], ['pornography']);
      });
    }
  }

  // The Wrap turns round in Arabic (lead, #2254). Mutants: `!blocked` as the new value; the state word kept.
  testWidgets('Arabic, 200 % text, only a store phone: the note, no state word, and a tap switches it off',
      (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.physicalSize = const Size(360, 9000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final family = familyMeTwoChildren(alexModel: 'Redmi 15C');
    final alex = (family['devices'] as List).firstWhere((d) => (d as Map)['childId'] == 'child-1') as Map;
    alex['clientFlavour'] = 'play';
    final api = FakeApiClient(standardRoutes(familyMe: family, blockedCategories: ['pornography', 'lgbt']));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p12WebFilterEnabledProvider.overrideWithValue(true),
      ],
      child: localizedTestApp(
        const RulesEditorScreen(childId: 'child-1', initialSection: RulesSection.webFilter),
        locale: const Locale('ar'),
      ),
    ));
    await tester.pumpAndSettle();

    final l10n = lookupAppLocalizations(const Locale('ar'));
    final row = find.byKey(const ValueKey('p12-category-lgbt'));
    expect(find.descendant(of: row, matching: find.textContaining('Redmi 15C')), findsOneWidget);
    expect(Directionality.of(tester.element(row)), TextDirection.rtl);
    expect(find.descendant(of: row, matching: find.byKey(const ValueKey('p12-category-state-lgbt'))), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.save));
    await tester.pumpAndSettle();
    final saved = api.calls('PATCH', '/v1/rules/child-1').single.body['webFilter'] as Map;
    expect(saved['blockedCategories'], ['pornography']);
  });

  test('the last request names the edition, the capability report is the fallback', () {
    Device phone(String? last, String? report) => Device.fromJson({
          'id': 'd',
          'clientFlavour': last,
          if (report != null)
            'capabilities': {
              'client': {'flavour': report},
            },
        });
    expect(phone('play', null).hasStoreEdition, isTrue);
    expect(phone(null, 'play').hasStoreEdition, isTrue);
    expect(phone('full', 'play').hasStoreEdition, isFalse);
    expect(phone(null, null).hasStoreEdition, isFalse);
  });
}
