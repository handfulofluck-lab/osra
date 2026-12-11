import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/features/alerts/app_alert_presentation.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

Alert _timeRequestAlert({
  String id = 'req-time-1',
  dynamic minutes = '15',
  bool acknowledged = false,
  DateTime? createdAt,
  String? timeRequestDay,
  bool timeRequestExpired = false,
  Map<String, dynamic>? timeRequestResolution,
}) =>
    Alert.fromJson({
      'id': id,
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'severity': 'info',
      'category': 'app_blocked',
      'title': 'App blocked: Layla asked for 15 minutes',
      'body': 'Layla requested 15 extra minutes on Redmi',
      'createdAt': (createdAt ?? DateTime.utc(2026, 12, 11, 21, 15))
          .toUtc()
          .toIso8601String(),
      'acknowledged': acknowledged,
      'metadata': {
        'requestType': 'time',
        'reason': 'daily_limit',
        'minutes': minutes,
      },
      if (timeRequestDay != null) 'timeRequestDay': timeRequestDay,
      'timeRequestExpired': timeRequestExpired,
      if (timeRequestResolution != null)
        'timeRequestResolution': timeRequestResolution,
    });

Alert _accessRequestAlert({
  String id = 'req-access-1',
  bool acknowledged = false,
  Map<String, dynamic>? accessRequestResolution,
  String? metadataResolution,
}) =>
    Alert.fromJson({
      'id': id,
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'severity': 'info',
      'category': 'app_blocked',
      'title': 'Access requested',
      'body': 'Layla asked to open Roblox',
      'createdAt': '2026-12-11T21:10:00Z',
      'acknowledged': acknowledged,
      'metadata': {
        'requestType': 'access',
        'packageId': 'com.roblox.client',
        'appName': 'Roblox',
        if (metadataResolution != null) 'resolution': metadataResolution,
      },
      if (accessRequestResolution != null)
        'accessRequestResolution': accessRequestResolution,
    });

