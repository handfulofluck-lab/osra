import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/app.dart' show appRoutes;
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/alerts_bulk_provider.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'spoken_controls.dart';

/// The Alerts page as one list: what waits for the parent first, then the history by day.
void main() {
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  final now = DateTime(2026, 12, 24, 15);

  Map<String, dynamic> alert(
    String id, {
    String child = 'child-1',
    String severity = 'info',
    String category = 'screen_time_exceeded',
    String title = 'Daily limit reached',
    Duration ago = const Duration(minutes: 5),
    bool acknowledged = false,
    Map<String, dynamic> metadata = const {},
  }) =>
      {
        'id': id,
        'childId': child,
        'severity': severity,
        'category': category,
        'title': title,
        'body': '',
        'metadata': metadata,
        'createdAt': now.subtract(ago).toUtc().toIso8601String(),
        'acknowledged': acknowledged,
        'attemptCount': 1,
      };

  Map<String, dynamic> request(String id, {Duration ago = const Duration(minutes: 10)}) => alert(
        id,
        category: 'app_blocked',
        title: 'Access requested',
        ago: ago,
        metadata: {'requestType': 'access', 'packageId': 'com.roblox.client', 'appName': 'Roblox'},
      );

  final sos = alert('sos', severity: 'critical', category: 'sos', title: 'SOS pressed', ago: const Duration(hours: 26));
  final site = alert('site', severity: 'warning', category: 'tamper', title: 'Tamper', ago: const Duration(minutes: 2));

  Future<FakeApiClient> pump(
    WidgetTester tester, {
    required List<Map<String, dynamic>> feed,
    List<Map<String, dynamic>>? unreviewed,
    int? feedTotal,
    int? unreviewedTotal,
    Locale locale = const Locale('en'),
    double width = 390,
    double textScale = 1,
    bool dark = false,
  }) async {
    tester.view.physicalSize = Size(width, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final open = unreviewed ?? [for (final a in feed) if (a['acknowledged'] != true) a];
    final api = FakeApiClient({
      ...standardRoutes(familyMe: {
        'family': {'id': 'fam-1', 'name': 'Family'},
        'children': [
          {'id': 'child-1', 'displayName': 'Layla', 'devices': <dynamic>[]},
          {'id': 'child-2', 'displayName': 'Sam', 'devices': <dynamic>[]},
        ],
      }),
      'GET /v1/alerts': (req) => req.query['ack'] == 'false'
          ? {'items': open, 'meta': {'total': unreviewedTotal ?? open.length, 'page': 1, 'limit': 50}}
          : {
              'items': req.query['page'] == '1' || req.query['page'] == 1 ? feed : <dynamic>[],
              'meta': {'total': feedTotal ?? feed.length, 'page': 1, 'limit': 20},
            },
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: RepaintBoundary(key: const ValueKey('frameRoot'), child: child),
        ),
        home: AlertsP14Screen(nowProvider: () => now, liveRefreshInterval: Duration.zero),
      ),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  Finder row(String id) => find.byKey(ValueKey('p14-row-$id'));
  double top(WidgetTester tester, Finder f) => tester.getTopLeft(f).dy;
  String count(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const ValueKey('p14-needs-you-count'))).data!;

  test('urgent, then requests, then check soon; the rest keeps the newest-first order', () {
    final split = splitP14Alerts([
      for (final a in [
        alert('old-info', ago: const Duration(days: 2)),
        site,
        request('req'),
        alert('info'),
        sos,
        alert('done', severity: 'critical', acknowledged: true, ago: const Duration(hours: 1)),
      ])
        Alert.fromJson(a),
    ], AlertsBulkState.empty);
    expect(split.needsYou.map((a) => a.id), ['sos', 'req', 'site']);
    expect(split.rest.map((a) => a.id), ['info', 'done', 'old-info']);
  });

  testWidgets('"Needs you" is first with its count, and an older alert there names its day', (tester) async {
    await pump(tester, feed: [site, alert('info'), request('req'), sos]);
    expect(count(tester), '3');
    final order = [find.byKey(const ValueKey('p14-needs-you')), row('sos'), row('req'), row('site'), find.text('Today'), row('info')];
    for (var i = 1; i < order.length; i++) {
      expect(top(tester, order[i - 1]), lessThan(top(tester, order[i])), reason: 'item $i');
    }
    // The SOS is from yesterday and no day heading stands above it.
    final time = tester.widget<Text>(find.byKey(const ValueKey('p14-time-sos'))).data!;
    expect(time.replaceAll(RegExp('[\u2066-\u2069]'), ''), 'Yesterday, 1:00\u00A0PM');
    expect(find.widgetWithText(FilledButton, 'Allow'), findsOneWidget);
  });

  // Mutant: building the group from the loaded page alone loses the old alert.
  testWidgets('an unreviewed alert older than the loaded page is still under "Needs you"', (tester) async {
    await pump(tester, feed: [alert('info')], unreviewed: [alert('info'), sos, alert('old-info', ago: const Duration(days: 9))], feedTotal: 60);
    expect(row('sos'), findsOneWidget);
    expect(count(tester), '1');
    // An old plain alert is not pulled out of its place in the history.
    expect(row('old-info'), findsNothing);
    expect(find.byKey(const ValueKey('p14-load-more')), findsOneWidget);
  });

  testWidgets('the count says "at least" while the server holds more than the app has loaded', (tester) async {
    await pump(tester, feed: [sos, site], unreviewedTotal: 70, feedTotal: 90);
    expect(count(tester), '\u20662+\u2069');
    await tester.tap(find.byKey(const ValueKey('p14-load-more')));
    await tester.pumpAndSettle();
    expect(count(tester), '2', reason: 'the whole feed is loaded');
  });

  testWidgets('marking all read moves the alerts to their day, Undo brings them back, an open SOS stays', (tester) async {
    await pump(tester, feed: [site, request('req'), sos]);
    await tester.tap(find.byKey(const ValueKey('alerts-overflow-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('alerts-menu-mark-all-read')));
    await tester.pumpAndSettle();
    expect(count(tester), '2');
    expect(top(tester, row('site')), greaterThan(top(tester, find.text('Today'))));

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(count(tester), '3');
    expect(find.text('Today'), findsNothing);
  });

  testWidgets('when nothing waits one line says so above the history', (tester) async {
    await pump(tester, feed: [alert('info')]);
    expect(find.text('Nothing needs you right now'), findsOneWidget);
    expect(row('info'), findsOneWidget);
  });

  testWidgets('a link to the old Requests tab opens the list, with the request in it', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts': (_) => {'items': [request('req')], 'total': 1, 'page': 1, 'limit': 20},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p14AlertsEnabledProvider.overrideWithValue(true),
      ],
      child: MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.light,
        routerConfig: GoRouter(initialLocation: '/alerts?segment=requests', routes: appRoutes),
      ),
    ));
    await tester.pumpAndSettle();
    expect(row('req'), findsOneWidget);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    for (final (width, scale, dark) in [(390.0, 1.0, false), (320.0, 2.0, true)]) {
      testWidgets('frame ${locale.languageCode} ${width.toInt()} x$scale', (tester) async {
        debugDisableShadows = false;
        try {
          await pump(
            tester,
            feed: [
              site,
              request('req'),
              sos,
              alert('sam', child: 'child-2', ago: const Duration(hours: 2)),
              alert('vpn', severity: 'warning', category: 'vpn_detected', title: 'VPN', acknowledged: true, ago: const Duration(hours: 25)),
              alert('sam2', child: 'child-2', ago: const Duration(hours: 27)),
            ],
            locale: locale,
            width: width,
            textScale: scale,
            dark: dark,
          );
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, 'alerts-${locale.languageCode}-${width.toInt()}.png');
          await tester.drag(find.byKey(const ValueKey('p14-alerts-list')), const Offset(0, -900));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, 'alerts-end-${locale.languageCode}-${width.toInt()}.png');
        } finally {
          debugDisableShadows = true;
        }
      });
    }
  }

  testWidgets('a newly installed app is not a request, and its row names the app and the child', (tester) async {
    await pump(tester, feed: [
      alert('install',
          category: 'install_request',
          title: 'New app installed',
          metadata: {
            'packageId': 'com.snapchat.android',
            'appName': 'Snapchat',
          }),
    ]);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.alertTitleInstallRequest), findsOneWidget);
    final words = tester
        .widgetList<Text>(find.descendant(of: row('install'), matching: find.byType(Text)))
        .map((t) => (t.data ?? '').replaceAll(RegExp('[\u2066-\u2069]'), ''));
    expect(words, containsAll(['Layla', "Snapchat was installed on Layla's phone."]));
    expect(find.text(l10n.alertsNothingNeedsYou), findsOneWidget);
  });

  testWidgets('a screen reader can use every control on the list', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, feed: [site, alert('info'), request('req'), sos, alert('old', ago: const Duration(days: 2))]);
    expect(unusableControls(tester, minSize: 48), isEmpty);
    handle.dispose();
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('a request at 320 px and 200 % text shows both answers whole: ${locale.languageCode}', (tester) async {
      await pump(tester, feed: [request('req')], locale: locale, width: 320, textScale: 2);
      final keep = find.byKey(const ValueKey('access-keep-blocked'));
      final allow = find.byKey(const ValueKey('access-allow'));
      for (final button in [allow, keep]) {
        final box = tester.getRect(button);
        final text = tester.getRect(find.descendant(of: button, matching: find.byType(Text)));
        expect(text.top, greaterThanOrEqualTo(box.top));
        expect(text.bottom, lessThanOrEqualTo(box.bottom), reason: 'the label is not cut');
      }
      expect(tester.getTopLeft(keep).dy, greaterThan(tester.getBottomLeft(allow).dy), reason: 'one under the other');
    });
  }
}
