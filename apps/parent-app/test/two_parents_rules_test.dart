import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/children/app_groups_section.dart';
import 'package:familyshield_parent/features/children/child_apps_list.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/rules_save.dart';

import 'fake_api_client.dart';
import 'rules_sections.dart';
import 'test_app.dart';

const _together = "Another parent changed this at the same time, so your choice wasn't saved. You can choose again.";
const _chat = 'org.telegram.messenger';
const _game = 'com.roblox.client';

Map<String, dynamic> _rule(String packageId, String action, [int? minutes]) => {
      'packageId': packageId,
      'appName': packageId,
      'action': action,
      if (minutes != null) 'dailyLimitMinutes': minutes,
    };

Map<String, dynamic> _routine(String id, String name, {String end = '18:00'}) => {
      'id': id,
      'name': name,
      'startTime': '17:00',
      'endTime': end,
      'days': [1, 2],
      'blockedApps': <String>[],
      'allowedApps': <String>[],
    };

/// A server that holds one child's rules the way ours does: a list is replaced as a whole, web addresses are tidied,
/// every save makes a new version, and a save that was made on an older version is refused.
class _Server {
  _Server({List<Map<String, dynamic>> apps = const [], List<Map<String, dynamic>> routines = const []})
      : rules = {
          ...ruleSetPayload('child-1'),
          'rulesVersion': 5,
          'appRules': apps,
          'routines': routines,
          'webFilter': {
            'blockedCategories': ['pornography'],
            'allowedDomains': <String>[],
            'blockedDomains': <String>[],
            'safeSearchEnforced': true,
            'youtubeRestrictedMode': 'strict',
          },
        };

  Map<String, dynamic> rules;

  /// What another parent saves just before the first, second, … save of this parent arrives.
  final List<Map<String, dynamic> Function(Map<String, dynamic> rules)> others = [];

  /// Holds the answer to a save back until it completes.
  Completer<void>? hold;
  bool answersWithRules = true;

  /// What a reading of the rules gets instead of them.
  Object? Function()? reading;

  void otherParent(Map<String, dynamic> change) => rules = savedRules(rules, change);

  static String _tidy(String word) => word.toLowerCase().replaceFirst('https://', '').replaceFirst(RegExp(r'/.*$'), '');

  Object? _patch(RecordedRequest request) {
    if (others.isNotEmpty) otherParent(others.removeAt(0)(rules));
    final change = Map<String, dynamic>.from(request.body);
    if (change['expectedRulesVersion'] != rules['rulesVersion']) {
      return const FakeHttpError(409, {'error': 'rules_version_conflict'});
    }
    if (change['webFilter'] case final Map filter) {
      change['webFilter'] = {
        for (final field in filter.entries)
          field.key: '${field.key}'.endsWith('Domains')
              ? ([for (final word in field.value as List) _tidy(word as String)]..sort())
              : field.value,
      };
    }
    otherParent(change);
    final answer = answersWithRules ? rules : {'ok': true};
    final wait = hold;
    return wait == null ? answer : FakeDeferred(wait.future.then((_) => answer));
  }

  late final FakeApiClient api = FakeApiClient({
    ...standardRoutes(),
    'GET /v1/alerts': (_) => {
          'items': [request],
          'total': 1,
          'page': 1,
          'limit': 20,
        },
    'GET /v1/rules/child-1': (_) => reading == null ? rules : reading!(),
    'PATCH /v1/rules/child-1': _patch,
    'POST /v1/alerts/a1/ack': (_) => {'ok': true},
    'POST /v1/alerts/n1/ack': (_) => {'ok': true},
  });

  static Map<String, dynamic> get request => {
        ...alertJson('a1', 'warning', 'app_blocked', 'App blocked', DateTime.now()),
        'metadata': {'packageId': _chat, 'appName': 'Telegram', 'requestType': 'access'},
      };

  int get saves => api.calls('PATCH', '/v1/rules/child-1').length;

  Map<String, String> get apps => {
        for (final rule in (rules['appRules'] as List).cast<Map>())
          rule['packageId'] as String: '${rule['action']}${rule['dailyLimitMinutes'] ?? ''}',
      };

  Map<String, String> get routines =>
      {for (final r in (rules['routines'] as List).cast<Map>()) r['id'] as String: '${r['name']} ${r['endTime']}'};

