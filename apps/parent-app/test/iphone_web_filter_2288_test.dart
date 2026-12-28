import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/rules/iphone_web_filter.dart';
import 'package:familyshield_parent/features/rules/optional_categories.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:familyshield_parent/features/rules/web_filter_p12_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #2288: an iPhone blocks adult websites and the sites a parent adds, and no other category. The app says so from what
/// the phone reports, never from the platform alone.
///
/// Mutants: every category that is on counted in the rules list; "Blocked" or its green kept on a category an iPhone can't block; the line shown for a phone that didn't report the
/// filter; the banner kept for one that did; the adult row green although one of two iPhones doesn't block it; the
/// iPhone's rows used beside an Android phone; the 50th site counted as too many.

const _filter = {'adultFilter': true, 'maxBlockedSites': 50, 'maxAllowedSites': 27};

typedef _Phone = ({String platform, bool? adultFilter});

/// `adultFilter: false` is an older OSRA Kids, `null` a phone that never reported.
const _Phone _new = (platform: 'ios', adultFilter: true);
const _Phone _old = (platform: 'ios', adultFilter: false);
const _Phone _silent = (platform: 'ios', adultFilter: null);
const _Phone _android = (platform: 'android', adultFilter: false);

Map<String, dynamic> _family(List<_Phone> phones) {
  final family = familyMeTwoChildren();
  final devices = family['devices'] as List;
  final alex = devices.firstWhere((d) => (d as Map)['childId'] == 'child-1') as Map<String, dynamic>;
  final sam = devices.firstWhere((d) => (d as Map)['childId'] == 'child-2') as Map<String, dynamic>;
  Map<String, dynamic> setup(_Phone p) => {
        'reportedAt': '2026-12-25T12:00:00.000Z',
        'stale': false,
        'features': {'web_filter': p.platform == 'ios' ? 'degraded' : 'ready'},
        'missing': <String>[],
        if (p.adultFilter == true) 'webFilter': _filter,
      };
  family['devices'] = [
    // Another child's iPhone never counts.
    {...sam, 'platform': 'ios', 'setup': setup(_new)},
    for (final (i, p) in phones.indexed)
      {
        ...alex,
        'id': 'dev-$i',
        'platform': p.platform,
        'model': 'Phone $i',
        'setup': p.adultFilter == null ? null : setup(p),
      },
  ];
  return family;
}

