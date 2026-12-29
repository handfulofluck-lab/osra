import 'dart:async';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/features/alerts/blocked_attempt_text.dart';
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
/// - Mutant 2: omit `blockedAttemptCountLine` from `AlertDetailScreen` or `_AlertDetailDialogContent`
///   -> fails the full detail page or inline blocked-site dialog assertions.
/// - Mutant 3: read `updatedAt` or `createdAt` instead of `lastActivityAt` -> fails the `11:48`
///   vs `11:42`/`11:55` assertions on the count line.
/// - Mutant 4: compare each refresh against `initialAlert` instead of the retained newest snapshot,
///   or accept an equal-count response missing `lastActivityAt` -> fails the 4 -> 5 -> loading ->
///   stale 4 -> equal-count-missing-time assertions on both detail page and inline dialog.
/// - Mutant 5: replace instead of keeping the original dated line -> fails the 3-day-old alert test
///   across list, detail, and dialog.
/// - Mutant 6: omit the local-calendar cross-day `MMMd` prefix -> fails the 23:50 -> 00:10 midnight
///   test (both legacy and P-14 routes).
/// - Mutant 7: drop the `attemptCount > 1` or category/request guards -> fails the 1-try control or
///   unrelated-category/time-request control tests.
/// - Mutant 8: swallow `ReadPermissionRequired` or drop site-name redaction on refresh -> fails the
///   access-loss and redaction assertions.

Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

String _localIso(int year, int month, int day, int hour, int minute) =>
    DateTime(year, month, day, hour, minute).toUtc().toIso8601String();

