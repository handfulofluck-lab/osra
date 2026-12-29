import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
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
      {...ruleSetPayload('child-1'), 'appRules': appRules};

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

    expect(api.calls('PATCH', '/v1/rules/child-1').single.body.keys, ['appRules']);
    expect(saved.map((rule) => '${rule['packageId']} ${rule['action']}'),
        ['com.other block', 'org.telegram.messenger block']);
    expect(blocked, findsOneWidget);
    expect(block, findsNothing);
    expect(reviewed, findsOneWidget);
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

  testWidgets('a refused block says so and leaves the button', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(alerts: [newApp('install_request')]),
      'PATCH /v1/rules/child-1': (_) => const FakeHttpError(500),
    });
    await pump(tester, AlertDetailScreen(alertId: 'n1', initialAlert: Alert.fromJson(newApp('install_request'))), api);
    await tester.tap(block);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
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
      expect(l10n.alertTitleInstallRequest, l10n.alertCategoryInstallRequest, reason: '$locale');
      expect(
        l10n.alertTitleInstallRequest.toLowerCase(),
        isNot(matches(RegExp('request|طلب|istek|isteğ|demande|permintaan|درخواست'))),
        reason: '$locale',
      );
    }
  });
}
