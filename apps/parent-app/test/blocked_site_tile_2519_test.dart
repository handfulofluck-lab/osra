import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';

/// #2519: AlertTile and the P-14 Alerts list (_P14AlertRowCard) show the canonical blocked site
/// name under the title when the parent has a visible site name, and hide it completely when site
/// names are withheld, deleted, or off. On _P14AlertRowCard, 1-try cards keep the full sentence
/// (no duplicate site line), while 2+ tries show the site on its own line above the count line.
///
/// Mutants:
/// - Remove `visibleBlockedSiteForTile` from `AlertTile` or `_P14AlertRowCard`: visible-site rows fail.
/// - Show `p14-blocked-site-...` on 1-try cards: 1-try no-duplication assertion fails.
/// - Drop the `siteNameWithheld` or `siteNameDeleted` guard: privacy-guard rows fail.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await configureDateFormatting();
  });

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  String localIso(int year, int month, int day, int hour, int minute) =>
      DateTime(year, month, day, hour, minute).toUtc().toIso8601String();

  Alert webAlert(Map<String, dynamic> metadata, {String id = 'web-1'}) => Alert(
        id: id,
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'info',
        category: 'web_threat',
        title: 'Blocked site',
        body: 'This device tried to connect to a blocked site, and OSRA stopped it.',
        metadata: metadata,
        createdAt: DateTime.utc(2026, 12, 29, 8, 15),
      );

  Map<String, dynamic> webAlertJson({
    String id = 'al-web-2519',
    int attemptCount = 3,
    Map<String, dynamic>? metadata,
  }) =>
      {
        'id': id,
        'childId': 'child-1',
        'deviceId': 'dev-1',
        'severity': 'warning',
        'category': 'web_threat',
        'title': 'Blocked site',
        'body': 'This device tried to connect to a blocked site, and OSRA stopped it.',
        'metadata': metadata ??
            {
              'domain': 'youtube.com',
              'bodyKey': 'alertBodyWebThreat',
            },
        'createdAt': localIso(2026, 12, 29, 10, 0),
        'lastActivityAt': localIso(2026, 12, 29, 10, 15),
        'updatedAt': localIso(2026, 12, 29, 10, 15),
        'acknowledged': false,
        'attemptCount': attemptCount,
      };

  Widget wrapTile(
    Alert alert, {
    Locale locale = const Locale('en'),
    double textScale = 1.0,
  }) =>
      ProviderScope(
        child: MaterialApp(
          locale: locale,
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(body: AlertTile(alert: alert)),
        ),
      );

  Widget wrapP14(
    List<Map<String, dynamic>> alerts, {
    Locale locale = const Locale('en'),
    double textScale = 1.0,
  }) {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts': (req) {
        final childId = req.query['childId'];
        final items = [
          for (final a in alerts)
            if (childId == null || a['childId'] == childId) a,
        ];
        return {'items': items, 'total': items.length, 'page': 1, 'limit': 50};
      },
    });
    return ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        wsProvider.overrideWith((_) async => null),
        p14AlertsEnabledProvider.overrideWithValue(true),
      ],
      child: MaterialApp(
        locale: locale,
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            alwaysUse24HourFormat: true,
          ),
          child: child!,
        ),
        home: AlertsP14Screen(
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
          liveRefreshInterval: Duration.zero,
        ),
      ),
    );
  }

  test('visibleBlockedSiteForTile isolates visible domains and respects withheld/deleted flags', () {
    expect(visibleBlockedSiteForTile(webAlert(const {'domain': 'youtube.com'})), ltrIsolateHost('youtube.com'));
    expect(visibleBlockedSiteForTile(webAlert(const {'host': 'media.example.com'})), ltrIsolateHost('media.example.com'));
    expect(visibleBlockedSiteForTile(webAlert(const {})), isNull);
    expect(visibleBlockedSiteForTile(webAlert(const {'domain': 'youtube.com', 'siteNameWithheld': true})), isNull);
    expect(visibleBlockedSiteForTile(webAlert(const {'domain': 'youtube.com', 'siteNameDeleted': true})), isNull);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('#2519 (${locale.languageCode}) AlertTile shows canonical site at 320px/200% with no overflow',
        (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final alert = webAlert(const {'domain': 'youtube.com'});
      await tester.pumpWidget(wrapTile(alert, locale: locale, textScale: 2.0));
      await tester.pumpAndSettle();

      final siteFinder = find.byKey(const ValueKey('alert-blocked-site-web-1'));
      expect(siteFinder, findsOneWidget);
      expect(tester.widget<Text>(siteFinder).data, ltrIsolateHost('youtube.com'));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('#2519 AlertTile hides site when withheld, deleted, or absent (privacy guard)', (tester) async {
    for (final meta in const [
      <String, dynamic>{},
      {'domain': 'youtube.com', 'siteNameWithheld': true},
      {'domain': 'youtube.com', 'siteNameDeleted': true},
    ]) {
      await tester.pumpWidget(wrapTile(webAlert(meta)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('alert-blocked-site-web-1')), findsNothing);
      expect(find.textContaining('youtube'), findsNothing);
    }
  });

  testWidgets('#2519 P-14 Alerts list keeps 1-try sentence without duplicating the site line', (tester) async {
    await tester.pumpWidget(wrapP14([
      webAlertJson(id: 'al-web-one', attemptCount: 1),
    ]));
    await flush(tester);

    expect(find.byKey(const ValueKey('p14-row-al-web-one')), findsOneWidget);
    // 1 try keeps the full body sentence and does not add a separate site line above it.
    expect(find.byKey(const ValueKey('p14-blocked-site-al-web-one')), findsNothing);
    expect(find.textContaining('youtube.com'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets(
      '#2519 (${locale.languageCode}) P-14 Alerts list shows site above 3-try count at 320px/200% with no overflow',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          wrapP14(
            [webAlertJson(id: 'al-web-three', attemptCount: 3)],
            locale: locale,
            textScale: 2.0,
          ),
        );
        await flush(tester);

        final rowFinder = find.byKey(const ValueKey('p14-row-al-web-three'));
        final siteFinder = find.byKey(const ValueKey('p14-blocked-site-al-web-three'));
        final countFinder = find.textContaining(locale.languageCode == 'ar' ? 'مرات' : '3 times');

        expect(rowFinder, findsOneWidget);
        expect(siteFinder, findsOneWidget);
        expect(tester.widget<Text>(siteFinder).data, ltrIsolateHost('youtube.com'));
        expect(countFinder, findsOneWidget);

        // Site line sits above the count line on the card.
        final siteTop = tester.getTopLeft(siteFinder).dy;
        final countTop = tester.getTopLeft(countFinder).dy;
        expect(siteTop, lessThan(countTop));
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final entry in const [
    ('withheld', 'al-web-withheld', {'domain': 'youtube.com', 'siteNameWithheld': true, 'bodyKey': 'alertBodyWebThreat'}),
    ('deleted', 'al-web-deleted', {'domain': 'youtube.com', 'siteNameDeleted': true, 'bodyKey': 'alertBodyWebThreat'}),
    ('off', 'al-web-off', {'bodyKey': 'alertBodyWebThreat'}),
  ]) {
    testWidgets('#2519 P-14 Alerts list hides site on 3-try card when ${entry.$1}', (tester) async {
      await tester.pumpWidget(wrapP14([
        webAlertJson(id: entry.$2, attemptCount: 3, metadata: entry.$3),
      ]));
      await flush(tester);

      expect(find.byKey(ValueKey('p14-row-${entry.$2}')), findsOneWidget);
      expect(find.byKey(ValueKey('p14-blocked-site-${entry.$2}')), findsNothing);
      expect(find.textContaining('youtube'), findsNothing);
      expect(find.textContaining('3 times'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