Map<String, dynamic> _appBlockedJson({
  String id = 'al-app-4',
  int attemptCount = 4,
  int createdDay = 29,
  int createdHour = 11,
  int createdMinute = 42,
  int? lastDay = 29,
  int? lastHour = 11,
  int? lastMinute = 48,
  int updatedDay = 29,
  int updatedHour = 11,
  int updatedMinute = 55,
  bool acknowledged = false,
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
      'createdAt': _localIso(2026, 12, createdDay, createdHour, createdMinute),
      if (lastDay != null && lastHour != null && lastMinute != null)
        'lastActivityAt': _localIso(2026, 12, lastDay, lastHour, lastMinute),
      'updatedAt': _localIso(2026, 12, updatedDay, updatedHour, updatedMinute),
      'acknowledged': acknowledged,
      'attemptCount': attemptCount,
    };

Map<String, dynamic> _webThreatJson({
  String id = 'al-web-4',
  int attemptCount = 4,
  int createdDay = 29,
  int createdHour = 11,
  int createdMinute = 42,
  int? lastDay = 29,
  int? lastHour = 11,
  int? lastMinute = 48,
  int updatedDay = 29,
  int updatedHour = 11,
  int updatedMinute = 55,
  bool acknowledged = false,
  Map<String, dynamic>? metadataOverride,
}) =>
    {
      'id': id,
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'severity': 'warning',
      'category': 'web_threat',
      'title': 'Blocked site opened',
      'body': 'Your child tried to open a blocked site.',
      'metadata': metadataOverride ??
          {
            'domain': 'casino.example.com',
            'bodyKey': 'alertBodyWebThreat',
          },
      'createdAt': _localIso(2026, 12, createdDay, createdHour, createdMinute),
      if (lastDay != null && lastHour != null && lastMinute != null)
        'lastActivityAt': _localIso(2026, 12, lastDay, lastHour, lastMinute),
      'updatedAt': _localIso(2026, 12, updatedDay, updatedHour, updatedMinute),
      'acknowledged': acknowledged,
      'attemptCount': attemptCount,
    };

FakeApiClient _buildApi(Object? Function(RecordedRequest req) alertsHandler) {
  final base = standardRoutes();
  return FakeApiClient({
    ...base,
    'GET /v1/alerts': alertsHandler,
  });
}

Map<String, dynamic> _alertsPage(
  List<Map<String, dynamic>> all,
  RecordedRequest req,
) {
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
}

Widget _wrap(
  Widget child, {
  required FakeApiClient api,
  Locale locale = const Locale('en'),
  double textScale = 1.0,
  List<Override> extraOverrides = const [],
}) {
  return ProviderScope(
    overrides: [
      apiClientProvider.overrideWithValue(api),
      wsProvider.overrideWith((_) async => null),
      ...extraOverrides,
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

  test(
    '#2517 selectFresherBlockedAlert retains count & lastActivityAt on stale/missing-time refresh, preserves #1708 ties, and keeps review & redaction authoritative',
    () {
      final at4 = Alert.fromJson(_appBlockedJson());
      final at5 = Alert.fromJson(
        _appBlockedJson(attemptCount: 5, lastHour: 11, lastMinute: 51),
      );
      final stale4Acked = Alert.fromJson(
        _appBlockedJson(attemptCount: 4, acknowledged: true),
      );
      final equal5NoActivity = Alert.fromJson(
        _appBlockedJson(
          attemptCount: 5,
          lastDay: null,
          lastHour: null,
          lastMinute: null,
          acknowledged: true,
        ),
      );

      final step1 = selectFresherBlockedAlert(at4, at5);
      expect(step1.attemptCount, 5);
      expect(blockedAttemptLatestAt(step1), at5.lastActivityAt);

      final step2 = selectFresherBlockedAlert(step1, stale4Acked);
      expect(step2.attemptCount, 5);
      expect(blockedAttemptLatestAt(step2), at5.lastActivityAt);
      expect(step2.acknowledged, isTrue);

      final step3 = selectFresherBlockedAlert(step1, equal5NoActivity);
      expect(step3.attemptCount, 5);
      expect(blockedAttemptLatestAt(step3), at5.lastActivityAt);
      expect(step3.acknowledged, isTrue);

      // #1708 tie preservation: same count, same timestamp, same ack/redaction keeps original snapshot.
      final siteOrig = Alert.fromJson(_webThreatJson(
        id: 'al-tie',
        attemptCount: 1,
        lastDay: null,
        lastHour: null,
        lastMinute: null,
        metadataOverride: const {'domain': 'original-example.test'},
      ));
      final siteReplaced = Alert.fromJson(_webThreatJson(
        id: 'al-tie',
        attemptCount: 1,
        lastDay: null,
        lastHour: null,
        lastMinute: null,
        metadataOverride: const {'domain': 'replaced-example.test'},
      ));
      expect(
        selectFresherBlockedAlert(siteOrig, siteReplaced).metadata['domain'],
        'original-example.test',
      );

      // Site-name redaction stays authoritative even on a stale count.
      final siteAt5 = Alert.fromJson(_webThreatJson(attemptCount: 5, lastHour: 11, lastMinute: 51));
      final stale4Redacted = Alert.fromJson(_webThreatJson(
        attemptCount: 4,
        metadataOverride: const {'siteNameWithheld': true, 'bodyKey': 'alertBodyWebThreat'},
      ));
      final redacted = selectFresherBlockedAlert(siteAt5, stale4Redacted);
      expect(redacted.attemptCount, 5);
      expect(redacted.metadata['siteNameWithheld'], isTrue);
      expect(redacted.metadata.containsKey('domain'), isFalse);

      // Independent count & time monotonicity (8181413169):
      // 5@11:51 -> 6 without activity time stays at 11:51 (never 11:42).
      final at6NoTime = Alert.fromJson(
        _appBlockedJson(attemptCount: 6, lastDay: null, lastHour: null, lastMinute: null),
      );
      final step4 = selectFresherBlockedAlert(at5, at6NoTime);
      expect(step4.attemptCount, 6);
      expect(blockedAttemptLatestAt(step4), at5.lastActivityAt);

      // 5@11:51 -> 6 with older 11:48 keeps 6@11:51 (never moves backwards to 11:48).
      final at6Older = Alert.fromJson(
        _appBlockedJson(attemptCount: 6, lastHour: 11, lastMinute: 48),
      );
      final step5 = selectFresherBlockedAlert(at5, at6Older);
      expect(step5.attemptCount, 6);
      expect(blockedAttemptLatestAt(step5), at5.lastActivityAt);

      // Legacy metadata.latestAt (11:51) beats an equal-count older explicit lastActivityAt (11:48).
      final legacyAt4 = Alert.fromJson(_webThreatJson(
        attemptCount: 4,
        lastDay: null,
        lastHour: null,
        lastMinute: null,
        metadataOverride: {
          'domain': 'casino.example.com',
          'latestAt': _localIso(2026, 12, 29, 11, 51),
          'bodyKey': 'alertBodyWebThreat',
        },
      ));
      final explicitOlderAt4 = Alert.fromJson(
        _webThreatJson(attemptCount: 4, lastHour: 11, lastMinute: 48),
      );
      final step6 = selectFresherBlockedAlert(legacyAt4, explicitOlderAt4);
      expect(step6.attemptCount, 4);
      expect(blockedAttemptLatestAt(step6), blockedAttemptLatestAt(legacyAt4));

      // Deletion monotonicity in BOTH orders: deleted site stays deleted across newer count/time replies.
      final deletedAt5 = Alert.fromJson(_webThreatJson(
        attemptCount: 5,
        lastHour: 11,
        lastMinute: 51,
        metadataOverride: const {'siteNameDeleted': true, 'bodyKey': 'alertBodyWebThreat'},
      ));
      final staleDomain5NewerTime = Alert.fromJson(_webThreatJson(
        attemptCount: 5,
        lastHour: 11,
        lastMinute: 52,
        metadataOverride: const {'domain': 'stale.example.test', 'bodyKey': 'alertBodyWebThreat'},
      ));
      final keepDeleted1 = selectFresherBlockedAlert(deletedAt5, staleDomain5NewerTime);
      expect(keepDeleted1.attemptCount, 5);
      expect(blockedAttemptLatestAt(keepDeleted1), staleDomain5NewerTime.lastActivityAt);
      expect(keepDeleted1.metadata['siteNameDeleted'], isTrue);
      expect(keepDeleted1.metadata.containsKey('domain'), isFalse);

      final staleDomain6OlderTime = Alert.fromJson(_webThreatJson(
        attemptCount: 6,
        lastHour: 11,
        lastMinute: 48,
        metadataOverride: const {'domain': 'stale.example.test', 'bodyKey': 'alertBodyWebThreat'},
      ));
      final keepDeleted2 = selectFresherBlockedAlert(deletedAt5, staleDomain6OlderTime);
      expect(keepDeleted2.attemptCount, 6);
      expect(blockedAttemptLatestAt(keepDeleted2), deletedAt5.lastActivityAt);
      expect(keepDeleted2.metadata['siteNameDeleted'], isTrue);
      expect(keepDeleted2.metadata.containsKey('domain'), isFalse);

      // Forward order: domain at 5@11:51 followed by deleted at 4@11:48 removes domain and keeps 5@11:51.
      final deletedAt4 = Alert.fromJson(_webThreatJson(
        attemptCount: 4,
        lastHour: 11,
        lastMinute: 48,
        metadataOverride: const {'siteNameDeleted': true, 'bodyKey': 'alertBodyWebThreat'},
      ));
      final keepDeleted3 = selectFresherBlockedAlert(siteAt5, deletedAt4);
      expect(keepDeleted3.attemptCount, 5);
      expect(blockedAttemptLatestAt(keepDeleted3), siteAt5.lastActivityAt);
      expect(keepDeleted3.metadata['siteNameDeleted'], isTrue);
      expect(keepDeleted3.metadata.containsKey('domain'), isFalse);

      // Withheld stays private across cached (allowWithheldRestore: false), stale, and older/missing-time replies,
      // and restores only on a fresh permitted reply whose time is not older/missing.
      final withheldAt5 = Alert.fromJson(_webThreatJson(
        attemptCount: 5,
        lastHour: 11,
        lastMinute: 51,
        metadataOverride: const {'siteNameWithheld': true, 'bodyKey': 'alertBodyWebThreat'},
      ));
      final stalePermitted4 = Alert.fromJson(_webThreatJson(
        attemptCount: 4,
        lastHour: 11,
        lastMinute: 48,
        metadataOverride: const {'domain': 'private.example.test', 'bodyKey': 'alertBodyWebThreat'},
      ));
      final stillWithheldStale = selectFresherBlockedAlert(
        withheldAt5,
        stalePermitted4,
        allowWithheldRestore: true,
      );
      expect(stillWithheldStale.metadata['siteNameWithheld'], isTrue);
      expect(stillWithheldStale.metadata.containsKey('domain'), isFalse);

      final reorderedOlder6 = Alert.fromJson(_webThreatJson(
        attemptCount: 6,
        lastHour: 11,
        lastMinute: 48,
        metadataOverride: const {'domain': 'private.example.test', 'bodyKey': 'alertBodyWebThreat'},
      ));
      final stillWithheldOlder = selectFresherBlockedAlert(
        withheldAt5,
        reorderedOlder6,
        allowWithheldRestore: true,
      );
      expect(stillWithheldOlder.attemptCount, 6);
      expect(blockedAttemptLatestAt(stillWithheldOlder), withheldAt5.lastActivityAt);
      expect(stillWithheldOlder.metadata['siteNameWithheld'], isTrue);
      expect(stillWithheldOlder.metadata.containsKey('domain'), isFalse);

      final reorderedNoTime6 = Alert.fromJson(_webThreatJson(
        attemptCount: 6,
        lastDay: null,
        lastHour: null,
        lastMinute: null,
        metadataOverride: const {'domain': 'private.example.test', 'bodyKey': 'alertBodyWebThreat'},
      ));
      final stillWithheldNoTime = selectFresherBlockedAlert(
        withheldAt5,
        reorderedNoTime6,
        allowWithheldRestore: true,
      );
      expect(stillWithheldNoTime.attemptCount, 6);
      expect(blockedAttemptLatestAt(stillWithheldNoTime), withheldAt5.lastActivityAt);
      expect(stillWithheldNoTime.metadata['siteNameWithheld'], isTrue);
      expect(stillWithheldNoTime.metadata.containsKey('domain'), isFalse);

      final freshPermitted5 = Alert.fromJson(_webThreatJson(
        attemptCount: 5,
        lastHour: 11,
        lastMinute: 51,
        metadataOverride: const {'domain': 'permitted.example.test', 'bodyKey': 'alertBodyWebThreat'},
      ));
      // Cached reply at mount (allowWithheldRestore: false) keeps site withheld.
      final stillWithheldCached = selectFresherBlockedAlert(
        withheldAt5,
        freshPermitted5,
      );
      expect(stillWithheldCached.metadata['siteNameWithheld'], isTrue);
      expect(stillWithheldCached.metadata.containsKey('domain'), isFalse);

      // Fresh post-open authorized refresh (allowWithheldRestore: true) restores the domain.
      final restored = selectFresherBlockedAlert(
        withheldAt5,
        freshPermitted5,
        allowWithheldRestore: true,
      );
      expect(restored.metadata['siteNameWithheld'], isNull);
      expect(restored.metadata['domain'], 'permitted.example.test');
    },
  );

  testWidgets(
    '#2517 shipping P-14 AlertsRouteEntry shows grouped count (and cross-midnight date) and opens AlertDetailScreen with count and dated line',
    (tester) async {
      final alerts = [
        _webThreatJson(
          id: 'al-web-p14',
          createdDay: 29,
          createdHour: 23,
          createdMinute: 50,
          lastDay: 30,
          lastHour: 0,
          lastMinute: 10,
          updatedDay: 30,
          updatedHour: 0,
          updatedMinute: 15,
        ),
      ];
      final api = _buildApi((req) => _alertsPage(alerts, req));

      await tester.pumpWidget(_wrap(
        AlertsP14Screen(
          nowProvider: () => DateTime(2026, 12, 30, 8, 0),
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
        extraOverrides: [p14AlertsEnabledProvider.overrideWithValue(true)],
      ));
      await _flush(tester);

      final p14Row = find.byKey(const ValueKey('p14-row-al-web-p14'));
      expect(p14Row, findsOneWidget);
      final p14Subtitle = find.textContaining('4 times');
      expect(p14Subtitle, findsOneWidget);
      final p14SubtitleText = tester.widget<Text>(p14Subtitle).data!;
      expect(p14SubtitleText, contains('Dec 30'));
      expect(p14SubtitleText, contains('00:10'));

      await tester.tap(p14Row);
      await _flush(tester);

      expect(find.byType(AlertDetailScreen), findsOneWidget);
      final detailTime =
          tester.widget<Text>(find.byKey(const ValueKey('alertDetailTime'))).data!;
      expect(detailTime, contains('yesterday'));
      expect(detailTime, contains('23:50'));
      final detailCount = tester
          .widget<Text>(find.byKey(const ValueKey('alertDetailAttemptCount')))
          .data!;
      expect(detailCount, contains('4 times'));
      expect(detailCount, contains('Dec 30'));
      expect(detailCount, contains('00:10'));
    },
  );

  testWidgets(
    '#2517 blocked app keeps dated line above count line, retains 5@11:51 across loading/stale/missing-time refreshes, and respects 403 access loss',
    (tester) async {
      var alerts = [_appBlockedJson()];
      Completer<Object?>? pending;
      FakeHttpError? nextError;
      final api = _buildApi((req) {
        if (nextError != null) return nextError;
        final deferred = pending;
        if (deferred != null) return FakeDeferred(deferred.future);
        return _alertsPage(alerts, req);
      });

      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
      ));
      await _flush(tester);

      expect(find.byType(AlertTile), findsOneWidget);
      expect(find.textContaining('11:42'), findsOneWidget);
      final tileCount = find.byKey(const ValueKey('alert-attempt-count-al-app-4'));
      expect(tileCount, findsOneWidget);
      final tileCountText = tester.widget<Text>(tileCount).data!;
      expect(tileCountText, contains('4 times'));
      expect(tileCountText, contains('11:48'));
      expect(tileCountText, isNot(contains('11:42')));
      expect(tileCountText, isNot(contains('11:55')));

      // Tap the actual Alerts tile to open the full detail page.
      await tester.tap(find.byKey(const ValueKey('alert-card-al-app-4')));
      await _flush(tester);

      final detailTime = find.byKey(const ValueKey('alertDetailTime'));
      expect(detailTime, findsOneWidget);
      expect(tester.widget<Text>(detailTime).data, contains('11:42'));
      final detailCount = find.byKey(const ValueKey('alertDetailAttemptCount'));
      expect(detailCount, findsOneWidget);
      final initialDetailCountText = tester.widget<Text>(detailCount).data!;
      expect(initialDetailCountText, contains('4 times'));
      expect(initialDetailCountText, contains('11:48'));
      expect(initialDetailCountText, isNot(contains('11:42')));
      expect(initialDetailCountText, isNot(contains('11:55')));

      final container = ProviderScope.containerOf(
        tester.element(find.byType(AlertDetailScreen)),
      );

      // 1st refresh: 4 -> 5 at 11:51 (unrelated updatedAt 11:59 ignored).
      alerts = [
        _appBlockedJson(
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          updatedHour: 11,
          updatedMinute: 59,
        ),
      ];
      container.invalidate(alertsProvider);
      container.invalidate(alertByIdProvider('al-app-4'));
      await _flush(tester);

      expect(tester.widget<Text>(detailCount).data, contains('5 times'));
      expect(tester.widget<Text>(detailCount).data, contains('11:51'));
      expect(tester.widget<Text>(detailCount).data, isNot(contains('11:59')));

      // Transient reload while open must keep 5@11:51 (not fall back to initial 4@11:48).
      pending = Completer<Object?>();
      container.invalidate(alertsProvider);
      container.invalidate(alertByIdProvider('al-app-4'));
      await tester.pump();
      expect(tester.widget<Text>(detailCount).data, contains('5 times'));
      expect(tester.widget<Text>(detailCount).data, contains('11:51'));

      // 2nd refresh completes with stale 4@11:48 -> must stay 5@11:51.
      final completer = pending;
      pending = null;
      completer.complete(
        _alertsPage(
          [_appBlockedJson(attemptCount: 4, acknowledged: true)],
          RecordedRequest(method: 'GET', path: '/v1/alerts'),
        ),
      );
      await _flush(tester);
      expect(tester.widget<Text>(detailCount).data, contains('5 times'));
      expect(tester.widget<Text>(detailCount).data, contains('11:51'));

      // 3rd refresh: equal count 5 without lastActivityAt -> must stay 5@11:51 (not 11:42).
      alerts = [
        _appBlockedJson(
          attemptCount: 5,
          lastDay: null,
          lastHour: null,
          lastMinute: null,
        ),
      ];
      container.invalidate(alertsProvider);
      container.invalidate(alertByIdProvider('al-app-4'));
      await _flush(tester);
      expect(tester.widget<Text>(detailCount).data, contains('5 times'));
      expect(tester.widget<Text>(detailCount).data, contains('11:51'));
      expect(tester.widget<Text>(detailCount).data, isNot(contains('11:42')));

      // 4th refresh: 403 permission_required (access loss) is never hidden behind retained state.
      nextError = const FakeHttpError(403, {
        'error': 'permission_required',
        'permission': 'alerts',
      });
      container.invalidate(alertsProvider);
      container.invalidate(alertByIdProvider('al-app-4'));
      await _flush(tester);
      expect(find.byKey(const ValueKey('alertDetailAttemptCount')), findsNothing);
    },
  );

  testWidgets(
    '#2517 blocked site in legacy Alerts list opens inline dialog keeping dated line and retaining 5@11:51 across loading, stale 4, and missing-time refreshes',
    (tester) async {
      var alerts = [_webThreatJson()];
      Completer<Object?>? pending;
      final api = _buildApi((req) {
        final deferred = pending;
        if (deferred != null) return FakeDeferred(deferred.future);
        return _alertsPage(alerts, req);
      });

      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
      ));
      await _flush(tester);

      expect(find.byType(AlertTile), findsOneWidget);
      expect(find.textContaining('11:42'), findsOneWidget);
      final tileCount = find.byKey(const ValueKey('alert-attempt-count-al-web-4'));
      expect(tileCount, findsOneWidget);
      expect(tester.widget<Text>(tileCount).data, contains('4 times'));
      expect(tester.widget<Text>(tileCount).data, contains('11:48'));

      // Tap the actual Alerts tile to open the inline AlertDialog.
      await tester.tap(find.byKey(const ValueKey('alert-card-al-web-4')));
      await _flush(tester);

      expect(find.byType(AlertDialog), findsOneWidget);
      final dialogTime = find.byKey(const ValueKey('alert-detail-time'));
      expect(dialogTime, findsOneWidget);
      expect(tester.widget<Text>(dialogTime).data, contains('11:42'));
      final dialogCount =
          find.byKey(const ValueKey('alert-detail-attempt-count'));
      expect(dialogCount, findsOneWidget);
      final initialDialogCountText = tester.widget<Text>(dialogCount).data!;
      expect(initialDialogCountText, contains('4 times'));
      expect(initialDialogCountText, contains('11:48'));
      expect(initialDialogCountText, isNot(contains('11:42')));
      expect(initialDialogCountText, isNot(contains('11:55')));

      final container = ProviderScope.containerOf(
        tester.element(find.byType(AlertDialog)),
      );

      // 1st refresh: 4 -> 5 at 11:51.
      alerts = [
        _webThreatJson(
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          updatedHour: 11,
          updatedMinute: 59,
        ),
      ];
      container.invalidate(alertsProvider);
      container.invalidate(alertByIdProvider('al-web-4'));
      await _flush(tester);
      expect(tester.widget<Text>(dialogCount).data, contains('5 times'));
      expect(tester.widget<Text>(dialogCount).data, contains('11:51'));

      // Transient reload while dialog stays open must keep 5@11:51.
      pending = Completer<Object?>();
      container.invalidate(alertsProvider);
      container.invalidate(alertByIdProvider('al-web-4'));
      await tester.pump();
      expect(tester.widget<Text>(dialogCount).data, contains('5 times'));
      expect(tester.widget<Text>(dialogCount).data, contains('11:51'));

      // 2nd refresh returns stale 4@11:48 -> must stay 5@11:51.
      final completer = pending;
      pending = null;
      completer.complete(
        _alertsPage(
          [_webThreatJson(attemptCount: 4)],
          RecordedRequest(method: 'GET', path: '/v1/alerts'),
        ),
      );
      await _flush(tester);
      expect(tester.widget<Text>(dialogCount).data, contains('5 times'));
      expect(tester.widget<Text>(dialogCount).data, contains('11:51'));

      // 3rd refresh: equal count 5 missing lastActivityAt -> must stay 5@11:51.
      alerts = [
        _webThreatJson(
          attemptCount: 5,
          lastDay: null,
          lastHour: null,
          lastMinute: null,
        ),
      ];
      container.invalidate(alertsProvider);
      container.invalidate(alertByIdProvider('al-web-4'));
      await _flush(tester);
      expect(tester.widget<Text>(dialogCount).data, contains('5 times'));
      expect(tester.widget<Text>(dialogCount).data, contains('11:51'));
      expect(tester.widget<Text>(dialogCount).data, isNot(contains('11:42')));
    },
  );

  testWidgets(
    '#2517 blocked site from ChildDetailScreen alerts tab opens full AlertDetailScreen and retains fresher count on refresh',
    (tester) async {
      var alerts = [_webThreatJson()];
      final api = _buildApi((req) => _alertsPage(alerts, req));

      await tester.pumpWidget(_wrap(
        const ChildDetailScreen(childId: 'child-1', initialTab: 4),
        api: api,
      ));
      await _flush(tester);

      final tileCount = find.byKey(const ValueKey('alert-attempt-count-al-web-4'));
      expect(tileCount, findsOneWidget);
      expect(tester.widget<Text>(tileCount).data, contains('4 times'));
      expect(tester.widget<Text>(tileCount).data, contains('11:48'));

      await tester.tap(tileCount);
      await _flush(tester);

      expect(find.byType(AlertDetailScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('alertDetailTime')), findsOneWidget);
      final detailCount = find.byKey(const ValueKey('alertDetailAttemptCount'));
      expect(detailCount, findsOneWidget);
      expect(tester.widget<Text>(detailCount).data, contains('4 times'));
      expect(tester.widget<Text>(detailCount).data, contains('11:48'));

      final container = ProviderScope.containerOf(
        tester.element(find.byType(AlertDetailScreen)),
      );
      alerts = [_webThreatJson(attemptCount: 6, lastHour: 11, lastMinute: 52)];
      container.invalidate(alertsProvider);
      container.invalidate(alertByIdProvider('al-web-4'));
      await _flush(tester);
      expect(tester.widget<Text>(detailCount).data, contains('6 times'));
      expect(tester.widget<Text>(detailCount).data, contains('11:52'));

      // Stale 4 after 6 must stay 6@11:52.
      alerts = [_webThreatJson(attemptCount: 4, lastHour: 11, lastMinute: 48)];
      container.invalidate(alertsProvider);
      container.invalidate(alertByIdProvider('al-web-4'));
      await _flush(tester);
      expect(tester.widget<Text>(detailCount).data, contains('6 times'));
      expect(tester.widget<Text>(detailCount).data, contains('11:52'));
    },
  );

  testWidgets(
    '#2517 deleted site stays deleted across non-redacted refresh on both AlertDetailScreen and legacy AlertDialog, and 403 drops cached domain',
    (tester) async {
      var alerts = [
        _webThreatJson(
          id: 'al-web-del',
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          metadataOverride: const {
            'siteNameDeleted': true,
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      FakeHttpError? nextError;
      final api = _buildApi((req) {
        if (nextError != null) return nextError;
        return _alertsPage(alerts, req);
      });

      // 1) Legacy Alerts list -> inline AlertDialog.
      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
      ));
      await _flush(tester);

      await tester.tap(find.byKey(const ValueKey('alert-card-al-web-del')));
      await _flush(tester);
      expect(find.byType(AlertDialog), findsOneWidget);

      final dialogContainer = ProviderScope.containerOf(
        tester.element(find.byType(AlertDialog)),
      );
      // Stale non-redacted candidate with count 6 at older 11:48 must keep deletion and 6@11:51.
      alerts = [
        _webThreatJson(
          id: 'al-web-del',
          attemptCount: 6,
          lastHour: 11,
          lastMinute: 48,
          metadataOverride: const {
            'domain': 'stale-leaked.test',
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      dialogContainer.invalidate(alertsProvider);
      dialogContainer.invalidate(alertByIdProvider('al-web-del'));
      await _flush(tester);

      final dialogCount =
          tester.widget<Text>(find.byKey(const ValueKey('alert-detail-attempt-count'))).data!;
      expect(dialogCount, contains('6 times'));
      expect(dialogCount, contains('11:51'));
      expect(dialogCount, isNot(contains('11:48')));
      expect(find.textContaining('stale-leaked.test'), findsNothing);

      // 403 access loss on legacy dialog drops cached alert body/domain.
      nextError = const FakeHttpError(403, {
        'error': 'permission_required',
        'permission': 'alerts',
      });
      dialogContainer.invalidate(alertsProvider);
      dialogContainer.invalidate(alertByIdProvider('al-web-del'));
      await _flush(tester);
      expect(find.byKey(const ValueKey('alert-detail-attempt-count')), findsNothing);
      expect(find.textContaining('stale-leaked.test'), findsNothing);

      // 2) Full AlertDetailScreen opened on the same deleted alert.
      nextError = null;
      alerts = [
        _webThreatJson(
          id: 'al-web-del',
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          metadataOverride: const {
            'siteNameDeleted': true,
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      await tester.pumpWidget(_wrap(
        AlertDetailScreen(
          alertId: 'al-web-del',
          initialAlert: Alert.fromJson(alerts.single),
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
        ),
        api: api,
      ));
      await _flush(tester);

      final detailContainer = ProviderScope.containerOf(
        tester.element(find.byType(AlertDetailScreen)),
      );
      alerts = [
        _webThreatJson(
          id: 'al-web-del',
          attemptCount: 6,
          lastHour: 11,
          lastMinute: 48,
          metadataOverride: const {
            'domain': 'stale-leaked.test',
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      detailContainer.invalidate(alertsProvider);
      detailContainer.invalidate(alertByIdProvider('al-web-del'));
      await _flush(tester);

      final detailCount =
          tester.widget<Text>(find.byKey(const ValueKey('alertDetailAttemptCount'))).data!;
      expect(detailCount, contains('6 times'));
      expect(detailCount, contains('11:51'));
      expect(detailCount, isNot(contains('11:48')));
      expect(find.textContaining('stale-leaked.test'), findsNothing);
    },
  );

  testWidgets(
    '#2517 withheld site ignores reordered older-time reply and restores only on a fresh authorized refresh in both AlertDetailScreen and legacy AlertDialog',
    (tester) async {
      var alerts = [
        _webThreatJson(
          id: 'al-web-withheld',
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          metadataOverride: const {
            'siteNameWithheld': true,
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      final api = _buildApi((req) => _alertsPage(alerts, req));

      // 1) Legacy AlertDialog.
      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
      ));
      await _flush(tester);
      await tester.tap(find.byKey(const ValueKey('alert-card-al-web-withheld')));
      await _flush(tester);
      expect(find.byType(AlertDialog), findsOneWidget);

      final dialogContainer = ProviderScope.containerOf(
        tester.element(find.byType(AlertDialog)),
      );
      // Reordered 6@11:48 with domain must stay withheld while advancing count to 6@11:51.
      alerts = [
        _webThreatJson(
          id: 'al-web-withheld',
          attemptCount: 6,
          lastHour: 11,
          lastMinute: 48,
          metadataOverride: const {
            'domain': 'reordered-private.test',
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      dialogContainer.invalidate(alertsProvider);
      dialogContainer.invalidate(alertByIdProvider('al-web-withheld'));
      await _flush(tester);
      expect(find.textContaining('reordered-private.test'), findsNothing);

      // Fresh authorized refresh at 6@11:52 legitimately restores the domain.
      alerts = [
        _webThreatJson(
          id: 'al-web-withheld',
          attemptCount: 6,
          lastHour: 11,
          lastMinute: 52,
          metadataOverride: const {
            'domain': 'restored-permitted.test',
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      dialogContainer.invalidate(alertsProvider);
      dialogContainer.invalidate(alertByIdProvider('al-web-withheld'));
      await _flush(tester);
      expect(find.textContaining('restored-permitted.test'), findsOneWidget);

      // 2) Full AlertDetailScreen.
      alerts = [
        _webThreatJson(
          id: 'al-web-withheld',
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          metadataOverride: const {
            'siteNameWithheld': true,
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      await tester.pumpWidget(_wrap(
        AlertDetailScreen(
          alertId: 'al-web-withheld',
          initialAlert: Alert.fromJson(alerts.single),
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
        ),
        api: api,
      ));
      await _flush(tester);

      final detailContainer = ProviderScope.containerOf(
        tester.element(find.byType(AlertDetailScreen)),
      );
      alerts = [
        _webThreatJson(
          id: 'al-web-withheld',
          attemptCount: 6,
          lastHour: 11,
          lastMinute: 48,
          metadataOverride: const {
            'domain': 'reordered-private.test',
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      detailContainer.invalidate(alertsProvider);
      detailContainer.invalidate(alertByIdProvider('al-web-withheld'));
      await _flush(tester);
      expect(find.textContaining('reordered-private.test'), findsNothing);

      alerts = [
        _webThreatJson(
          id: 'al-web-withheld',
          attemptCount: 6,
          lastHour: 11,
          lastMinute: 52,
          metadataOverride: const {
            'domain': 'restored-permitted.test',
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      detailContainer.invalidate(alertsProvider);
      detailContainer.invalidate(alertByIdProvider('al-web-withheld'));
      await _flush(tester);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('alertDetailBody'))).data,
        contains('restored-permitted.test'),
      );
    },
  );

  testWidgets(
    '#2517 preloaded cache hit (newReads=0) and failed revalidation (hasError+hasValue) never restore a withheld site, while a fresh post-open read does and deletion still wins',
    (tester) async {
      // 1) AlertDetailScreen: preload page 1 with permitted 5@11:51, open withheld 5@11:51.
      var alertReadCount = 0;
      FakeHttpError? nextError;
      var alerts = [
        _webThreatJson(
          id: 'al-web-cache',
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          metadataOverride: const {
            'domain': 'cached-leaked.test',
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      final api = _buildApi((req) {
        alertReadCount++;
        if (nextError != null) return nextError;
        return _alertsPage(alerts, req);
      });

      final detailContainer = ProviderContainer(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          wsProvider.overrideWith((_) async => null),
        ],
      );
      addTearDown(detailContainer.dispose);

      // Preload page 1 into alertsProvider cache BEFORE opening the view.
      final detailPreload =
          detailContainer.read(alertsProvider(const AlertFilter()).future);
      await _flush(tester);
      await detailPreload;
      final detailReadsBeforeOpen = alertReadCount;

      final withheldBaseline = Alert.fromJson(
        _webThreatJson(
          id: 'al-web-cache',
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          metadataOverride: const {
            'siteNameWithheld': true,
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: detailContainer,
          child: MaterialApp(
            locale: const Locale('en'),
            theme: AppTheme.light,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: AlertDetailScreen(
              alertId: 'al-web-cache',
              initialAlert: withheldBaseline,
              nowProvider: () => DateTime(2026, 12, 29, 12, 0),
            ),
          ),
        ),
      );
      await _flush(tester);

      // Case 1: cache hit with 0 new HTTP reads must NOT reveal cached-leaked.test.
      expect(alertReadCount - detailReadsBeforeOpen, 0);
      expect(find.textContaining('cached-leaked.test'), findsNothing);

      // Case 2: failed revalidation (ordinary offline error) retaining previous hasValue must NOT reveal.
      nextError = const FakeHttpError(503, {'error': 'service_unavailable'});
      detailContainer.invalidate(alertsProvider);
      detailContainer.invalidate(alertByIdProvider('al-web-cache'));
      await _flush(tester);
      final detailRemote = detailContainer.read(alertByIdProvider('al-web-cache'));
      expect(detailRemote.hasError, isTrue);
      expect(detailRemote.hasValue, isTrue);
      expect(find.textContaining('cached-leaked.test'), findsNothing);

      // Control: successful post-open live network read restores the permitted domain.
      nextError = null;
      alerts = [
        _webThreatJson(
          id: 'al-web-cache',
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          metadataOverride: const {
            'domain': 'fresh-permitted.test',
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      detailContainer.invalidate(alertsProvider);
      detailContainer.invalidate(alertByIdProvider('al-web-cache'));
      await _flush(tester);
      expect(alertReadCount, greaterThan(detailReadsBeforeOpen));
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('alertDetailBody'))).data,
        contains('fresh-permitted.test'),
      );

      // 2) Legacy AlertDialog: same 3 checks (cache hit, offline hasError+hasValue, fresh control).
      alertReadCount = 0;
      nextError = null;
      alerts = [
        _webThreatJson(
          id: 'al-web-cache-dlg',
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          metadataOverride: const {
            'domain': 'cached-leaked.test',
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      final dialogContainer = ProviderContainer(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          wsProvider.overrideWith((_) async => null),
        ],
      );
      addTearDown(dialogContainer.dispose);

      // Preload alertsProvider page 1 with permitted cached-leaked.test.
      final dialogPreload =
          dialogContainer.read(alertsProvider(const AlertFilter()).future);
      await _flush(tester);
      await dialogPreload;

      // Now AlertsScreen loads a withheld baseline for the same alert id.
      alerts = [
        _webThreatJson(
          id: 'al-web-cache-dlg',
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          metadataOverride: const {
            'siteNameWithheld': true,
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: dialogContainer,
          child: MaterialApp(
            locale: const Locale('en'),
            theme: AppTheme.light,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: AlertsScreen(
              nowProvider: () => DateTime(2026, 12, 29, 12, 0),
              liveRefreshInterval: Duration.zero,
            ),
          ),
        ),
      );
      await _flush(tester);

      final dialogReadsBeforeOpen = alertReadCount;
      await tester.tap(find.byKey(const ValueKey('alert-card-al-web-cache-dlg')));
      await _flush(tester);
      expect(find.byType(AlertDialog), findsOneWidget);

      // Case 1: cache hit with 0 new HTTP reads must NOT reveal cached-leaked.test in dialog.
      expect(alertReadCount - dialogReadsBeforeOpen, 0);
      expect(find.textContaining('cached-leaked.test'), findsNothing);

      // Case 2: offline refresh error retaining hasValue must NOT reveal cached-leaked.test in dialog.
      nextError = const FakeHttpError(503, {'error': 'service_unavailable'});
      dialogContainer.invalidate(alertsProvider);
      dialogContainer.invalidate(alertByIdProvider('al-web-cache-dlg'));
      await _flush(tester);
      final dlgRemote = dialogContainer.read(alertByIdProvider('al-web-cache-dlg'));
      expect(dlgRemote.hasError, isTrue);
      expect(dlgRemote.hasValue, isTrue);
      expect(find.textContaining('cached-leaked.test'), findsNothing);

      // Control: successful post-open live read restores permitted domain in dialog.
      nextError = null;
      alerts = [
        _webThreatJson(
          id: 'al-web-cache-dlg',
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          metadataOverride: const {
            'domain': 'fresh-permitted.test',
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      dialogContainer.invalidate(alertsProvider);
      dialogContainer.invalidate(alertByIdProvider('al-web-cache-dlg'));
      await _flush(tester);
      expect(alertReadCount, greaterThan(dialogReadsBeforeOpen));
      expect(find.textContaining('fresh-permitted.test'), findsOneWidget);

      // 3) Deletion still wins permanently even after a fresh post-open permitted read.
      final deletedBaseline = Alert.fromJson(
        _webThreatJson(
          id: 'al-web-del-fresh',
          attemptCount: 5,
          lastHour: 11,
          lastMinute: 51,
          metadataOverride: const {
            'siteNameDeleted': true,
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      );
      alerts = [
        _webThreatJson(
          id: 'al-web-del-fresh',
          attemptCount: 6,
          lastHour: 11,
          lastMinute: 55,
          metadataOverride: const {
            'domain': 'must-stay-deleted.test',
            'bodyKey': 'alertBodyWebThreat',
          },
        ),
      ];
      await tester.pumpWidget(_wrap(
        AlertDetailScreen(
          alertId: 'al-web-del-fresh',
          initialAlert: deletedBaseline,
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
        ),
        api: api,
      ));
      await _flush(tester);
      expect(find.textContaining('must-stay-deleted.test'), findsNothing);
    },
  );

  testWidgets(
    '#2517 same-key mounted update from permitted to withheld/deleted hides domain across loading, cache hit, and offline error; only withholding restores on a fresh read',
    (tester) async {
      Future<void> verifyMountedTransition({
        required bool useDialog,
        required bool deleteInsteadOfWithhold,
      }) async {
        final alertId =
            'al-web-upd-${useDialog ? 'dlg' : 'scr'}-${deleteInsteadOfWithhold ? 'del' : 'wh'}';
        var alertReadCount = 0;
        Completer<Object?>? pending;
        FakeHttpError? nextError;
        var alerts = [
          _webThreatJson(
            id: alertId,
            attemptCount: 5,
            lastHour: 11,
            lastMinute: 51,
            metadataOverride: const {
              'domain': 'previously-permitted.test',
              'bodyKey': 'alertBodyWebThreat',
            },
          ),
        ];
        final api = _buildApi((req) {
          alertReadCount++;
          if (nextError != null) return nextError;
          final deferred = pending;
          if (deferred != null) return FakeDeferred(deferred.future);
          return _alertsPage(alerts, req);
        });

        final container = ProviderContainer(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            wsProvider.overrideWith((_) async => null),
          ],
        );
        addTearDown(container.dispose);

        final widgetKey = ValueKey('mounted-$alertId');
        Widget buildView(Alert alert) => UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                locale: const Locale('en'),
                theme: AppTheme.light,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: useDialog
                    ? Scaffold(
                        body: buildAlertDetailDialogContentForTest(
                          key: widgetKey,
                          alert: alert,
                          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
                        ),
                      )
                    : AlertDetailScreen(
                        key: widgetKey,
                        alertId: alertId,
                        initialAlert: alert,
                        nowProvider: () => DateTime(2026, 12, 29, 12, 0),
                      ),
              ),
            );

        // 1) Mount permitted 5@11:51 and adopt into retained state.
        final permitted5 = Alert.fromJson(alerts.single);
        await tester.pumpWidget(buildView(permitted5));
        await _flush(tester);
        expect(find.textContaining('previously-permitted.test'), findsAtLeastNWidgets(1));

        // 2) Update the ALREADY-MOUNTED view (same key & identity) with withheld or deleted 5@11:51.
        final restrictive5 = Alert.fromJson(
          _webThreatJson(
            id: alertId,
            attemptCount: 5,
            lastHour: 11,
            lastMinute: 51,
            metadataOverride: deleteInsteadOfWithhold
                ? const {
                    'siteNameDeleted': true,
                    'bodyKey': 'alertBodyWebThreat',
                  }
                : const {
                    'siteNameWithheld': true,
                    'bodyKey': 'alertBodyWebThreat',
                  },
          ),
        );
        final readsBeforeUpdate = alertReadCount;
        await tester.pumpWidget(buildView(restrictive5));
        await _flush(tester);

        // Cache hit (0 new reads): domain must already be hidden, count still 5@11:51.
        expect(alertReadCount - readsBeforeUpdate, 0);
        expect(find.textContaining('previously-permitted.test'), findsNothing);

        // Loading state: domain must stay hidden while refresh is in flight.
        pending = Completer<Object?>();
        container.invalidate(alertsProvider);
        container.invalidate(alertByIdProvider(alertId));
        await tester.pump();
        expect(find.textContaining('previously-permitted.test'), findsNothing);

        // Offline error with Riverpod retaining previous permitted value (hasError && hasValue): stays hidden.
        final inflight = pending;
        pending = null;
        nextError = const FakeHttpError(503, {'error': 'service_unavailable'});
        inflight.complete(
          const FakeHttpError(503, {'error': 'service_unavailable'}),
        );
        container.invalidate(alertsProvider);
        container.invalidate(alertByIdProvider(alertId));
        await _flush(tester);
        expect(find.textContaining('previously-permitted.test'), findsNothing);

        // Fresh post-open network read returning permitted domain:
        // restores ONLY when withheld; deletion remains permanent.
        nextError = null;
        alerts = [
          _webThreatJson(
            id: alertId,
            attemptCount: 6,
            lastHour: 11,
            lastMinute: 55,
            metadataOverride: const {
              'domain': 'post-update-fresh.test',
              'bodyKey': 'alertBodyWebThreat',
            },
          ),
        ];
        container.invalidate(alertsProvider);
        container.invalidate(alertByIdProvider(alertId));
        await _flush(tester);
        if (deleteInsteadOfWithhold) {
          expect(find.textContaining('post-update-fresh.test'), findsNothing);
        } else {
          expect(find.textContaining('post-update-fresh.test'), findsAtLeastNWidgets(1));
        }
      }

      await verifyMountedTransition(useDialog: false, deleteInsteadOfWithhold: false);
      await verifyMountedTransition(useDialog: false, deleteInsteadOfWithhold: true);
      await verifyMountedTransition(useDialog: true, deleteInsteadOfWithhold: false);
      await verifyMountedTransition(useDialog: true, deleteInsteadOfWithhold: true);
    },
  );

  testWidgets(
    '#2517 three-day-old grouped alert keeps its date visible in active list, full detail page, and inline site dialog',
    (tester) async {
      final now = DateTime(2026, 12, 29, 12, 0);
      final alerts = [
        _appBlockedJson(
          id: 'al-app-old',
          createdDay: 26,
          lastDay: 26,
          updatedDay: 26,
        ),
        _webThreatJson(
          id: 'al-web-old',
          createdDay: 26,
          lastDay: 26,
          updatedDay: 26,
        ),
      ];
      final api = _buildApi((req) => _alertsPage(alerts, req));

      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => now,
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
      ));
      await _flush(tester);

      // List: both cards show Dec 26 above the count line.
      expect(find.textContaining('Dec 26'), findsAtLeastNWidgets(2));
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('alert-attempt-count-al-app-old')))
            .data,
        contains('4 times'),
      );

      // Inline dialog (blocked site): shows 26 Dec on alert-detail-time and 4 times · last 11:48 below it.
      await tester.tap(find.byKey(const ValueKey('alert-card-al-web-old')));
      await _flush(tester);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('alert-detail-time'))).data,
        contains('26 Dec'),
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('alert-detail-attempt-count')))
            .data,
        contains('11:48'),
      );
      Navigator.of(tester.element(find.byType(AlertDialog))).pop();
      await _flush(tester);

      // Full detail page (blocked app): shows 26 Dec on alertDetailTime and 4 times · last 11:48 below it.
      await tester.tap(find.byKey(const ValueKey('alert-card-al-app-old')));
      await _flush(tester);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('alertDetailTime'))).data,
        contains('26 Dec'),
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('alertDetailAttemptCount')))
            .data,
        contains('11:48'),
      );
    },
  );

  testWidgets(
    '#2517 cross-midnight tries (23:50 to 00:10 local) show both local days in list, full detail, and inline dialog',
    (tester) async {
      final now = DateTime(2026, 12, 30, 8, 0);
      final alerts = [
        _appBlockedJson(
          id: 'al-app-midnight',
          createdDay: 29,
          createdHour: 23,
          createdMinute: 50,
          lastDay: 30,
          lastHour: 0,
          lastMinute: 10,
          updatedDay: 30,
          updatedHour: 0,
          updatedMinute: 15,
        ),
        _webThreatJson(
          id: 'al-web-midnight',
          createdDay: 29,
          createdHour: 23,
          createdMinute: 50,
          lastDay: 30,
          lastHour: 0,
          lastMinute: 10,
          updatedDay: 30,
          updatedHour: 0,
          updatedMinute: 15,
        ),
      ];
      final api = _buildApi((req) => _alertsPage(alerts, req));

      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => now,
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
      ));
      await _flush(tester);

      // List shows first day (Dec 29 23:50) on the original line and next day (Dec 30 00:10) in the count line.
      expect(find.textContaining('Dec 29'), findsAtLeastNWidgets(2));
      final appTileCount = tester
          .widget<Text>(find.byKey(const ValueKey('alert-attempt-count-al-app-midnight')))
          .data!;
      expect(appTileCount, contains('4 times'));
      expect(appTileCount, contains('Dec 30'));
      expect(appTileCount, contains('00:10'));

      // Inline dialog (blocked site): Yesterday 23:50 above, Dec 30 00:10 below.
      await tester.tap(find.byKey(const ValueKey('alert-card-al-web-midnight')));
      await _flush(tester);
      final dialogTime =
          tester.widget<Text>(find.byKey(const ValueKey('alert-detail-time'))).data!;
      expect(dialogTime, contains('yesterday'));
      expect(dialogTime, contains('23:50'));
      final dialogCount = tester
          .widget<Text>(find.byKey(const ValueKey('alert-detail-attempt-count')))
          .data!;
      expect(dialogCount, contains('Dec 30'));
      expect(dialogCount, contains('00:10'));
      Navigator.of(tester.element(find.byType(AlertDialog))).pop();
      await _flush(tester);

      // Full detail page (blocked app): Yesterday 23:50 above, Dec 30 00:10 below.
      await tester.tap(find.byKey(const ValueKey('alert-card-al-app-midnight')));
      await _flush(tester);
      final detailTime =
          tester.widget<Text>(find.byKey(const ValueKey('alertDetailTime'))).data!;
      expect(detailTime, contains('yesterday'));
      expect(detailTime, contains('23:50'));
      final detailCount = tester
          .widget<Text>(find.byKey(const ValueKey('alertDetailAttemptCount')))
          .data!;
      expect(detailCount, contains('Dec 30'));
      expect(detailCount, contains('00:10'));
    },
  );

  testWidgets(
    '#2517 one-try blocked app and blocked site show no repeat count in list, dialog, or detail',
    (tester) async {
      final alerts = [
        _appBlockedJson(id: 'al-app-1', attemptCount: 1, lastMinute: 42),
        _webThreatJson(id: 'al-web-1', attemptCount: 1, lastMinute: 42),
      ];
      final api = _buildApi((req) => _alertsPage(alerts, req));

      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
      ));
      await _flush(tester);

      expect(find.byKey(const ValueKey('alert-attempt-count-al-app-1')), findsNothing);
      expect(find.byKey(const ValueKey('alert-attempt-count-al-web-1')), findsNothing);
      expect(find.textContaining('time · last'), findsNothing);
      expect(find.textContaining('times · last'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('alert-card-al-web-1')));
      await _flush(tester);
      expect(find.byKey(const ValueKey('alert-detail-attempt-count')), findsNothing);
      expect(find.byKey(const ValueKey('alert-detail-time')), findsOneWidget);
      Navigator.of(tester.element(find.byType(AlertDialog))).pop();
      await _flush(tester);

      await tester.tap(find.byKey(const ValueKey('alert-card-al-app-1')));
      await _flush(tester);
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
          'createdAt': _localIso(2026, 12, 29, 11, 42),
          'lastActivityAt': _localIso(2026, 12, 29, 11, 48),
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
          'createdAt': _localIso(2026, 12, 29, 11, 42),
          'lastActivityAt': _localIso(2026, 12, 29, 11, 48),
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
          'createdAt': _localIso(2026, 12, 29, 11, 42),
          'lastActivityAt': _localIso(2026, 12, 29, 11, 48),
          'acknowledged': false,
          'attemptCount': 4,
        },
      ];
      final api = _buildApi((req) => _alertsPage(alerts, req));

      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
      ));
      await _flush(tester);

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
      final api = _buildApi((req) => _alertsPage(alerts, req));

      await tester.pumpWidget(_wrap(
        AlertsScreen(
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
          liveRefreshInterval: Duration.zero,
        ),
        api: api,
        locale: const Locale('ar'),
        textScale: 2.0,
      ));
      await _flush(tester);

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
      await _flush(tester);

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

  testWidgets(
    '#2517 non-Dio refresh error preserves retained 5@11:51 on both AlertDetailScreen and legacy AlertDialog',
    (tester) async {
      var failNonDio = false;
      final appInitial = Alert.fromJson(_appBlockedJson());
      final appUpdated = Alert.fromJson(
        _appBlockedJson(attemptCount: 5, lastHour: 11, lastMinute: 51),
      );
      final webInitial = Alert.fromJson(_webThreatJson());
      final webUpdated = Alert.fromJson(
        _webThreatJson(attemptCount: 5, lastHour: 11, lastMinute: 51),
      );
      final api = _buildApi((req) => _alertsPage([_webThreatJson()], req));

      // 1) AlertDetailScreen: 4 -> 5@11:51, then non-Dio StateError keeps 5@11:51.
      await tester.pumpWidget(_wrap(
        AlertDetailScreen(
          alertId: 'al-app-4',
          initialAlert: appInitial,
          nowProvider: () => DateTime(2026, 12, 29, 12, 0),
        ),
        api: api,
        extraOverrides: [
          alertByIdProvider('al-app-4').overrideWith((ref) async {
            if (failNonDio) throw StateError('non-dio failure');
            return AlertLookupResult.found(appUpdated);
          }),
        ],
      ));
      await _flush(tester);

      final detailCount = find.byKey(const ValueKey('alertDetailAttemptCount'));
      expect(detailCount, findsOneWidget);
      expect(tester.widget<Text>(detailCount).data, contains('5 times'));
      expect(tester.widget<Text>(detailCount).data, contains('11:51'));

      failNonDio = true;
      final detailContainer = ProviderScope.containerOf(
        tester.element(find.byType(AlertDetailScreen)),
      );
      detailContainer.invalidate(alertByIdProvider('al-app-4'));
      await _flush(tester);

      expect(tester.takeException(), isNull);
      expect(detailCount, findsOneWidget);
      expect(tester.widget<Text>(detailCount).data, contains('5 times'));
      expect(tester.widget<Text>(detailCount).data, contains('11:51'));

      // 2) Legacy AlertsScreen -> inline AlertDialog: 4 -> 5@11:51, then non-Dio StateError keeps 5@11:51.
      failNonDio = false;
      await tester.pumpWidget(
        KeyedSubtree(
          key: const ValueKey('non-dio-dialog-scope'),
          child: _wrap(
            AlertsScreen(
              nowProvider: () => DateTime(2026, 12, 29, 12, 0),
              liveRefreshInterval: Duration.zero,
            ),
            api: api,
            extraOverrides: [
              alertByIdProvider('al-web-4').overrideWith((ref) async {
                if (failNonDio) throw StateError('non-dio failure');
                return AlertLookupResult.found(webUpdated);
              }),
            ],
          ),
        ),
      );
      await _flush(tester);

      await tester.tap(find.byKey(const ValueKey('alert-card-al-web-4')));
      await _flush(tester);
      expect(find.byType(AlertDialog), findsOneWidget);

      final dialogCount =
          find.byKey(const ValueKey('alert-detail-attempt-count'));
      expect(dialogCount, findsOneWidget);
      expect(tester.widget<Text>(dialogCount).data, contains('5 times'));
      expect(tester.widget<Text>(dialogCount).data, contains('11:51'));

      failNonDio = true;
      final dialogContainer = ProviderScope.containerOf(
        tester.element(find.byType(AlertDialog)),
      );
      dialogContainer.invalidate(alertByIdProvider('al-web-4'));
      await _flush(tester);

      expect(tester.takeException(), isNull);
      expect(dialogCount, findsOneWidget);
      expect(tester.widget<Text>(dialogCount).data, contains('5 times'));
      expect(tester.widget<Text>(dialogCount).data, contains('11:51'));
      expect(webInitial.id, 'al-web-4');
    },
  );
}