Alert _blockedAppAlert({String id = 'blk-1'}) => Alert.fromJson({
      'id': id,
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'severity': 'info',
      'category': 'app_blocked',
      'title': 'App blocked: Space Run',
      'body': 'Layla tried to open Space Run',
      'createdAt': '2026-12-11T21:05:00Z',
      'acknowledged': false,
      'metadata': {
        'packageId': 'com.example.spacerun',
        'appName': 'Space Run',
      },
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  group('#1709 fault 1: lock-screen notification and alert-list titles across all 3 alert kinds',
      () {
    // Mutant M1: reverting `VisibleAlert.from` to call `l10n.alertTitleFor`
    // unconditionally returns "App blocked" instead of `alertTitleTimeRequest`
    // and fails this 7-locale check.
    test(
        'time request uses localized Bureau title in all 7 locales and keeps PII off lock screen',
        () async {
      const expected = <String, String>{
        'en': 'Request for more time',
        'ar': 'طلب وقت إضافي',
        'fr': 'Demande de temps supplémentaire',
        'id': 'Permintaan waktu tambahan',
        'ms': 'Permintaan masa tambahan',
        'tr': 'Ek süre isteği',
        'ur': 'اضافی وقت کی درخواست',
      };

      for (final minutes in <dynamic>[15, '15', 30, '60', 60]) {
        final alert = _timeRequestAlert(minutes: minutes);
        for (final entry in expected.entries) {
          final l10n = await AppLocalizations.delegate.load(Locale(entry.key));
          final visible = VisibleAlert.from(
            alert,
            l10n: l10n,
            isEnglish: entry.key == 'en',
          );
          expect(visible.title, entry.value,
              reason: 'locale=${entry.key}, minutes=$minutes');
          expect(visible.body, l10n.alertPushBodyGeneric,
              reason: 'locale=${entry.key}, minutes=$minutes');
          expect(visible.title, isNot(contains('Layla')));
          expect(visible.body, isNot(contains('Layla')));
          expect(visible.title, isNot(contains('15')));
          expect(visible.body, isNot(contains('Redmi')));
        }
      }
    });

    test(
        'real app_blocked and access_request stay distinct from time requests on lock screen',
        () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final ar = await AppLocalizations.delegate.load(const Locale('ar'));

      final blockedEn =
          VisibleAlert.from(_blockedAppAlert(), l10n: en, isEnglish: true);
      final blockedAr =
          VisibleAlert.from(_blockedAppAlert(), l10n: ar, isEnglish: false);
      expect(blockedEn.title, en.alertTitleAppBlocked);
      expect(blockedEn.title, isNot(en.alertTitleTimeRequest));
      expect(blockedEn.body, en.alertPushBodyGeneric);
      expect(blockedAr.title, ar.alertTitleAppBlocked);
      expect(blockedAr.title, isNot(ar.alertTitleTimeRequest));

      final accessEn =
          VisibleAlert.from(_accessRequestAlert(), l10n: en, isEnglish: true);
      final accessAr =
          VisibleAlert.from(_accessRequestAlert(), l10n: ar, isEnglish: false);
      expect(accessEn.title, en.alertTitleAppBlocked);
      expect(accessEn.title, isNot(en.alertTitleTimeRequest));
      expect(accessEn.title, isNot(contains('Roblox')));
      expect(accessEn.body, en.alertPushBodyGeneric);
      expect(accessAr.title, ar.alertTitleAppBlocked);
      expect(accessAr.title, isNot(ar.alertTitleTimeRequest));
    });

    testWidgets(
        'P-14 alert list shows distinct in-app titles for app_blocked, access request, and time request',
        (tester) async {
      final localNow = DateTime(2026, 12, 12, 0, 27);
      final localAt = DateTime(2026, 12, 12, 0, 15);
      final api = FakeApiClient({
        ...standardRoutes(
          familyMe: {
            'family': {'id': 'fam-1', 'name': 'Al-Mansoor'},
            'parent': {
              'id': 'p-1',
              'email': 'parent@example.com',
              'displayName': 'Parent',
              'role': 'owner',
              'permissions': ['alerts', 'rules'],
            },
            'children': [
              {'id': 'child-1', 'displayName': 'Layla'},
            ],
            'devices': [
              {
                'id': 'dev-1',
                'childId': 'child-1',
                'platform': 'android',
                'model': 'Redmi',
              },
            ],
          },
          alerts: [
            {
              'id': 'blk-1',
              'childId': 'child-1',
              'deviceId': 'dev-1',
              'severity': 'info',
              'category': 'app_blocked',
              'title': 'App blocked',
              'body': '',
              'createdAt': localAt.toUtc().toIso8601String(),
              'acknowledged': false,
              'metadata': {
                'packageId': 'com.example.spacerun',
                'appName': 'Space Run',
              },
            },
            {
              'id': 'req-access-1',
              'childId': 'child-1',
              'deviceId': 'dev-1',
              'severity': 'info',
              'category': 'app_blocked',
              'title': 'Access requested',
              'body': '',
              'createdAt': localAt.toUtc().toIso8601String(),
              'acknowledged': false,
              'metadata': {
                'requestType': 'access',
                'packageId': 'com.roblox.client',
                'appName': 'Roblox',
              },
            },
            {
              'id': 'req-time-1',
              'childId': 'child-1',
              'deviceId': 'dev-1',
              'severity': 'info',
              'category': 'app_blocked',
              'title': 'App blocked',
              'body': '',
              'createdAt': localAt.toUtc().toIso8601String(),
              'acknowledged': false,
              'metadata': {
                'requestType': 'time',
                'reason': 'daily_limit',
                'minutes': '15',
              },
            },
          ],
        ),
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            clockProvider.overrideWithValue(() => localNow),
          ],
          child: localizedTestApp(
            AlertsP14Screen(
              nowProvider: () => localNow,
              liveRefreshInterval: Duration.zero,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Alerts segment holds the real blocked app (NOT time or access requests).
      expect(find.textContaining('Space Run'), findsOneWidget);
      expect(find.textContaining('asked for 15'), findsNothing);
      expect(find.textContaining('Roblox'), findsNothing);

      // Requests segment holds access request and time request with their distinct titles.
      await tester.tap(find.byKey(const ValueKey('p14-seg-requests')));
      await tester.pumpAndSettle();
      expect(find.textContaining('asked for 15 more minutes'), findsOneWidget);
      expect(find.textContaining('asks to use'), findsOneWidget);
      expect(find.textContaining('Roblox'), findsWidgets);
      expect(find.text('App blocked'), findsNothing);
    });
  });

  group('#1709 fault 2: Requests badge never counts already-decided requests', () {
    // Mutant M2: removing `hasParentRequestResolution(a)` from
    // `isPendingParentRequest` makes `computeP14BadgeCount` return 1 for a
    // declined/granted request whose `acknowledged` was reset to false.
    test(
        'computeP14BadgeCount ignores decided time/access requests even when acknowledged is false',
        () {
      final declinedReopened = _timeRequestAlert(
        id: 't-declined',
        acknowledged: false,
        timeRequestResolution: {
          'action': 'decline',
          'minutes': null,
          'actorName': 'Ahmed',
          'resolvedAt': '2026-12-11T21:18:00Z',
        },
      );
      final grantedReopened = _timeRequestAlert(
        id: 't-granted',
        acknowledged: false,
        timeRequestResolution: {
          'action': 'grant',
          'minutes': 60,
          'actorName': 'Ahmed',
          'resolvedAt': '2026-12-11T21:15:00Z',
        },
      );
      final expiredTime = _timeRequestAlert(
        id: 't-expired',
        acknowledged: false,
        timeRequestExpired: true,
      );
      final accessResolvedReceipt = _accessRequestAlert(
        id: 'a-resolved-receipt',
        acknowledged: false,
        accessRequestResolution: {
          'action': 'allowed',
          'actorName': 'Ahmed',
          'resolvedAt': '2026-12-11T21:12:00Z',
        },
      );
      final accessResolvedMeta = _accessRequestAlert(
        id: 'a-resolved-meta',
        acknowledged: false,
        metadataResolution: 'kept_blocked',
      );
      final openTime = _timeRequestAlert(id: 't-open', acknowledged: false);

      expect(
        computeP14BadgeCount([
          declinedReopened,
          grantedReopened,
          expiredTime,
          accessResolvedReceipt,
          accessResolvedMeta,
        ]),
        0,
      );
      expect(
        computeP14BadgeCount([
          declinedReopened,
          accessResolvedReceipt,
          openTime,
        ]),
        1,
      );
    });

    test('mergeAlertsInPlace does not pin decided requests with acknowledged:false',
        () {
      final declinedReopened = _timeRequestAlert(
        id: 't-declined-older',
        createdAt: DateTime.utc(2026, 12, 11, 21, 10),
        acknowledged: false,
        timeRequestResolution: {
          'action': 'decline',
          'minutes': null,
          'actorName': 'Ahmed',
          'resolvedAt': '2026-12-11T21:11:00Z',
        },
      );
      final newerAlert = Alert.fromJson({
        'id': 'newer-tamper',
        'childId': 'child-1',
        'severity': 'warning',
        'category': 'tamper',
        'title': 'Tamper',
        'body': '',
        'createdAt': '2026-12-11T21:20:00Z',
        'acknowledged': false,
      });

      final merged = mergeAlertsInPlace([], [declinedReopened, newerAlert]);
      expect(merged.map((a) => a.id).toList(), ['newer-tamper', 't-declined-older']);
    });

    testWidgets(
        'P-14 Requests segment hides badge count when all requests are decided (even if acknowledged is false)',
        (tester) async {
      final localNow = DateTime(2026, 12, 12, 0, 27);
      final t1 = DateTime(2026, 12, 12, 0, 15);
      final t2 = DateTime(2026, 12, 12, 0, 17);
      final api = FakeApiClient({
        ...standardRoutes(
          alerts: [
            {
              'id': 'req-1',
              'childId': 'child-1',
              'deviceId': 'dev-1',
              'severity': 'info',
              'category': 'app_blocked',
              'title': 'App blocked',
              'body': '',
              'createdAt': t1.toUtc().toIso8601String(),
              'acknowledged': true,
              'metadata': {
                'requestType': 'time',
                'reason': 'daily_limit',
                'minutes': '60',
              },
              'timeRequestDay': '2026-12-11',
              'timeRequestExpired': false,
              'timeRequestResolution': {
                'action': 'grant',
                'minutes': 60,
                'actorName': 'Ahmed',
                'resolvedAt': t1.toUtc().toIso8601String(),
              },
            },
            {
              'id': 'req-2',
              'childId': 'child-1',
              'deviceId': 'dev-1',
              'severity': 'info',
              'category': 'app_blocked',
              'title': 'App blocked',
              'body': '',
              'createdAt': t2.toUtc().toIso8601String(),
              // Simulates a delayed summary resetting acknowledged=false while resolution exists.
              'acknowledged': false,
              'metadata': {
                'requestType': 'time',
                'reason': 'daily_limit',
                'minutes': '15',
              },
              'timeRequestDay': '2026-12-11',
              'timeRequestExpired': false,
              'timeRequestResolution': {
                'action': 'decline',
                'minutes': null,
                'actorName': 'Ahmed',
                'resolvedAt':
                    t2.add(const Duration(minutes: 1)).toUtc().toIso8601String(),
              },
            },
          ],
        ),
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            clockProvider.overrideWithValue(() => localNow),
          ],
          child: localizedTestApp(
            AlertsP14Screen(
              initialSegment: P14Segment.requests,
              nowProvider: () => localNow,
              liveRefreshInterval: Duration.zero,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Both requests are listed and the Requests pill shows no "1" badge even
      // though req-2 arrived with acknowledged: false alongside its resolution.
      expect(find.byKey(const ValueKey('p14-row-req-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('p14-row-req-2')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('p14-seg-requests')),
          matching: find.text('1'),
        ),
        findsNothing,
      );
    });
  });

  group('#1709 fault 3: local-date day grouping (no UTC "Yesterday" after local midnight)',
      () {
    // Mutant M3: restoring `a.timeRequestDay ?? dayKey(ts.toLocal())` groups a
    // 00:15 local request with a UTC `timeRequestDay: '2026-12-11'` under
    // "Yesterday" instead of "Today", failing both unit and widget tests.
    test(
        'alertLocalDayKey uses local effectiveTimestamp even when server timeRequestDay is previous UTC day',
        () {
      final localMidnightPlus15 = DateTime(2026, 12, 12, 0, 15);
      final alert = _timeRequestAlert(
        createdAt: localMidnightPlus15,
        timeRequestDay: '2026-12-11',
      );
      expect(alertLocalDayKey(alert), '2026-12-12');
      expect(
        alertLocalDayKey(alert),
        dayKey(alert.effectiveTimestamp!.toLocal()),
      );

      final noTimestamp = Alert.fromJson({
        'id': 'no-ts',
        'childId': 'child-1',
        'severity': 'info',
        'category': 'app_blocked',
        'title': 'App blocked',
        'body': '',
        'metadata': {'requestType': 'time', 'reason': 'daily_limit', 'minutes': '15'},
        'timeRequestDay': '2026-12-11',
      });
      expect(alertLocalDayKey(noTimestamp), '2026-12-11');
    });

    testWidgets(
        'P-14 Requests groups 00:15 local request under Today, not Yesterday, when server timeRequestDay is UTC yesterday',
        (tester) async {
      final localNow = DateTime(2026, 12, 12, 0, 27);
      final localAt = DateTime(2026, 12, 12, 0, 15);
      final api = FakeApiClient({
        ...standardRoutes(
          alerts: [
            {
              'id': 'req-midnight',
              'childId': 'child-1',
              'deviceId': 'dev-1',
              'severity': 'info',
              'category': 'app_blocked',
              'title': 'App blocked',
              'body': '',
              'createdAt': localAt.toUtc().toIso8601String(),
              'acknowledged': true,
              'metadata': {
                'requestType': 'time',
                'reason': 'daily_limit',
                'minutes': '60',
              },
              // UTC date (21:15Z on 11 Dec in Doha UTC+3) must not push a 00:15 local row to Yesterday.
              'timeRequestDay': '2026-12-11',
              'timeRequestExpired': false,
              'timeRequestResolution': {
                'action': 'grant',
                'minutes': 60,
                'actorName': 'Ahmed',
                'resolvedAt': localAt.toUtc().toIso8601String(),
              },
            },
          ],
        ),
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            clockProvider.overrideWithValue(() => localNow),
          ],
          child: localizedTestApp(
            AlertsP14Screen(
              initialSegment: P14Segment.requests,
              nowProvider: () => localNow,
              liveRefreshInterval: Duration.zero,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Yesterday'), findsNothing);
      expect(find.byKey(const ValueKey('p14-row-req-midnight')), findsOneWidget);
    });
  });
}