Future<void> _pump(
  WidgetTester tester,
  List<_Phone> phones, {
  List<String> categories = const ['pornography', 'gambling'],
  List<String> blockedDomains = const [],
  List<String> allowedDomains = const [],
  bool p12 = true,
  double textScale = 1,
  RulesSection? section = RulesSection.webFilter,
}) async {
  tester.view.physicalSize = const Size(420, 9000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final routes = standardRoutes(familyMe: _family(phones));
  final rules = ruleSetPayload('child-1', blockedCategories: categories);
  rules['webFilter'] = {
    ...rules['webFilter'] as Map,
    'blockedDomains': blockedDomains,
    'allowedDomains': allowedDomains,
  };
  routes['GET /v1/rules/child-1'] = (_) => rules;
  await tester.pumpWidget(ProviderScope(
    overrides: [
      apiClientProvider.overrideWithValue(FakeApiClient(routes)),
      p12WebFilterEnabledProvider.overrideWithValue(p12),
    ],
    child: localizedTestApp(
      RulesEditorScreen(childId: 'child-1', initialSection: section),
    ),
  ));
  await tester.pumpAndSettle();
}

Finder _in(String category, String text) => find.descendant(
    of: find.byKey(ValueKey('p12-category-$category')), matching: find.textContaining(text));

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  for (final (:child, :phones, :lines, :banner, :adult, :other) in [
    (child: 'one iPhone', phones: [_new], lines: 1, banner: false, adult: 'Blocked', other: 'Not on iPhone'),
    (child: 'two iPhones', phones: [_new, _new], lines: 2, banner: false, adult: 'Blocked', other: 'Not on iPhone'),
    (
      child: 'an iPhone with an older OSRA Kids',
      phones: [_old],
      lines: 0,
      banner: true,
      adult: 'Not blocked on',
      other: 'Not on iPhone'
    ),
    (
      child: 'an iPhone that never reported',
      phones: [_silent],
      lines: 0,
      banner: false,
      adult: 'Not blocked on',
      other: 'Not on iPhone'
    ),
    (
      child: 'a new and an older iPhone',
      phones: [_new, _old],
      lines: 1,
      banner: true,
      adult: 'Not blocked on',
      other: 'Not on iPhone'
    ),
    (child: 'an iPhone and Android', phones: [_new, _android], lines: 1, banner: false, adult: 'Blocked', other: 'Blocked'),
    (child: 'an older iPhone and Android', phones: [_old, _android], lines: 0, banner: true, adult: 'Blocked', other: 'Blocked'),
    (child: 'Android only', phones: [_android], lines: 0, banner: false, adult: 'Blocked', other: 'Blocked'),
  ]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('$child, text at $scale: "$adult" on adult content, "$other" on gambling', (tester) async {
        await _pump(tester, phones, textScale: scale);
        expect(find.textContaining('OSRA can only block adult websites'), findsNWidgets(lines));
        expect(find.byKey(const ValueKey('p12-enforcement-banner')), banner ? findsOneWidget : findsNothing);
        expect(_in('pornography', adult), findsOneWidget);
        expect(_in('gambling', other), findsOneWidget);
        for (final (category, shown) in [('pornography', adult), ('gambling', other)]) {
          if (shown != 'Blocked') expect(_in(category, 'Blocked'), findsNothing);
        }
        // The tile is green only with the word "Blocked".
        final tile = find.byKey(const ValueKey('p12-category-gambling'));
        final box = tester.widget<Container>(find.descendant(of: tile, matching: find.byType(Container)).first);
        final border = (box.decoration! as BoxDecoration).border! as Border;
        final ok = tester.element(tile).tokens.ok;
        expect(border.top.color, other == 'Blocked' ? ok : isNot(ok));
        // A category that is switched off reads as before.
        expect(_in('drugs', 'Allowed'), findsOneWidget);
      });
    }
  }

  for (final (phones, counted) in [
    ([_new], '1 category blocked'),
    ([_old], 'No categories blocked'),
    ([_new, _android], '2 categories blocked'),
  ]) {
    testWidgets('the rules list says "$counted" for ${phones.map((p) => p.platform).join(' and ')}', (tester) async {
      await _pump(tester, phones, section: null);
      expect(find.textContaining(counted), findsOneWidget);
    });
  }

  testWidgets('a phone name written in Arabic keeps its own direction in every line', (tester) async {
    const name = 'هاتف سارة 2';
    final iphone = Device.fromJson({
      ...(_family(const [_new])['devices'] as List).last as Map<String, dynamic>,
      'displayName': name,
    });
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(extensions: const [AppTokens.light]),
      home: Column(children: [
        IphoneWebFilterLines(devices: [iphone]),
        IphoneSiteLimitLines(devices: [iphone], count: 51, allowed: false),
        NotBlockedOnNote(category: 'lgbtq', phones: const [name]),
      ]),
    ));
    expect(find.textContaining('\u2068$name\u2069'), findsNWidgets(3));
  });

  testWidgets('a category that no iPhone blocks can still be switched off and on', (tester) async {
    await _pump(tester, [_new]);
    await tester.tap(find.byKey(const ValueKey('p12-category-gambling')));
    await tester.pumpAndSettle();
    expect(_in('gambling', 'Allowed'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('p12-category-gambling')));
    await tester.pumpAndSettle();
    expect(_in('gambling', 'Not on iPhone'), findsOneWidget);
  });

  testWidgets('the browsers card drops "categories aren\'t available" only when every iPhone has the filter',
      (tester) async {
    const card = ValueKey('p12-browsers-ios-reported');
    String text() => tester.widget<Text>(find.byKey(card)).data!;
    await _pump(tester, [_new]);
    expect(text(), contains('YouTube Restricted Mode'));
    await _pump(tester, [_new, _old]);
    expect(text(), contains('Categories'));
  });

  for (final (:blocked, :allowed, :lines) in [
    (blocked: 50, allowed: 27, lines: <int>[]),
    (blocked: 51, allowed: 27, lines: [50]),
    (blocked: 50, allowed: 28, lines: [27]),
  ]) {
    testWidgets('$blocked blocked and $allowed allowed sites: ${lines.isEmpty ? 'all fit' : 'only the first $lines'}',
        (tester) async {
      await _pump(
        tester,
        [_new, _old],
        blockedDomains: [for (var i = 0; i < blocked; i++) 'b$i.example'],
        allowedDomains: [for (var i = 0; i < allowed; i++) 'a$i.example'],
      );
      expect(find.textContaining('sites in this list count'), findsNWidgets(lines.length));
      for (final n in lines) {
        expect(find.textContaining('only the first $n sites'), findsOneWidget);
      }
    });
  }

  testWidgets('the older web filter tab says the same', (tester) async {
    await _pump(tester, [_new], p12: false);
    expect(find.textContaining('OSRA can only block adult websites'), findsOneWidget);
    final row = find.byKey(const ValueKey('category-gambling'));
    expect(find.descendant(of: row, matching: find.text('Not on iPhone')), findsOneWidget);
    expect(find.text('Not on iPhone'), findsOneWidget);
  });

  test('only a complete report counts', () {
    DeviceSetup setup(Object? webFilter) => DeviceSetup.fromJson({'webFilter': webFilter});
    expect(setup(_filter).iphoneWebFilter, (maxBlockedSites: 50, maxAllowedSites: 27));
    for (final bad in [null, true, <String, dynamic>{}, {..._filter, 'adultFilter': false}, {'adultFilter': true}]) {
      expect(setup(bad).iphoneWebFilter, isNull, reason: '$bad');
    }
  });
}
