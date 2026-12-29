import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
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

/// #2517 regression & mutant-backed tests:
/// - Mutant 1: omit `blockedAttemptCountLine` from `AlertTile` -> fails the active Alerts list and
///   ChildDetailScreen card assertions for 4-try `app_blocked` and `web_threat`.
/// - Mutant 2: omit `blockedAttemptCountLine` from `AlertDetailScreen` or `AlertsScreen._showDetail`
///   -> fails the full detail page or inline blocked-site dialog assertions.
/// - Mutant 3: read `updatedAt` or `createdAt` instead of `lastActivityAt` -> fails the `11:48`
///   vs `11:42`/`11:55` timestamp assertions.
/// - Mutant 4: omit `web_threat` from `AlertDetailScreen` remote refresh -> fails the refresh update
///   test on `AlertDetailScreen` for `web_threat`.
/// - Mutant 5: drop the `attemptCount > 1` or category/request guards -> fails the 1-try control or
///   unrelated-category/time-request control tests.

String _localIso(int hour, int minute) =>
    DateTime(2026, 12, 29, hour, minute).toUtc().toIso8601String();

Map<String, dynamic> _appBlockedJson({
  String id = 'al-app-4',
  int attemptCount = 4,
  int createdHour = 11,
  int createdMinute = 42,
  int lastHour = 11,
  int lastMinute = 48,
  int updatedHour = 11,
  int updatedMinute = 55,
}) =>
    {
      'id': id,
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'severity': 'info',
      'category': 'app_blocked',
      'title': 'YouTube was blocked',
      'body': 'Maya tried to open YouTube.',
      'metadata': {
        'packageId': 'com.google.android.youtube',
        'appName': 'YouTube',
        'bodyKey': 'alertBodyAppBlocked',
      },
      'createdAt': _localIso(createdHour, createdMinute),
      'lastActivityAt': _localIso(lastHour, lastMinute),
      'updatedAt': _localIso(updatedHour, updatedMinute),
      'acknowledged': false,
      'attemptCount': attemptCount,
    };

Map<String, dynamic> _webThreatJson({
  String id = 'al-web-4',
  int attemptCount = 4,
  int createdHour = 11,
  int createdMinute = 42,
  int lastHour = 11,
  int lastMinute = 48,
  int updatedHour = 11,
  int updatedMinute = 55,
}) =>
    {
      'id': id,
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'severity': 'warning',
      'category': 'web_threat',
      'title': 'Blocked site opened',
      'body': 'Your child tried to open a blocked site.',
      'metadata': {
        'domain': 'casino.example.com',
        'bodyKey': 'alertBodyWebThreat',
      },
      'createdAt': _localIso(createdHour, createdMinute),
      'lastActivityAt': _localIso(lastHour, lastMinute),
      'updatedAt': _localIso(updatedHour, updatedMinute),
      'acknowledged': false,
      'attemptCount': attemptCount,
    };

FakeApiClient _buildApi(List<Map<String, dynamic>> Function() alertsGetter) {
  final base = standardRoutes();
  return FakeApiClient({
    ...base,
    'GET /v1/alerts': (req) {
      final all = alertsGetter();
      final childId = req.query['childId'];
      final items = [
        for (final a in all)
          if (childId == null || a['childId'] == childId) a,
      ];
      return {
        'items': items,
        'total': items.length,
        'page': 1,
        'limit': 50,
      };
    },
  });
}

