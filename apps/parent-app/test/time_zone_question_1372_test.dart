import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart' show Alert;
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/settings/settings_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1372: a time zone that ends OSRA for a child is asked about, by name, before it is saved; and a zone the server
/// filled by itself is asked about on Home until the owner answers.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const route = 'PATCH /v1/family/me';
  const back = ValueKey('endOsraZoneBack');
  const confirm = ValueKey('endOsraZoneConfirm');
  const card = ValueKey('timeZoneQuestionCard');
  const newYork = 'America/New_York';
  final en = lookupAppLocalizations(const Locale('en'));

  List<Map<String, String>> named(List<String> names) => [for (final n in names) {'id': n, 'displayName': n}];

  Map<String, dynamic> me(String zone, {List<String> asksFor = const [], bool others = true}) {
    final base = familyMeTwoChildren();
    return {
      ...base,
      'family': {
        ...(base['family'] as Map<String, dynamic>),
        'timezone': zone,
        'timezoneSource': asksFor.isEmpty ? 'parent' : 'device',
        'utcOffsetMinutes': 0,
        if (asksFor.isNotEmpty) 'timezoneQuestion': {'children': named(asksFor), 'otherParents': others},
      },
    };
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  Future<FakeApiClient> pump(WidgetTester tester, Widget screen, Map<String, dynamic> Function() family,
      Object? Function(RecordedRequest) answer, {Locale locale = const Locale('en'), double textScale = 1, bool dark = false}) async {
    final api = FakeApiClient({...standardRoutes(), 'GET /v1/family/me': (_) => family(), route: answer});
    tester.view.physicalSize = Size(textScale == 1 ? 400 : 320, 1600);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
        builder: (_, body) => RepaintBoundary(key: const ValueKey('frameRoot'), child: body),
        home: screen,
      ),
    ));
    await settle(tester);
    return api;
  }

  Object? refuseFirst(RecordedRequest request, List<String> names) => request.body['confirmEndsProtection'] == true
      ? {'family': {'id': 'fam-1', 'timezone': request.body['timezone'], 'timezoneSource': 'parent'}}
      : FakeHttpError(409, {'error': 'timezone_closes_child', 'children': named(names), 'otherParents': true});

  Future<void> pick(WidgetTester tester, Key search, String city) async {
    await tester.enterText(find.byKey(search), city);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('$city (').last);
    await settle(tester);
  }

  Future<void> pickInSettings(WidgetTester tester) async {
    final row = find.byKey(const ValueKey('settingsRow-timeZone'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await pick(tester, const ValueKey('settingsTimezoneSearch'), 'New York');
  }

  // Mutants: confirm on the first try; save when "Go back" is tapped; leave a child's name out.
  testWidgets('Settings: the owner is asked, with every name, and only the confirmation saves', (tester) async {
    final api = await pump(tester, const SettingsScreen(), () => me('Asia/Dubai'), (r) => refuseFirst(r, ['Layla', 'Omar']));
    await pickInSettings(tester);
    expect(api.calls('PATCH', '/v1/family/me').single.body, {'timezone': newYork});
    expect(find.text(en.endOsraZoneTitle), findsOneWidget);
    expect(find.textContaining('Layla'), findsWidgets);
    expect(find.textContaining('Omar'), findsWidgets);
    expect(find.textContaining('New York (GMT'), findsWidgets);
    expect(find.textContaining('America/'), findsNothing);
    expect(find.text(en.endOsraOthersTold), findsOneWidget);
    expect(find.text(en.endOsraConfirmChildren), findsOneWidget);
    expect(tester.widget(find.byKey(back)), isA<FilledButton>());
    await tester.tap(find.byKey(back));
    await settle(tester);
    expect(api.calls('PATCH', '/v1/family/me'), hasLength(1));
    expect(find.text('Dubai (GMT+4)'), findsOneWidget);

    await pickInSettings(tester);
    await tester.tap(find.byKey(confirm));
    await settle(tester);
    expect(api.calls('PATCH', '/v1/family/me').last.body, {'timezone': newYork, 'confirmEndsProtection': true});
  });

  // Mutants: show the card always; hide it after the first look; let "Go back" only close it.
  testWidgets('Home: the question stays, and the right zone takes it away', (tester) async {
    var family = me(newYork, asksFor: ['Layla'], others: false);
    final api = await pump(tester, const DashboardScreen(), () => family, (request) {
      family = me(request.body['timezone'] as String);
      return {'family': {'id': 'fam-1', 'timezone': request.body['timezone'], 'timezoneSource': 'parent'}};
    });
    expect(find.byKey(card), findsOneWidget);
    expect(find.text(en.endOsraOthersTold), findsNothing);
    await tester.tap(find.byKey(back));
    await tester.pumpAndSettle();
    expect(api.calls('PATCH', '/v1/family/me'), isEmpty);
    await pick(tester, const ValueKey('homeTimezoneSearch'), 'Dubai');
    expect(api.calls('PATCH', '/v1/family/me').single.body, {'timezone': 'Asia/Dubai'});
    expect(find.byKey(card), findsNothing);
  });

  testWidgets('Home: the confirmation is sent with the zone in question', (tester) async {
    var family = me(newYork, asksFor: ['Layla']);
    final api = await pump(tester, const DashboardScreen(), () => family, (request) {
      family = me(newYork);
      return {'family': {'id': 'fam-1', 'timezone': newYork, 'timezoneSource': 'parent'}};
    });
    await tester.tap(find.byKey(confirm));
    await settle(tester);
    expect(api.calls('PATCH', '/v1/family/me').single.body, {'timezone': newYork, 'confirmEndsProtection': true});
    expect(find.byKey(card), findsNothing);
  });

  testWidgets('the new Home shows the question too', (tester) async {
    await pump(tester, const HomeP07Screen(), () => me(newYork, asksFor: ['Layla']), (_) => null);
    expect(find.byKey(card), findsOneWidget);
  });

  testWidgets('Home: no question, no card', (tester) async {
    await pump(tester, const DashboardScreen(), () => me('Asia/Dubai'), (_) => null);
    expect(find.byKey(card), findsNothing);
  });

  for (final (locale, dark) in [(const Locale('en'), false), (const Locale('ar'), false), (const Locale('ar'), true)]) {
    final name = '${locale.languageCode}${dark ? '-dark' : ''}';
    testWidgets('frame home question $name 320 px 200%', (tester) async {
      await pump(tester, const DashboardScreen(), () => me(newYork, asksFor: ['Layla', 'Omar']), (_) => null,
          locale: locale, textScale: 2, dark: dark);
      expect(find.byKey(card), findsOneWidget);
      expect(tester.takeException(), isNull);
      await maybeCaptureFrame(tester, '1372-zone-home-$name-320-200.png');
    });
  }

  // Mutants: ask a parent who cannot answer; show the owner the text for the others.
  test('the alert asks the owner and tells the others, in every language', () {
    final alert = Alert.fromJson({
      'id': 'a1', 'childId': 'c1', 'severity': 'critical', 'category': 'tamper',
      'title': "Check the family's time zone", 'body': 'server text', 'acknowledged': false,
      'createdAt': '2026-12-24T00:00:00.000Z',
      'metadata': {
        'type': 'time_zone_check',
        'bodyKey': 'alertBodyTimeZoneCheck',
        'bodyParams': {'child': 'Layla', 'zone': newYork},
      },
    });
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = lookupAppLocalizations(locale);
      String body({required bool owner}) =>
          formatGeneralAlertBody(alert, l10n: l10n, localeName: locale.languageCode, viewerIsOwner: owner);
      expect(body(owner: true), allOf(contains('Layla'), contains('GMT')), reason: '$locale');
      expect(body(owner: false), allOf(contains('Layla'), isNot(contains('GMT'))), reason: '$locale');
      expect(l10n.alertTitleFor('tamper', '', isEnglish: false, tamperType: 'time_zone_check'),
          l10n.alertTitleTimeZoneCheck);
    }
    expect(formatGeneralAlertBody(alert, l10n: en, localeName: 'en'), contains('The family owner is asked to check it.'));
  });
}
