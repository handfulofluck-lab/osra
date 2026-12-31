import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #2544: the alert for an app that is already on the child's phone.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Map<String, dynamic> newApp(String category, {String? packageId = 'org.telegram.messenger'}) => {
        ...alertJson('n1', 'info', category, 'New app installed', DateTime.now()),
        'metadata': {if (packageId != null) 'packageId': packageId, 'appName': 'Telegram'},
      };

  Map<String, dynamic> rules(List<Map<String, dynamic>> appRules) =>
      {...ruleSetPayload('child-1'), 'rulesVersion': 3, 'appRules': appRules};

  Map<String, dynamic> guardian(List<String> permissions) {
    final family = familyMeTwoChildren();
    return {
      ...family,
      'parent': {...family['parent'] as Map<String, dynamic>, 'role': 'guardian', 'permissions': permissions},
    };
  }

  /// Lets the chains of made-up answers (family, alerts, rules) finish.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  Future<void> pump(WidgetTester tester, Widget home, FakeApiClient api, {Locale locale = const Locale('en')}) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(home,
          locale: locale,
          textDirection: locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr),
    ));
    await settle(tester);
  }

  final page = find.byType(AlertDetailScreen);
  final block = find.byKey(const ValueKey('newAppBlock'));
  final blocked = find.byKey(const ValueKey('newAppBlocked'));
  final reviewed = find.byKey(const ValueKey('alertDetailMarkReviewed'));

  for (final category in ['install_request', 'app_first_used']) {
    final alert = Alert.fromJson(newApp(category));
    for (final (way, home) in [
      ('the notification', AlertDetailScreen(alertId: 'n1', initialAlert: alert)),
      ('the list', const AlertsP14Screen()),
      ('the older list', const AlertsScreen()),
    ]) {
      for (final locale in [const Locale('en'), const Locale('ar')]) {
        testWidgets('$category from $way has the same two buttons ($locale)', (tester) async {
          final l10n = lookupAppLocalizations(locale);
          await pump(tester, home, FakeApiClient(standardRoutes(alerts: [newApp(category)])), locale: locale);
          if (page.evaluate().isEmpty) {
            await tester.tap(find.text(l10n.alertTitleFor(category, '', isEnglish: false)).first);
            await settle(tester);
          }
          expect(page, findsOneWidget);
          expect(find.byType(AlertDialog), findsNothing);
          expect(find.descendant(of: block, matching: find.text(l10n.blockThisApp)), findsOneWidget);
          expect(find.descendant(of: reviewed, matching: find.text(l10n.alertMarkReviewed)), findsOneWidget);
          expect(find.text(l10n.allowAction), findsNothing);
        });
      }
    }
  }

  testWidgets('Block sends one rule for the app, in place of its time limit, and the page then says so', (tester) async {
    var saved = <Map<String, dynamic>>[
      {'packageId': 'org.telegram.messenger', 'appName': 'Telegram', 'action': 'time_limit', 'dailyLimitMinutes': 30},
      {'packageId': 'com.other', 'appName': 'Other', 'action': 'block'},
    ];
    final api = FakeApiClient({
      ...standardRoutes(alerts: [newApp('install_request')]),
      'GET /v1/rules/child-1': (_) => rules(saved),
      'PATCH /v1/rules/child-1': (req) {
        saved = [for (final rule in (req.data as Map)['appRules'] as List) Map<String, dynamic>.from(rule as Map)];
        return {'ok': true};
      },
    });
    await pump(tester, AlertDetailScreen(alertId: 'n1', initialAlert: Alert.fromJson(newApp('install_request'))), api);
    expect(blocked, findsNothing);

    await tester.tap(block);
    await settle(tester);

    expect(api.calls('PATCH', '/v1/rules/child-1').single.body.keys, ['appRules', 'expectedRulesVersion']);
    expect(saved.map((rule) => '${rule['packageId']} ${rule['action']}'),
        ['org.telegram.messenger block', 'com.other block']);
    expect(blocked, findsOneWidget);
    expect(block, findsNothing);
    expect(reviewed, findsOneWidget);
  });

  /// A server that keeps the rules and their version, and refuses a list built on older ones. [before] runs
  /// ahead of each PATCH, as another parent would. Version 0 is a child without a saved row.
  FakeApiClient server(
    List<Map<String, dynamic>> saved, {
    required int version,
    void Function(int patch, void Function(Map<String, dynamic> rule) otherParent)? before,
  }) {
    var patches = 0;
    void write(List<Map<String, dynamic>> next) {
      saved
        ..clear()
        ..addAll(next);
      version++;
    }

    return FakeApiClient({
      ...standardRoutes(alerts: [newApp('install_request')]),
      'GET /v1/rules/child-1': (_) => {
            ...rules([...saved]),
            'rulesVersion': version > 0 ? version : null,
            if (version == 0) 'socialMonitoringOrigin': 'seeded',
          },
      'PATCH /v1/rules/child-1': (req) {
        before?.call(++patches, (rule) => write([...saved, rule]));
        final body = req.data as Map;
        if (body['expectedRulesVersion'] != version) return const FakeHttpError(409);
        write([for (final rule in body['appRules'] as List) Map<String, dynamic>.from(rule as Map)]);
        return {'ok': true};
      },
    });
  }

  Map<String, dynamic> blockRule(String packageId) =>
      {'packageId': packageId, 'appName': packageId, 'action': 'block'};
  Iterable<Object?> sentVersions(FakeApiClient api) =>
      api.calls('PATCH', '/v1/rules/child-1').map((call) => call.body['expectedRulesVersion']);
  final telegram = AlertDetailScreen(alertId: 'n1', initialAlert: Alert.fromJson(newApp('install_request')));

  testWidgets('two parents block two apps at the same time: both stay', (tester) async {
    final saved = [blockRule('com.a')];
    final api = server(saved, version: 7, before: (patch, otherParent) {
      if (patch == 1) otherParent(blockRule('com.b'));
    });
    await pump(tester, telegram, api);
    await tester.tap(block);
    await settle(tester);
    expect(sentVersions(api), [7, 8]);
    expect(saved.map((rule) => rule['packageId']), ['com.a', 'com.b', 'org.telegram.messenger']);
    expect(blocked, findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('the other parent blocks the same app first: nothing more is sent', (tester) async {
    final saved = <Map<String, dynamic>>[];
    final api = server(saved, version: 7, before: (_, otherParent) => otherParent(blockRule('org.telegram.messenger')));
    await pump(tester, telegram, api);
    await tester.tap(block);
    await settle(tester);
    expect(sentVersions(api), [7]);
    expect(saved, hasLength(1));
    expect(blocked, findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('rules that change twice: the known error, and no "blocked" line', (tester) async {
    final saved = <Map<String, dynamic>>[];
    final api = server(saved, version: 7, before: (patch, otherParent) => otherParent(blockRule('com.$patch')));
    await pump(tester, telegram, api);
    await tester.tap(block);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(sentVersions(api), [7, 8]);
    expect(saved.map((rule) => rule['packageId']), ['com.1', 'com.2']);
    expect(find.text(lookupAppLocalizations(const Locale('en')).blockFailed), findsOneWidget);
    expect(blocked, findsNothing);
    expect(tester.widget<FilledButton>(block).onPressed, isNotNull);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('rules without a version are never written over', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(alerts: [newApp('install_request')]),
      'GET /v1/rules/child-1': (_) => {...rules([]), 'rulesVersion': null, 'socialMonitoringOrigin': 'submitted'},
    });
    await pump(tester, telegram, api);
    await tester.tap(block);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty);
    expect(find.text(lookupAppLocalizations(const Locale('en')).blockFailed), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  final notSaved = find.byKey(const ValueKey('unsavedChildNotice'));
  Finder open() => find.text('open');

  /// The alert's page on top of another one, so that the parent can go back.
  Future<ProviderContainer> pumpOnTop(WidgetTester tester, FakeApiClient api) async {
    await pump(
      tester,
      Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => telegram)),
            child: const Text('open'),
          ),
        ),
      ),
      api,
    );
    final container = ProviderScope.containerOf(tester.element(open()), listen: false);
    await tester.tap(open());
    await settle(tester);
    return container;
  }

  for (final signOut in [false, true]) {
    final leaves = signOut ? 'signs out' : 'goes back';

    Future<void> leave(WidgetTester tester, ProviderContainer container) async {
      if (signOut) {
        await tester.runAsync(() => container.read(sessionScopeControllerProvider).advance());
      } else {
        Navigator.of(tester.element(page)).pop();
      }
      await settle(tester);
    }

    testWidgets('the parent $leaves before a 409 arrives: nothing more is sent', (tester) async {
      final answer = Completer<dynamic>();
      final api = FakeApiClient({
        ...standardRoutes(alerts: [newApp('install_request')]),
        'GET /v1/rules/child-1': (_) => rules([]),
        'PATCH /v1/rules/child-1': (_) => FakeDeferred(answer.future),
      });
      final container = await pumpOnTop(tester, api);
      await tester.tap(block);
      await settle(tester);
      expect(api.calls('PATCH', '/v1/rules/child-1'), hasLength(1));
      await leave(tester, container);
      final reads = api.calls('GET', '/v1/rules/child-1').length;

      answer.complete(const FakeHttpError(409));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(api.calls('GET', '/v1/rules/child-1'), hasLength(reads));
      expect(api.calls('PATCH', '/v1/rules/child-1'), hasLength(1));
      expect(notSaved, signOut ? findsNothing : findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 12));
    });

    testWidgets('the parent $leaves while the rules are read again: no second save', (tester) async {
      final answer = Completer<dynamic>();
      var again = false;
      final api = FakeApiClient({
        ...standardRoutes(alerts: [newApp('install_request')]),
        'GET /v1/rules/child-1': (_) => again ? FakeDeferred(answer.future) : rules([]),
        'PATCH /v1/rules/child-1': (_) {
          again = true;
          return const FakeHttpError(409);
        },
      });
      final container = await pumpOnTop(tester, api);
      await tester.tap(block);
      await settle(tester);
      expect(api.calls('PATCH', '/v1/rules/child-1'), hasLength(1));
      await leave(tester, container);

      answer.complete(rules([]));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(api.calls('PATCH', '/v1/rules/child-1'), hasLength(1));
      expect(notSaved, signOut ? findsNothing : findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 12));
    });
  }

  testWidgets('a child without saved rules: the first save expects none', (tester) async {
    final saved = <Map<String, dynamic>>[];
    final api = server(saved, version: 0);
    await pump(tester, telegram, api);
    await tester.tap(block);
    await settle(tester);
    expect(sentVersions(api), [0]);
    expect(saved.single['packageId'], 'org.telegram.messenger');
    expect(blocked, findsOneWidget);
  });

  testWidgets('an app that is already blocked is not offered again', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(alerts: [newApp('install_request')]),
      'GET /v1/rules/child-1': (_) => rules([
            {'packageId': 'org.telegram.messenger', 'appName': 'Telegram', 'action': 'block'},
          ]),
    });
    await pump(tester, AlertDetailScreen(alertId: 'n1', initialAlert: Alert.fromJson(newApp('install_request'))), api);
    expect(blocked, findsOneWidget);
    expect(block, findsNothing);
  });

  testWidgets('a blocked app that is always allowed is open, so Block is offered and takes it off that list',
      (tester) async {
    const id = 'org.telegram.messenger';
    var saved = {
      ...rules([
        {'packageId': id, 'appName': 'Telegram', 'action': 'block'},
      ]),
      'alwaysAllowedApps': [id],
    };
    final api = FakeApiClient({
      ...standardRoutes(alerts: [newApp('install_request')]),
      'GET /v1/rules/child-1': (_) => saved,
      'PATCH /v1/rules/child-1': (request) => saved = savedRules(saved, Map<String, dynamic>.from(request.body)),
    });
    await pump(tester, AlertDetailScreen(alertId: 'n1', initialAlert: Alert.fromJson(newApp('install_request'))), api);
    expect(blocked, findsNothing);
    await tester.tap(block);
    await settle(tester);
    expect(saved['alwaysAllowedApps'], isEmpty);
    expect(blocked, findsOneWidget);
  });

  testWidgets('a refused block says so and leaves the button', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(alerts: [newApp('install_request')]),
      'GET /v1/rules/child-1': (_) => rules([]),
      'PATCH /v1/rules/child-1': (_) => const FakeHttpError(500),
    });
    await pump(tester, AlertDetailScreen(alertId: 'n1', initialAlert: Alert.fromJson(newApp('install_request'))), api);
    await tester.tap(block);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(api.calls('PATCH', '/v1/rules/child-1'), hasLength(1));
    expect(find.byType(SnackBar), findsOneWidget);
    expect(blocked, findsNothing);
    expect(tester.widget<FilledButton>(block).onPressed, isNotNull);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('without the app\'s id, or without the right to change rules, only "Mark as reviewed" is there',
      (tester) async {
    for (final (alert, family) in [
      (newApp('install_request', packageId: null), familyMeTwoChildren()),
      (newApp('install_request'), guardian(['alerts'])),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await pump(tester, AlertDetailScreen(alertId: 'n1', initialAlert: Alert.fromJson(alert)),
          FakeApiClient(standardRoutes(alerts: [alert], familyMe: family)));
      expect(block, findsNothing);
      expect(reviewed, findsOneWidget);
    }
  });

  test('it waits for nobody and stands with the other alerts, not under "Needs you"', () {
    for (final category in ['install_request', 'app_first_used']) {
      final alert = Alert.fromJson(newApp(category));
      expect(isP14RequestAlert(alert), isFalse);
      expect(p14NeedsParent(alert), isFalse);
    }
  });

  testWidgets('Home does not ask to allow an app that is already installed', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(alerts: [newApp('install_request')]),
      'GET /v1/alerts': (_) => {
            'items': [newApp('install_request')],
            'total': 1,
            'meta': {'total': 1, 'page': 1, 'limit': 50},
          },
    });
    await pump(tester, const HomeP07Screen(), api);
    expect(find.byKey(const ValueKey('homeReqAllow-n1')), findsNothing);
    expect(find.byKey(const ValueKey('homeReqKeepBlocked-n1')), findsNothing);
  });

  test('no language calls it a request', () {
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = lookupAppLocalizations(locale);
      for (final text in [l10n.alertTitleInstallRequest, l10n.alertCategoryInstallRequest]) {
        expect(
          text.toLowerCase(),
          isNot(matches(RegExp('request|طلب|istek|isteğ|demande|permintaan|درخواست'))),
          reason: '$locale',
        );
      }
    }
  });
}