Widget _wrap(
  Widget child, {
  required FakeApiClient api,
  Locale locale = const Locale('en'),
  double textScale = 1.0,
}) {
  return ProviderScope(
    overrides: [
      apiClientProvider.overrideWithValue(api),
      wsProvider.overrideWith((_) async => null),
    ],
    child: MaterialApp(
      locale: locale,
      theme: AppTheme.light,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          alwaysUse24HourFormat: true,
        ),
        child: inner!,
      ),
      home: child,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await configureDateFormatting();
  });

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    '#2517 blocked app with 4 tries shows 4 and lastActivityAt (11:48, not 11:42 or later updatedAt) in active Alerts list, detail page, and after refresh',
    (tester) async {
      var alerts = [_appBlockedJson()];
      final api = _buildApi(() => alerts);

      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
      ));
      await tester.pumpAndSettle();

      expect(find.byType(AlertTile), findsOneWidget);
      final tileCount = find.byKey(const ValueKey('alert-attempt-count-al-app-4'));
      expect(tileCount, findsOneWidget);
      expect(tester.widget<Text>(tileCount).data, contains('4 times'));
      expect(tester.widget<Text>(tileCount).data, contains('11:48'));
      expect(find.textContaining('11:42'), findsNothing);
      expect(find.textContaining('11:55'), findsNothing);

      // Tap the actual Alerts tile to open the full detail page.
      await tester.tap(find.byKey(const ValueKey('alert-card-al-app-4')));
      await tester.pumpAndSettle();

      final detailCount = find.byKey(const ValueKey('alertDetailAttemptCount'));
      expect(detailCount, findsOneWidget);
      expect(tester.widget<Text>(detailCount).data, contains('4 times'));
      expect(tester.widget<Text>(detailCount).data, contains('11:48'));
      expect(find.textContaining('11:42'), findsNothing);
      expect(find.textContaining('11:55'), findsNothing);

      // Refresh with a 5th attempt at 11:51 and an even later unrelated updatedAt 11:59.
      alerts = [
        _appBlockedJson(
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          updatedHour: 11,
          updatedMinute: 59,
        ),
      ];
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AlertDetailScreen)),
      );
      container.invalidate(alertsProvider);
      container.invalidate(alertByIdProvider('al-app-4'));
      await tester.pumpAndSettle();

      expect(tester.widget<Text>(detailCount).data, contains('5 times'));
      expect(tester.widget<Text>(detailCount).data, contains('11:51'));
      expect(find.textContaining('11:59'), findsNothing);
    },
  );

  testWidgets(
    '#2517 blocked site with 4 tries shows 4 and 11:48 in active Alerts list and its inline dialog (tapping actual tile), including after refresh',
    (tester) async {
      var alerts = [_webThreatJson()];
      final api = _buildApi(() => alerts);

      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
      ));
      await tester.pumpAndSettle();

      expect(find.byType(AlertTile), findsOneWidget);
      final tileCount = find.byKey(const ValueKey('alert-attempt-count-al-web-4'));
      expect(tileCount, findsOneWidget);
      expect(tester.widget<Text>(tileCount).data, contains('4 times'));
      expect(tester.widget<Text>(tileCount).data, contains('11:48'));
      expect(find.textContaining('11:42'), findsNothing);
      expect(find.textContaining('11:55'), findsNothing);

      // Tap the actual Alerts tile to open the inline AlertDialog.
      await tester.tap(find.byKey(const ValueKey('alert-card-al-web-4')));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      final dialogCount =
          find.byKey(const ValueKey('alert-detail-attempt-count'));
      expect(dialogCount, findsOneWidget);
      expect(tester.widget<Text>(dialogCount).data, contains('4 times'));
      expect(tester.widget<Text>(dialogCount).data, contains('11:48'));
      expect(find.byKey(const ValueKey('alert-detail-time')), findsNothing);
      expect(find.textContaining('11:42'), findsNothing);
      expect(find.textContaining('11:55'), findsNothing);

      // Refresh updates the open dialog to 5 times / 11:51 and still ignores updatedAt 11:59.
      alerts = [
        _webThreatJson(
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          updatedHour: 11,
          updatedMinute: 59,
        ),
      ];
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AlertDialog)),
      );
      container.invalidate(alertsProvider);
      container.invalidate(alertByIdProvider('al-web-4'));
      await tester.pumpAndSettle();

      expect(tester.widget<Text>(dialogCount).data, contains('5 times'));
      expect(tester.widget<Text>(dialogCount).data, contains('11:51'));
      expect(find.textContaining('11:59'), findsNothing);
    },
  );

  testWidgets(
    '#2517 blocked site with 4 tries from ChildDetailScreen alerts tab opens full AlertDetailScreen showing 4 and 11:48 and updates on refresh',
    (tester) async {
      var alerts = [_webThreatJson()];
      final api = _buildApi(() => alerts);

      await tester.pumpWidget(_wrap(
        const ChildDetailScreen(childId: 'child-1', initialTab: 4),
        api: api,
      ));
      await tester.pumpAndSettle();

      final tileCount = find.byKey(const ValueKey('alert-attempt-count-al-web-4'));
      expect(tileCount, findsOneWidget);
      expect(tester.widget<Text>(tileCount).data, contains('4 times'));
      expect(tester.widget<Text>(tileCount).data, contains('11:48'));

      // Tap the actual tile in the child's Alerts tab -> opens AlertDetailScreen.
      await tester.tap(tileCount);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDetailScreen), findsOneWidget);
      final detailCount = find.byKey(const ValueKey('alertDetailAttemptCount'));
      expect(detailCount, findsOneWidget);
      expect(tester.widget<Text>(detailCount).data, contains('4 times'));
      expect(tester.widget<Text>(detailCount).data, contains('11:48'));
      expect(find.textContaining('11:42'), findsNothing);
      expect(find.textContaining('11:55'), findsNothing);

      // Refresh updates the full web_threat detail page as well.
      alerts = [
        _webThreatJson(
          attemptCount: 6,
          lastHour: 11,
          lastMinute: 52,
          updatedHour: 11,
          updatedMinute: 59,
        ),
      ];
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AlertDetailScreen)),
      );
      container.invalidate(alertsProvider);
      container.invalidate(alertByIdProvider('al-web-4'));
      await tester.pumpAndSettle();

      expect(tester.widget<Text>(detailCount).data, contains('6 times'));
      expect(tester.widget<Text>(detailCount).data, contains('11:52'));
      expect(find.textContaining('11:59'), findsNothing);
    },
  );

  testWidgets(
    '#2517 one-try blocked app and blocked site show no repeat count in list, dialog, or detail',
    (tester) async {
      final alerts = [
        _appBlockedJson(id: 'al-app-1', attemptCount: 1, lastMinute: 42),
        _webThreatJson(id: 'al-web-1', attemptCount: 1, lastMinute: 42),
      ];
      final api = _buildApi(() => alerts);

      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('alert-attempt-count-al-app-1')), findsNothing);
      expect(find.byKey(const ValueKey('alert-attempt-count-al-web-1')), findsNothing);
      expect(find.textContaining('time · last'), findsNothing);
      expect(find.textContaining('times · last'), findsNothing);

      // Tap 1-try web_threat -> inline dialog keeps normal timestamp line and no count.
      await tester.tap(find.byKey(const ValueKey('alert-card-al-web-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('alert-detail-attempt-count')), findsNothing);
      expect(find.byKey(const ValueKey('alert-detail-time')), findsOneWidget);
      Navigator.of(tester.element(find.byType(AlertDialog))).pop();
      await tester.pumpAndSettle();

      // Tap 1-try app_blocked -> detail page keeps normal timestamp line and no count.
      await tester.tap(find.byKey(const ValueKey('alert-card-al-app-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('alertDetailAttemptCount')), findsNothing);
      expect(find.byKey(const ValueKey('alertDetailTime')), findsOneWidget);
    },
  );

  testWidgets(
    '#2517 unrelated categories and parent-decision requests keep their own wording even if attemptCount > 1',
    (tester) async {
      final alerts = [
        {
          'id': 'al-tamper',
          'childId': 'child-1',
          'deviceId': 'dev-1',
          'severity': 'warning',
          'category': 'tamper',
          'title': 'Protection paused',
          'body': 'Accessibility was turned off.',
          'metadata': {'bodyKey': 'alertBodyTamper'},
          'createdAt': _localIso(11, 42),
          'lastActivityAt': _localIso(11, 48),
          'acknowledged': false,
          'attemptCount': 4,
        },
        {
          'id': 'al-suggestive',
          'childId': 'child-1',
          'deviceId': 'dev-1',
          'severity': 'warning',
          'category': 'suggestive_site',
          'title': 'Suggestive site visited',
          'body': 'Visited suggestive site.',
          'metadata': {
            'domain': 'example.org',
            'bodyKey': 'alertBodySuggestiveSite',
            'bodyParams': {'childName': 'Maya'},
          },
          'createdAt': _localIso(11, 42),
          'lastActivityAt': _localIso(11, 48),
          'acknowledged': false,
          'attemptCount': 4,
        },
        {
          'id': 'al-time-req',
          'childId': 'child-1',
          'deviceId': 'dev-1',
          'severity': 'info',
          'category': 'app_blocked',
          'title': 'Extra time requested',
          'body': 'Maya asked for 30 more minutes.',
          'metadata': {
            'requestType': 'time',
            'reason': 'daily_limit',
            'minutes': '30',
          },
          'createdAt': _localIso(11, 42),
          'lastActivityAt': _localIso(11, 48),
          'acknowledged': false,
          'attemptCount': 4,
        },
      ];
      final api = _buildApi(() => alerts);

      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('alert-attempt-count-al-tamper')), findsNothing);
      expect(find.byKey(const ValueKey('alert-attempt-count-al-suggestive')), findsNothing);
      expect(find.byKey(const ValueKey('alert-attempt-count-al-time-req')), findsNothing);
      expect(find.textContaining('times · last'), findsNothing);
    },
  );

  testWidgets(
    '#2517 Arabic RTL at 2.0x text scale renders 4 مرات · آخرها with Western digits and RTL direction in list and detail',
    (tester) async {
      final alerts = [_appBlockedJson()];
      final api = _buildApi(() => alerts);

      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
        locale: const Locale('ar'),
        textScale: 2.0,
      ));
      await tester.pumpAndSettle();

      final tileCount = find.byKey(const ValueKey('alert-attempt-count-al-app-4'));
      expect(tileCount, findsOneWidget);
      final tileText = tester.widget<Text>(tileCount).data!;
      expect(tileText, contains('4 مرات · آخرها'));
      expect(tileText, contains('11:48'));
      expect(
        Directionality.of(tester.element(tileCount)),
        TextDirection.rtl,
      );

      await tester.tap(find.byKey(const ValueKey('alert-card-al-app-4')));
      await tester.pumpAndSettle();

      final detailCount = find.byKey(const ValueKey('alertDetailAttemptCount'));
      expect(detailCount, findsOneWidget);
      final detailText = tester.widget<Text>(detailCount).data!;
      expect(detailText, contains('4 مرات · آخرها'));
      expect(detailText, contains('11:48'));
      expect(
        Directionality.of(tester.element(detailCount)),
        TextDirection.rtl,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