  Map<String, dynamic> get webFilter => Map<String, dynamic>.from(rules['webFilter'] as Map);
}

/// Another parent's save of one app's rule, on top of whatever the server holds.
Map<String, dynamic> Function(Map<String, dynamic>) _otherSets(Map<String, dynamic> rule) => (rules) => {
      'appRules': [
        for (final r in (rules['appRules'] as List).cast<Map<String, dynamic>>())
          if (r['packageId'] != rule['packageId']) r,
        rule,
      ],
    };

RuleSet _rules(Map<String, dynamic> change) => RuleSet.fromJson({...ruleSetPayload('child-1'), 'appRules': [], ...change});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  Future<void> pump(WidgetTester tester, _Server server, Widget page) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(server.api),
        p09AppsEnabledProvider.overrideWithValue(true),
      ],
      child: localizedTestApp(page),
    ));
    await settle(tester);
  }

  group('putting a change on newer rules', () {
    RuleSet merge(Map<String, dynamic> base, Map<String, dynamic> mine, Map<String, dynamic> newest) =>
        mergeRules(base: _rules(base), mine: _rules(mine), newest: _rules(newest));

    test('the rules are the same after a trip through JSON, so nothing is sent that nobody changed', () {
      final rules = _rules({
        'appRules': [_rule(_chat, 'time_limit', 30)],
        'routines': [_routine('r1', 'Homework')],
        'alwaysAllowedApps': ['a'],
        'appGroupRules': [
          {'groupId': 'G1', 'action': 'block'},
        ],
      });
      final newest = RuleSet.fromJson({...rules.toJson(), 'rulesVersion': 9});
      expect(mergeRules(base: rules, mine: rules, newest: newest).changesFrom(newest), isEmpty);
    });

    test('words are added and taken out one by one', () {
      final merged = merge(
        {'alwaysAllowedApps': ['a', 'b']},
        {'alwaysAllowedApps': ['b', 'mine']},
        {'alwaysAllowedApps': ['a', 'b', 'theirs']},
      );
      expect(merged.alwaysAllowedApps, ['b', 'theirs', 'mine']);
    });

    test('an address the server tidied is still the one the parent takes out', () {
      Map<String, dynamic> blocked(List<String> words) => {
            'webFilter': {'blockedDomains': words},
          };
      final merged = merge(
        blocked(['https://Bad.org/', 'one.example']),
        blocked(['one.example', 'two.example']),
        blocked(['bad.org', 'one.example']),
      );
      expect(merged.webFilter.blockedDomains, ['one.example', 'two.example']);
    });

    test('settings go one by one, the same answer twice is no conflict, and a different one is', () {
      Map<String, dynamic> time(int daily, int weekend) => {
            'screenTime': {'dailyLimitMinutes': daily, 'weekendLimitMinutes': weekend},
          };
      final merged = merge(time(60, 90), time(45, 90), time(60, 120));
      expect((merged.screenTime.dailyLimitMinutes, merged.screenTime.weekendLimitMinutes), (45, 120));
      expect(merge(time(60, 90), time(45, 90), time(45, 90)).screenTime.dailyLimitMinutes, 45);
      expect(() => merge(time(60, 90), time(45, 90), time(30, 90)), throwsA(isA<RulesConflict>()));
    });

    test('an app that one parent changed and the other set back to no rule is a conflict', () {
      expect(
        () => merge(
          {'appRules': [_rule(_chat, 'block')]},
          {'appRules': [_rule(_chat, 'time_limit', 30)]},
          {'appRules': <Object>[]},
        ),
        throwsA(isA<RulesConflict>().having((e) => e.rules.appRules, 'the newest state', isEmpty)),
      );
    });

    Map<String, dynamic> sites({List<String> allowed = const [], List<String> blocked = const []}) => {
          'webFilter': {'allowedDomains': allowed, 'blockedDomains': blocked},
        };
    final limited = {
      'appRules': [_rule(_chat, 'time_limit', 30)],
    };
    final open = {
      'alwaysAllowedApps': [_chat],
    };

    for (final (name, first, second) in [
      ('an address allowed, then blocked', sites(allowed: ['a.org']), sites(blocked: ['https://A.org/'])),
      ('an address blocked, then allowed', sites(blocked: ['a.org']), sites(allowed: ['https://A.org/'])),
      ('an app always allowed, then limited', open, limited),
      ('an app limited, then always allowed', limited, open),
    ]) {
      test('one answer in two lists: $name is a conflict', () {
        expect(
          () => merge({}, second, first),
          throwsA(isA<RulesConflict>()
              .having((e) => e.rules.changesFrom(e.newest), 'what is left to save', isEmpty)),
        );
      });
    }

    test('what stood in both lists before is no conflict for a parent who did not touch it', () {
      final both = {
        ...sites(allowed: ['a.org'], blocked: ['a.org']),
        'appRules': [_rule(_chat, 'block')],
        ...open,
      };
      final merged = merge(
        both,
        {...both, 'appRules': [_rule(_chat, 'block'), _rule(_game, 'block')]},
        {...both, ...sites(allowed: ['a.org', 'b.org'], blocked: ['a.org'])},
      );
      expect(merged.webFilter.allowedDomains, ['a.org', 'b.org']);
      expect(merged.webFilter.blockedDomains, ['a.org']);
      expect(merged.alwaysAllowedApps, [_chat]);
      expect([for (final rule in merged.appRules) rule.packageId], [_chat, _game]);
    });

    test('of two rules for one app the first counts, as on the phone', () {
      final twice = {
        'appRules': [_rule(_chat, 'block'), _rule(_chat, 'time_limit', 30)],
      };
      final merged = merge(twice, {'appRules': [...twice['appRules']!, _rule(_game, 'block')]}, {...twice});
      expect([for (final rule in merged.appRules) (rule.packageId, rule.action)], [(_chat, 'block'), (_game, 'block')]);
    });

    test('a block or a limit takes the app off "always allowed"; "allow" and Undo do not', () {
      List<String> after(String? action, {bool undo = false}) => withAppRule(
            _rules({
              'alwaysAllowedApps': [_game, _chat],
            }),
            _chat,
            action == null ? null : AppRule(packageId: _chat, appName: _chat, action: action),
            alwaysAllowed: undo,
          ).alwaysAllowedApps;
      expect(after('block'), [_game]);
      expect(after('time_limit'), [_game]);
      expect(after('allow'), [_game, _chat]);
      expect(after(null), [_game, _chat]);
      expect(after('time_limit', undo: true), [_game, _chat]);
    });

    test('app groups: the same group in either letter case is one group', () {
      Map<String, dynamic> groups(List<String> ids) => {
            'appGroupRules': [
              for (final id in ids) {'groupId': id, 'action': 'block'},
            ],
          };
      final merged = merge(groups(['AB']), groups(['AB', 'CD']), groups(['ab', 'EF']));
      expect([for (final rule in merged.appGroupRules) rule.groupId], ['ab', 'EF', 'CD']);
    });
  });

  group('Edit rules', () {
    final save = find.byKey(const ValueKey('rules-save-button'));
    bool dirty(WidgetTester tester) => tester.widget<FilledButton>(save).onPressed != null;
    Finder field(String label) => find.widgetWithText(TextField, label);
    String text(WidgetTester tester, String label) => tester.widget<TextField>(field(label)).controller!.text;
    const blockedSites = 'Blocked domains (comma-separated)';

    Future<void> openSites(WidgetTester tester, _Server server) async {
      await pump(tester, server, const RulesEditorScreen(childId: 'child-1'));
      await openRule(tester, RulesSection.webFilter);
      await tester.scrollUntilVisible(field(blockedSites), 200, scrollable: find.byType(Scrollable).first);
    }

    testWidgets('two parents, two different rules: both are kept', (tester) async {
      final server = _Server(apps: [_rule(_game, 'block')], routines: [_routine('r1', 'Homework')]);
      await openSites(tester, server);
      server.others.add((rules) => {
            ..._otherSets(_rule(_chat, 'block'))(rules),
            'routines': [_routine('r1', 'Homework', end: '19:00'), _routine('r2', 'Dinner')],
            'alwaysAllowedApps': ['com.maps'],
          });
      await tester.enterText(field(blockedSites), 'bad.org');
      await tester.pumpAndSettle();
      await tester.tap(save);
      await settle(tester);

      expect(server.saves, 2, reason: 'refused once, then sent again on the newest rules');
      expect(server.apps, {_game: 'block', _chat: 'block'});
      expect(server.routines, {'r1': 'Homework 19:00', 'r2': 'Dinner 18:00'});
      expect(server.rules['alwaysAllowedApps'], ['com.maps']);
      expect(server.webFilter['blockedDomains'], ['bad.org']);
      expect(find.text('Rules saved'), findsOneWidget);
      expect(dirty(tester), isFalse);
    });

    testWidgets('the page shows the addresses the way the server stored them', (tester) async {
      final server = _Server();
      await openSites(tester, server);
      await tester.enterText(field(blockedSites), 'Example.COM, https://bad.org/');
      await tester.pumpAndSettle();
      await tester.tap(save);
      await settle(tester);

      expect(text(tester, blockedSites), 'bad.org, example.com');
      expect(dirty(tester), isFalse);
      expect(server.saves, 1);
    });

    testWidgets('after a save, a reading from before it changes nothing',
        (tester) async {
      final server = _Server()..answersWithRules = false;
      await openSites(tester, server);
      final before = server.rules;
      await tester.enterText(field(blockedSites), 'bad.org');
      await tester.pumpAndSettle();
      var readings = 0;
      server.reading = () => readings++ == 0 ? const FakeHttpError(500) : before;
      await tester.tap(save);
      await settle(tester);
      expect(readings, greaterThan(1));
      expect(text(tester, blockedSites), 'bad.org');
      expect(dirty(tester), isFalse);

      server.reading = null;
      ProviderScope.containerOf(tester.element(save), listen: false).invalidate(rulesProvider('child-1'));
      await settle(tester);
      server.api.requests.clear();
      await tester.enterText(field(blockedSites), 'bad.org, more.org');
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pump(const Duration(milliseconds: 50));
      expect(server.api.requests.first.method, 'PATCH', reason: 'the newest version is known, so nothing is read first');
      await settle(tester);
    });

    testWidgets('an answer without the rules: they are read, and shown', (tester) async {
      final server = _Server()..answersWithRules = false;
      await openSites(tester, server);
      await tester.enterText(field(blockedSites), 'Example.COM, https://bad.org/');
      await tester.pumpAndSettle();
      await tester.tap(save);
      await settle(tester);

      expect(text(tester, blockedSites), 'bad.org, example.com');
      expect(dirty(tester), isFalse);
    });

    testWidgets('what the parent types during a save stays, and the next save keeps the other parent\'s change',
        (tester) async {
      final server = _Server();
      await openSites(tester, server);
      server.hold = Completer();
      await tester.enterText(field(blockedSites), 'Example.COM');
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pump();
      await tester.enterText(field(blockedSites), 'Example.COM, new.example');
      server.hold!.complete();
      server.hold = null;
      await settle(tester);

      expect(text(tester, blockedSites), 'Example.COM, new.example');
      expect(dirty(tester), isTrue);

      server.otherParent({
        'webFilter': {
          'blockedDomains': ['example.com', 'theirs.example'],
        },
      });
      await tester.tap(save);
      await settle(tester);
      expect(server.webFilter['blockedDomains'], ['example.com', 'new.example', 'theirs.example']);
      expect(text(tester, blockedSites), 'example.com, new.example, theirs.example');
    });

    testWidgets('the same limit changed in two ways: the newest state, the sentence, and the other edits stay',
        (tester) async {
      final server = _Server(apps: [_rule(_game, 'block')]);
      await openSites(tester, server);
      await tester.enterText(field(blockedSites), 'bad.org');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(SwitchListTile, 'Enforce SafeSearch'));
      await tester.pumpAndSettle();
      server.others.add((_) => {
            'webFilter': {
              'blockedDomains': ['theirs.example'],
            },
            'screenTime': {'dailyLimitMinutes': 45},
          });
      // The other parent's list and limit are news; the change below is on the same limit.
      await backToRules(tester);
      await tester.pumpAndSettle();
      await openRule(tester, RulesSection.limits);
      final slider = tester.widget<Slider>(find.byType(Slider).first);
      slider.onChanged!(slider.min);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await settle(tester);

      expect(find.text(_together), findsOneWidget);
      expect(find.byKey(const ValueKey('rules-save-retry')), findsNothing);
      expect(server.saves, 1, reason: 'nothing is guessed');
      expect(tester.widget<Slider>(find.byType(Slider).first).value, 45);
      expect(dirty(tester), isTrue, reason: 'the address and SafeSearch are still to be saved');

      await tester.tap(save);
      await settle(tester);
      expect(find.text(_together), findsNothing);
      expect((server.rules['screenTime'] as Map)['dailyLimitMinutes'], 45);
      expect(server.webFilter['safeSearchEnforced'], isFalse);
      expect(server.webFilter['blockedDomains'], ['bad.org', 'theirs.example']);
    });

    testWidgets('refused twice: the known error with Retry, and the edits stay', (tester) async {
      final server = _Server();
      await openSites(tester, server);
      server.others
        ..add(_otherSets(_rule(_chat, 'block')))
        ..add(_otherSets(_rule(_game, 'block')));
      await tester.enterText(field(blockedSites), 'bad.org');
      await tester.pumpAndSettle();
      await tester.tap(save);
      await settle(tester);

      expect(server.saves, 2);
      expect(find.byKey(const ValueKey('rules-save-retry')), findsOneWidget);
      expect(find.text(_together), findsNothing);
      expect(text(tester, blockedSites), 'bad.org');

      await tester.tap(find.byKey(const ValueKey('rules-save-retry')));
      await settle(tester);
      expect(server.webFilter['blockedDomains'], ['bad.org']);
      expect(server.apps, {_chat: 'block', _game: 'block'});
    });
  });

  group('Apps list', () {
    Finder word(String action, String packageId) => find.byKey(ValueKey('appAction-$action-$packageId'));
    bool chosen(WidgetTester tester, String action, String packageId) =>
        tester.widget(word(action, packageId)) is FilledButton;

    Future<void> open(WidgetTester tester, _Server server) => pump(
          tester,
          server,
          Scaffold(
            body: SingleChildScrollView(
              child: Consumer(builder: (context, ref, _) {
                final rules = ref.watch(rulesProvider('child-1')).valueOrNull;
                if (rules == null) return const SizedBox.shrink();
                return ChildAppsList(
                  childId: 'child-1',
                  ruleSet: rules,
                  report: const InstalledAppsReport(apps: [
                    InstalledApp(packageId: _chat, label: 'Telegram'),
                    InstalledApp(packageId: _game, label: 'Roblox'),
                  ]),
                );
              }),
            ),
          ),
        );

    testWidgets('two parents, two apps: both are kept', (tester) async {
      final server = _Server();
      await open(tester, server);
      server.others.add(_otherSets(_rule(_game, 'time_limit', 30)));
      await tester.tap(word('block', _chat));
      await settle(tester);
      expect(server.apps, {_game: 'time_limit30', _chat: 'block'});
      expect(chosen(tester, 'time_limit', _game), isTrue);
      expect(chosen(tester, 'block', _chat), isTrue);
      expect(find.text(_together), findsNothing);
    });

    testWidgets('one app, two answers: the newest state and the sentence, and the next tap decides', (tester) async {
      final server = _Server();
      await open(tester, server);
      server.others.add(_otherSets(_rule(_chat, 'time_limit', 30)));
      await tester.tap(word('block', _chat));
      await settle(tester);
      expect(server.saves, 1);
      expect(server.apps, {_chat: 'time_limit30'});
      expect(find.text(_together), findsOneWidget);
      expect(chosen(tester, 'time_limit', _chat), isTrue);

      await tester.tap(word('block', _chat));
      await settle(tester);
      expect(server.apps, {_chat: 'block'});
    });

    testWidgets('Undo takes back this app only, and keeps what the other parent changed since', (tester) async {
      final server = _Server();
      await open(tester, server);
      await tester.tap(word('block', _chat));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 400));
      server.otherParent(_otherSets(_rule(_game, 'block'))(server.rules));
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(server.apps, {_game: 'block'});
    });

    for (final action in ['block', 'time_limit']) {
      testWidgets('$action on an always allowed app: off that list in the same save, and Undo puts it back',
          (tester) async {
        final server = _Server(apps: [if (action == 'block') _rule(_chat, 'time_limit', 30)]);
        server.rules['alwaysAllowedApps'] = [_game, _chat];
        await open(tester, server);
        await tester.tap(word(action, _chat));
        if (action == 'time_limit') {
          await settle(tester);
          await tester.tap(find.byKey(const ValueKey('appSheetLimit-60')));
        }
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 400));
        expect(server.saves, 1);
        expect(server.apps[_chat], startsWith(action));
        expect(server.rules['alwaysAllowedApps'], [_game]);
        await tester.tap(find.text('Undo'));
        await settle(tester);
        expect(server.apps, {if (action == 'block') _chat: 'time_limit30'});
        expect(server.rules['alwaysAllowedApps'], [_game, _chat]);
      });
    }

    testWidgets('Undo after the other parent changed the same app: their choice stays', (tester) async {
      final server = _Server();
      await open(tester, server);
      await tester.tap(word('block', _chat));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 400));
      server.otherParent(_otherSets(_rule(_chat, 'time_limit', 60))(server.rules));
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(server.apps, {_chat: 'time_limit60'});
      expect(find.text(_together), findsOneWidget);
      expect(chosen(tester, 'time_limit', _chat), isTrue);
    });

    testWidgets('refused twice: the known error, and the page shows what it showed before', (tester) async {
      final server = _Server();
      await open(tester, server);
      server.others
        ..add(_otherSets(_rule(_game, 'block')))
        ..add(_otherSets(_rule(_game, 'time_limit', 15)));
      await tester.tap(word('block', _chat));
      await settle(tester);
      expect(server.saves, 2);
      expect(server.apps, {_game: 'time_limit15'});
      expect(chosen(tester, 'allow', _chat), isTrue);
      expect(find.text('Telegram blocked'), findsNothing);
      expect(find.text(_together), findsNothing);
    });
  });

  group('a request to open an app', () {
    final ways = <(String, Widget Function(), Finder)>[
      (
        'the alert',
        () => AlertDetailScreen(alertId: 'a1', initialAlert: Alert.fromJson(_Server.request)),
        find.byKey(const ValueKey('access-allow')),
      ),
      ('Home', () => const HomeP07Screen(), find.byKey(const ValueKey('homeReqAllow-a1'))),
    ];
    for (final (name, page, allow) in ways) {
      testWidgets('Allow on $name keeps what the other parent did to another app', (tester) async {
        final server = _Server(apps: [_rule(_chat, 'block')]);
        await pump(tester, server, page());
        server.others.add(_otherSets(_rule(_game, 'block')));
        await tester.tap(allow);
        await settle(tester);
        expect(server.apps, {_chat: 'allow', _game: 'block'});
        expect(server.api.calls('POST', '/v1/alerts/a1/ack'), hasLength(1));
      });

      testWidgets('Allow on $name while the other parent sets a time limit: nothing is guessed', (tester) async {
        final server = _Server(apps: [_rule(_chat, 'block')]);
        await pump(tester, server, page());
        server.others.add(_otherSets(_rule(_chat, 'time_limit', 30)));
        await tester.tap(allow);
        await settle(tester);
        expect(server.saves, 1);
        expect(server.apps, {_chat: 'time_limit30'});
        expect(find.text(_together), findsOneWidget);
        expect(server.api.calls('POST', '/v1/alerts/a1/ack'), isEmpty);
      });

      testWidgets('Allow on $name is not sent again after a sign-out', (tester) async {
        final server = _Server(apps: [_rule(_chat, 'block')]);
        await pump(tester, server, page());
        final container = ProviderScope.containerOf(tester.element(allow), listen: false);
        final session = container.read(sessionScopeControllerProvider);
        server.others.add((rules) {
          unawaited(session.advance());
          return _otherSets(_rule(_game, 'block'))(rules);
        });
        await tester.runAsync(() async {
          await tester.tap(allow);
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await settle(tester);
        expect(server.saves, 1);
        expect(server.apps, {_chat: 'block', _game: 'block'});
        expect(server.api.calls('POST', '/v1/alerts/a1/ack'), isEmpty);
      });

      for (final signsOut in [true, false]) {
        final then = signsOut ? 'after a sign-out the request is not marked as answered' : 'the request is answered';
        testWidgets('Allow on $name, already allowed by the other parent: $then', (tester) async {
          final server = _Server(apps: [_rule(_chat, 'allow')]);
          await pump(tester, server, page());
          (server.rules['appRules'] as List).single['appName'] = 'Telegram';
          final session = ProviderScope.containerOf(tester.element(allow), listen: false)
              .read(sessionScopeControllerProvider);
          server.reading = () {
            server.reading = null;
            if (signsOut) unawaited(session.advance());
            return server.rules;
          };
          await tester.runAsync(() async {
            await tester.tap(allow);
            await Future<void>.delayed(const Duration(milliseconds: 50));
          });
          await settle(tester);
          expect(server.saves, 0);
          expect(server.api.calls('POST', '/v1/alerts/a1/ack'), hasLength(signsOut ? 0 : 1));
        });

        testWidgets('Allow on $name, saved late: $then', (tester) async {
          final server = _Server(apps: [_rule(_chat, 'block')])..hold = Completer();
          await pump(tester, server, page());
          final session = ProviderScope.containerOf(tester.element(allow), listen: false)
              .read(sessionScopeControllerProvider);
          await tester.tap(allow);
          for (var i = 0; i < 5; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          expect(server.saves, 1);
          if (signsOut) unawaited(session.advance());
          server.hold!.complete();
          await settle(tester);
          expect(server.apps, {_chat: 'allow'});
          expect(server.api.calls('POST', '/v1/alerts/a1/ack'), hasLength(signsOut ? 0 : 1));
        });
      }
    }

    testWidgets('Keep blocked keeps what the other parent did to another app', (tester) async {
      final server = _Server();
      await pump(tester, server, ways.first.$2());
      server.others.add(_otherSets(_rule(_game, 'time_limit', 15)));
      await tester.tap(find.byKey(const ValueKey('access-keep-blocked')));
      await settle(tester);
      expect(server.apps, {_game: 'time_limit15', _chat: 'block'});
    });
  });

  for (final signsOut in [true, false]) {
    testWidgets('an app group and the other parent\'s change to an app: ${signsOut ? 'no second try after a sign-out' : 'both are kept'}',
        (tester) async {
      final server = _Server();
      await pump(
        tester,
        server,
        Scaffold(
          body: AppGroupsSection(
            device: Device.fromJson({
              'id': 'dev-1',
              'childId': 'child-1',
              'platform': 'ios',
              'model': 'iPhone 13',
              'status': 'online',
              'setup': {
                'reportedAt': '2026-11-12T05:00:00.000Z',
                'features': <String, String>{},
                'missing': <String>[],
                'groups': [
                  {'id': 'G1', 'label': 'Games', 'apps': 3, 'categories': 1, 'sites': 0},
                ],
              },
            }),
          ),
        ),
      );
      final group = find.byKey(const ValueKey('appGroup-G1'));
      final session =
          ProviderScope.containerOf(tester.element(group), listen: false).read(sessionScopeControllerProvider);
      server.others.add((rules) {
        if (signsOut) unawaited(session.advance());
        return _otherSets(_rule(_chat, 'block'))(rules);
      });
      await tester.runAsync(() async {
        await tester.tap(group);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await settle(tester);
      expect(server.saves, signsOut ? 1 : 2);
      expect(server.apps, {_chat: 'block'});
      expect(server.rules['appGroupRules'] ?? [], hasLength(signsOut ? 0 : 1));
    });
  }

  testWidgets('a new app that the other parent limits while this one blocks it: nothing is guessed', (tester) async {
    final server = _Server();
    await pump(
      tester,
      server,
      AlertDetailScreen(
        alertId: 'n1',
        initialAlert: Alert.fromJson({
          ...alertJson('n1', 'info', 'install_request', 'New app installed', DateTime.now()),
          'metadata': {'packageId': _chat, 'appName': 'Telegram'},
        }),
      ),
    );
    server.others.add(_otherSets(_rule(_chat, 'time_limit', 30)));
    await tester.tap(find.byKey(const ValueKey('newAppBlock')));
    await settle(tester);
    expect(server.apps, {_chat: 'time_limit30'});
    expect(find.text(_together), findsOneWidget);
    expect(find.byKey(const ValueKey('newAppBlocked')), findsNothing);
  });
}
