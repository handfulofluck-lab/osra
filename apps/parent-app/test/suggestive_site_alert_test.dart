import 'dart:async';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/features/alerts/suggestive_site_action.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

const _domain = 'example.com';
const _endpoint = '/v1/alerts/site-warning/block-site';
const _alertJson = <String, dynamic>{
  'id': 'site-warning',
  'childId': 'child-1',
  'deviceId': 'dev-1',
  'category': 'suggestive_site',
  'severity': 'warning',
  'title': 'Fallback title',
  'body': 'Server fallback body',
  'createdAt': '2026-12-13T00:00:00Z',
  'metadata': {
    'domain': _domain,
    'bodyKey': 'alertBodySuggestiveSite',
    'bodyParams': {'childName': 'Alex', 'site': _domain},
  },
};

final _alert = Alert.fromJson(_alertJson);
final _button =
    find.byKey(const ValueKey('suggestive-site-block-site-warning'));

Future<void> _pump(
  WidgetTester tester,
  FakeApiClient api,
  Widget screen, {
  Locale locale = const Locale('en'),
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(screen, locale: locale),
    ),
  );
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  // Flush the fake transport and the next-frame provider invalidation.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 30));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('formats an isolated hostname only inside the authenticated app', () {
    // Mutant: use the server's raw body in the app or copy the host to the lock
    // screen. The exact Arabic text and the absence of details in push both fail.
    final ar = lookupAppLocalizations(const Locale('ar'));
    expect(
      formatGeneralAlertBody(_alert, l10n: ar, localeName: 'ar'),
      'فُتح الموقع ${ltrIsolate(_domain)} على جهاز ${firstStrongIsolate('Alex')}.',
    );
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = lookupAppLocalizations(locale);
      final visible = VisibleAlert.from(_alert, l10n: l10n, isEnglish: false);
      expect(visible.title, l10n.alertTitleSuggestiveSite);
      expect(visible.body, l10n.alertPushBodyGeneric);
      expect(visible.body, isNot(contains(_domain)));
    }
    final invalid =
        _alert.copyWith(metadata: {'domain': 'https://example.com/path'});
    expect(suggestiveSiteDomain(invalid), isNull);
    expect(
      suggestiveSiteDomain(_alert.copyWith(metadata: {'domain': '192.0.2.4'})),
      isNull,
    );
    expect(
        formatGeneralAlertBody(invalid, l10n: ar, localeName: 'ar'), isEmpty);
  });

  testWidgets('a withheld site name leaves a full sentence and no block button',
      (tester) async {
    // Mutants: return an empty text without a site; show the sentence without the
    // server's mark; offer the button for a site the parent cannot see.
    final withheld = _alert.copyWith(metadata: {
      'siteNameWithheld': true,
      'bodyKey': 'alertBodySuggestiveSite',
      'bodyParams': {'childName': 'Alex'},
    });
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = lookupAppLocalizations(locale);
      String body(Alert alert) => formatGeneralAlertBody(alert,
          l10n: l10n, localeName: locale.languageCode);
      expect(body(withheld),
          l10n.alertBodySuggestiveSiteNoName(firstStrongIsolate('Alex')));
      expect(body(withheld.copyWith(metadata: {'siteNameWithheld': 'no'})),
          isEmpty);
      expect(
          body(_alert.copyWith(
              metadata: {..._alert.metadata, 'siteNameWithheld': true})),
          body(_alert));
    }
    final api = FakeApiClient(standardRoutes());
    await _pump(
        tester, api, Scaffold(body: SuggestiveSiteAction(alert: withheld)));
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets('waits for commit and follows the rule after removal',
      (tester) async {
    final response = Completer<Object?>();
    var hasBlockRule = false;
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => RuleSet(
            childId: 'child-1',
            webFilter:
                WebFilterRule(blockedDomains: hasBlockRule ? [_domain] : []),
          ).toJson(),
      'POST $_endpoint': (_) => FakeDeferred(response.future),
    });
    await _pump(
        tester, api, Scaffold(body: SuggestiveSiteAction(alert: _alert)));

    await tester.tap(_button);
    await _settle(tester);
    expect(tester.widget<FilledButton>(_button).onPressed, isNull);
    expect(find.text('Blocked'), findsNothing);
    await tester.tap(_button);
    expect(api.calls('POST', _endpoint), hasLength(1));
    expect(api.calls('POST', _endpoint).single.data, isNull);

    hasBlockRule = true;
    response.complete({'blocked': true});
    await _settle(tester);
    expect(find.text('Blocked'), findsOneWidget);
    // The rules response confirms the save while devices apply it separately.
    expect(
        find.text("Blocked for ${firstStrongIsolate('Alex')}"), findsOneWidget);
    expect(tester.widget<FilledButton>(_button).onPressed, isNull);

    // Mutant: latch the success on this alert instead of reading fresh rules.
    final container = ProviderScope.containerOf(tester.element(_button));
    hasBlockRule = false;
    container.invalidate(rulesProvider('child-1'));
    await _settle(tester);
    expect(find.text('Block this site'), findsOneWidget);
    expect(tester.widget<FilledButton>(_button).onPressed, isNotNull);
  });

  testWidgets('failed block remains retryable without pretending it succeeded',
      (tester) async {
    var shouldFail = true;
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => RuleSet(
            childId: 'child-1',
            webFilter:
                WebFilterRule(blockedDomains: shouldFail ? [] : [_domain]),
          ).toJson(),
      'POST $_endpoint': (_) =>
          shouldFail ? const FakeHttpError(409) : {'blocked': true},
    });
    await _pump(
        tester, api, Scaffold(body: SuggestiveSiteAction(alert: _alert)));
    await tester.tap(_button);
    await _settle(tester);
    expect(find.text("Couldn't block this site. Try again."), findsOneWidget);
    expect(find.text('Blocked'), findsNothing);
    expect(tester.widget<FilledButton>(_button).onPressed, isNotNull);

    shouldFail = false;
    await tester.tap(_button);
    await _settle(tester);
    expect(api.calls('POST', _endpoint), hasLength(2));
    expect(find.text("Couldn't block this site. Try again."), findsNothing);
    expect(find.text('Blocked'), findsOneWidget);
  });

  testWidgets('matches inherited custom blocks and respects allow precedence',
      (tester) async {
    var allowedDomains = <String>[];
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => RuleSet(
            childId: 'child-1',
            webFilter: WebFilterRule(
              blockedDomains: const [' *.EXAMPLE.com. '],
              allowedDomains: allowedDomains,
            ),
          ).toJson(),
    });
    final alert = _alert.copyWith(metadata: {'domain': 'www.example.com'});
    await _pump(
        tester, api, Scaffold(body: SuggestiveSiteAction(alert: alert)));
    expect(find.text('Blocked'), findsOneWidget);
    expect(tester.widget<FilledButton>(_button).onPressed, isNull);

    // Mutant: evaluate a broad block before the matching allow exception.
    final container = ProviderScope.containerOf(tester.element(_button));
    allowedDomains = ['example.com'];
    container.invalidate(rulesProvider('child-1'));
    await _settle(tester);
    expect(find.text('Block this site'), findsOneWidget);
    expect(tester.widget<FilledButton>(_button).onPressed, isNotNull);
  });

  testWidgets('requires alert and rules permission before showing the action',
      (tester) async {
    final family = familyMeTwoChildren();
    family['parent'] = {
      ...(family['parent'] as Map),
      'role': 'guardian',
      'permissions': ['alerts'],
    };
    final api = FakeApiClient(standardRoutes(familyMe: family));
    await _pump(
        tester, api, Scaffold(body: SuggestiveSiteAction(alert: _alert)));
    expect(_button, findsNothing);
    expect(api.calls('GET', '/v1/rules/child-1'), isEmpty);
  });

  testWidgets('shows the action on both alert feeds and full-screen detail',
      (tester) async {
    final api = FakeApiClient(standardRoutes(alerts: [_alertJson]));
    for (final screen in [
      const AlertsScreen(),
      const AlertsP14Screen(),
      AlertDetailScreen(alertId: _alert.id, initialAlert: _alert),
    ]) {
      await _pump(tester, api, screen);
      expect(_button, findsOneWidget);
      expect(find.textContaining(_domain), findsOneWidget);
    }
  });

  for (final (locale, name) in [
    (const Locale('en'), 'Sara'),
    (const Locale('ar'), 'سارة'),
  ]) {
    testWidgets(
        'long-host warning detail at 320 dp and 200% ${locale.languageCode}',
        (tester) async {
      // Mutant: force the domain into a single non-wrapping row or remove
      // bidi isolation in the rendered detail body.
      const host = 'long-website-name-for-parent-alerts.example.com';
      final alertJson = {
        ..._alertJson,
        'metadata': {
          'domain': host,
          'bodyKey': 'alertBodySuggestiveSite',
          'bodyParams': {'childName': name, 'site': host},
        },
      };
      final alert = Alert.fromJson(alertJson);
      final api = FakeApiClient(standardRoutes(
        familyMe: familyMeTwoChildren(alexName: name),
        alerts: [alertJson],
      ));
      tester.view.physicalSize = const Size(320, 1150);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });

      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(
          RepaintBoundary(
            key: const ValueKey('frameRoot'),
            child: AlertDetailScreen(
              alertId: alert.id,
              initialAlert: alert,
              nowProvider: () => DateTime(2026, 12, 13, 1),
            ),
          ),
          locale: locale,
          textDirection: locale.languageCode == 'ar'
              ? TextDirection.rtl
              : TextDirection.ltr,
          theme: withFrameFonts(AppTheme.light),
        ),
      ));
      await _settle(tester);

      final l10n = lookupAppLocalizations(locale);
      expect(find.text(l10n.alertTitleSuggestiveSite), findsOneWidget);
      expect(
        find.text(l10n.alertBodySuggestiveSite(
            firstStrongIsolate(name), ltrIsolate(host))),
        findsOneWidget,
      );
      expect(find.text(l10n.alertActionBlockSite), findsOneWidget);
      expect(tester.takeException(), isNull);
      await maybeCaptureFrame(
          tester, '1817-detail-${locale.languageCode}-320-200.png');
    });
  }
}
