import 'dart:async';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/features/alerts/app_alert_presentation.dart';
import 'package:familyshield_parent/features/alerts/time_request_actions.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

const _decisionPath = '/v1/alerts/qa-request/time-decision';
const _alertJson = <String, dynamic>{
  'id': 'qa-request',
  'childId': 'child-1',
  'deviceId': 'dev-1',
  'category': 'app_blocked',
  'createdAt': '2026-11-26T15:00:00Z',
  'metadata': {'requestType': 'time', 'minutes': '15', 'reason': 'daily_limit'},
};
const _grant = {
  'action': 'grant',
  'minutes': 30,
  'actorName': 'Sarah',
  'resolvedAt': '2026-11-26T15:02:00Z',
};

Finder _button(String action) => find.byKey(ValueKey('time-request-$action'));

Future<FakeApiClient> _pump(
  WidgetTester tester,
  FakeRoute decision, {
  Alert? alert,
  Map<String, dynamic>? family,
  bool tile = false,
}) async {
  final api = FakeApiClient({
    ...standardRoutes(familyMe: family, alerts: [_alertJson]),
    'POST $_decisionPath': decision,
  });
  final request = alert ?? Alert.fromJson(_alertJson);
  await tester.pumpWidget(ProviderScope(
    overrides: [apiClientProvider.overrideWithValue(api)],
    child: localizedTestApp(Scaffold(
      body:
          tile ? AlertTile(alert: request) : TimeRequestActions(alert: request),
    )),
  ));
  await tester.pumpAndSettle();
  return api;
}

/// #1787: the fixture's `dev-1` (the device that sent the request) with a Screen Time report.
Map<String, dynamic> _withIphoneScreenTime(
    Map<String, dynamic> family, String state) {
  return _editDev1(family, (d) => {
        ...d,
        'platform': 'ios',
        'setup': {
          'reportedAt': DateTime.now().toUtc().toIso8601String(),
          'features': {'screen_time': state},
        },
      });
}

/// #1787: the fixture's `dev-1` on another platform.
Map<String, dynamic> _withPlatform(Map<String, dynamic> family, String platform) =>
    _editDev1(family, (d) => {...d, 'platform': platform});

Map<String, dynamic> _editDev1(Map<String, dynamic> family,
    Map<String, dynamic> Function(Map<String, dynamic>) edit) {
  return {
    ...family,
    'devices': [
      for (final d in (family['devices'] as List).cast<Map<String, dynamic>>())
        d['id'] == 'dev-1' ? edit(d) : d,
    ],
  };
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
      'accepts Android decimal-string minutes and keeps access requests separate',
      () {
    final request = Alert.fromJson(_alertJson);
    expect(request.requestedScreenTimeMinutes, 15);
    expect(
        request.copyWith(metadata: {
          'requestType': 'time',
          'minutes': 60,
          'reason': 'daily_limit',
        }).requestedScreenTimeMinutes,
        60);
    expect(
        request.copyWith(metadata: {
          'requestType': 'time',
          'minutes': '60',
          'reason': 'daily_limit',
        }).requestedScreenTimeMinutes,
        60);
    expect(
        request.copyWith(metadata: {
          'requestType': 'time',
          'minutes': 45,
          'reason': 'daily_limit',
        }).requestedScreenTimeMinutes,
        isNull);
    expect(
        TimeRequestResolution.fromJson({..._grant, 'minutes': 60})
            ?.grantedMinutes,
        60);
    expect(isAccessRequestAlert(request), isFalse);
    final access = request
        .copyWith(metadata: {'requestType': 'access', 'packageId': 'qa.app'});
    expect(access.requestedScreenTimeMinutes, isNull);
    expect(isAccessRequestAlert(access), isTrue);
    expect(
        request.copyWith(metadata: {
          'requestType': 'time',
          'minutes': 30,
          'reason': 'bedtime',
        }).requestedScreenTimeMinutes,
        isNull);
  });

  test('preserves the durable decision when a stale feed refresh arrives', () {
    final open = Alert.fromJson(_alertJson);
    final decided = Alert.fromJson({
      ..._alertJson,
      'acknowledged': true,
      'timeRequestResolution': _grant,
    });
    final merged = mergeAlertsInPlace([decided], [open]);
    expect(merged.single.acknowledged, isTrue);
    expect(merged.single.timeRequestResolution?.actorName, 'Sarah');
    expect(merged.single.timeRequestResolution?.grantedMinutes, 30);
  });

  test('keeps own decision evidence when legacy readback omits viewer identity',
      () {
    final legacy = Alert.fromJson({
      ..._alertJson,
      'acknowledged': true,
      'timeRequestResolution': _grant,
    });
    final own = legacy.copyWith(
      timeRequestResolution:
          TimeRequestResolution.fromJson(_grant, ownSubmission: true),
    );
    final confirmed = Alert.fromJson({
      ..._alertJson,
      'acknowledged': true,
      'timeRequestResolution': {..._grant, 'decidedByViewer': false},
    });
    expect(
        mergeAlertsInPlace([own], [legacy])
            .single
            .timeRequestResolution
            ?.decidedByViewer,
        isTrue);
    expect(
        mergeAlertsInPlace([own], [confirmed])
            .single
            .timeRequestResolution
            ?.decidedByViewer,
        isFalse);
  });

  testWidgets('conflict displays the caregiver and their winning grant',
      (tester) async {
    final api = await _pump(
        tester,
        (_) => const FakeHttpError(409, {
              'error': 'time_request_already_resolved',
              'resolution': _grant,
            }));
    await tester.tap(_button('grant-15'));
    await tester.pumpAndSettle();
    expect(api.calls('POST', _decisionPath).single.body,
        {'action': 'grant', 'minutes': 15});
    expect(api.requests.where((req) => req.method == 'POST'), hasLength(1));
    expect(find.textContaining('Sarah'), findsOneWidget);
    expect(find.textContaining('30'), findsOneWidget);
    expect(_button('grant-15'), findsNothing);
  });

  testWidgets('locks all actions while a grant is loading', (tester) async {
    final pending = Completer<Object?>();
    final api = await _pump(tester, (_) => FakeDeferred(pending.future));
    await tester.tap(_button('grant-30'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(_button('grant-15')).onPressed, isNull);
    expect(tester.widget<OutlinedButton>(_button('decline')).onPressed, isNull);
    pending.complete({'resolution': _grant});
    await tester.pumpAndSettle();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(api.calls('POST', _decisionPath).single.body,
        {'action': 'grant', 'minutes': 30});
    expect(find.text('You already gave 30 minutes today'), findsOneWidget);
  });

  testWidgets(
      'decline takes one decision request and retries after a failed write',
      (tester) async {
    var calls = 0;
    final api = await _pump(tester, (_) {
      if (++calls == 1) return const FakeHttpError(500);
      return {
        'resolution': {..._grant, 'action': 'decline', 'minutes': null}
      };
    });
    await tester.tap(_button('decline'));
    await tester.pumpAndSettle();
    expect(_button('decline'), findsOneWidget);
    await tester.tap(_button('decline'));
    await tester.pumpAndSettle();
    expect(api.calls('POST', _decisionPath).map((call) => call.body), [
      {'action': 'decline'},
      {'action': 'decline'},
    ]);
    expect(find.textContaining('declined this request'), findsOneWidget);
  });

  testWidgets('legacy acknowledged requests show the handled state',
      (tester) async {
    final api = await _pump(
        tester,
        (_) => const FakeHttpError(409, {
              'error': 'time_request_already_resolved',
              'resolution': null,
            }));
    await tester.tap(_button('grant-15'));
    await tester.pumpAndSettle();
    expect(find.text('This request was handled'), findsOneWidget);
    expect(_button('decline'), findsNothing);
    expect(api.calls('POST', _decisionPath), hasLength(1));
  });

  // #1787: the iPhone daily-limit shield now sends a real time request, so the parent answers it here.
  testWidgets('an iPhone with Screen Time running offers the grant controls',
      (tester) async {
    final api = await _pump(tester, (_) => _grant,
        family: _withIphoneScreenTime(familyMeMixedDevices(), 'ready'));
    expect(_button('grant-15'), findsOneWidget);
    expect(_button('grant-30'), findsOneWidget);
    expect(_button('grant-60'), findsOneWidget);
    expect(_button('decline'), findsOneWidget);
    expect(find.text('Not available'), findsNothing);
    await tester.tap(_button('grant-30'));
    await tester.pumpAndSettle();
    expect(api.calls('POST', _decisionPath), hasLength(1));
  });

  testWidgets('an iPhone that has not reported yet still offers the grant',
      (tester) async {
    await _pump(tester, (_) => throw StateError('unexpected decision'),
        family: familyMeMixedDevices());
    expect(_button('grant-15'), findsOneWidget);
    expect(_button('decline'), findsOneWidget);
  });

  for (final state in ['unavailable', 'not_supported']) {
    testWidgets('an iPhone whose Screen Time is $state keeps "Unavailable"',
        (tester) async {
      await _pump(tester, (_) => throw StateError('unexpected decision'),
          family: _withIphoneScreenTime(familyMeMixedDevices(), state));
      expect(_button('grant-15'), findsNothing);
      expect(_button('decline'), findsNothing);
      expect(find.text('Not available'), findsOneWidget);
    });
  }

  testWidgets('a computer never offers the time grant', (tester) async {
    await _pump(tester, (_) => throw StateError('unexpected decision'),
        family: _withPlatform(familyMeMixedDevices(), 'windows'));
    expect(_button('grant-15'), findsNothing);
    expect(find.text('Not available'), findsOneWidget);
  });

  testWidgets('the Android path is unchanged', (tester) async {
    await _pump(tester, (_) => throw StateError('unexpected decision'),
        family: _withPlatform(familyMeMixedDevices(), 'android'));
    expect(_button('grant-15'), findsOneWidget);
    expect(_button('decline'), findsOneWidget);
  });

  testWidgets('alert tile uses the P-20 build switch', (tester) async {
    await _pump(tester, (_) => throw StateError('unexpected decision'),
        tile: true);
    expect(_button('grant-15'),
        timeRequestActionsEnabled ? findsOneWidget : findsNothing);
  });

  // #1602 regressions: Dec 6 -> Dec 8 expiry, traveling-parent timezone boundary, and answered receipts.
  testWidgets(
      'Dec 6 expired request shows its real date and expired state with no Grant action in Alerts and Detail',
      (tester) async {
    final dec6Json = <String, dynamic>{
      'id': 'req-dec6',
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'category': 'app_blocked',
      'severity': 'info',
      'createdAt': '2026-12-06T12:00:00Z',
      'acknowledged': false,
      'metadata': {
        'requestType': 'time',
        'minutes': '30',
        'reason': 'daily_limit',
      },
      'timeRequestDay': '2026-12-06',
      'timeRequestExpired': true,
    };
    final dec6 = Alert.fromJson(dec6Json);
    final api = FakeApiClient(standardRoutes(alerts: [dec6Json]));

    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 8, 8, 0)),
      ],
      child: localizedTestApp(Scaffold(body: AlertTile(alert: dec6))),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('asked for 30 more minutes on '), findsOneWidget);
    expect(find.textContaining('Dec 6'), findsWidgets);
    expect(find.textContaining('today'), findsNothing);
    expect(find.byKey(const ValueKey('time-request-expired')), findsOneWidget);
    expect(find.textContaining('Expired — this request was for '), findsOneWidget);
    expect(_button('grant-15'), findsNothing);
    expect(_button('grant-30'), findsNothing);
    expect(_button('decline'), findsNothing);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 8, 8, 0)),
      ],
      child: localizedTestApp(
        AlertDetailScreen(
          alertId: dec6.id,
          initialAlert: dec6,
          nowProvider: () => DateTime.utc(2026, 12, 8, 8, 0),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('asked for 30 more minutes on '), findsOneWidget);
    expect(find.textContaining('Extra screen time for '), findsOneWidget);
    expect(find.textContaining('today'), findsNothing);
    expect(find.byKey(const ValueKey('time-request-expired')), findsOneWidget);
    expect(find.byKey(const ValueKey('alertDetailMarkReviewed')), findsNothing);
    expect(_button('grant-15'), findsNothing);
    expect(_button('grant-30'), findsNothing);
    expect(_button('decline'), findsNothing);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 8, 8, 0)),
      ],
      child: localizedTestApp(
        Scaffold(body: AlertTile(alert: dec6)),
        locale: const Locale('ar'),
        textDirection: TextDirection.rtl,
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('في '), findsOneWidget);
    expect(find.textContaining('6'), findsWidgets);
    expect(find.textContaining('اليوم'), findsNothing);
    expect(find.byKey(const ValueKey('time-request-expired')), findsOneWidget);
    expect(find.textContaining('منتهي الصلاحية'), findsOneWidget);
    expect(_button('grant-15'), findsNothing);
  });

  testWidgets(
      'traveling parent in another timezone follows server timeRequestDay and timeRequestExpired without client clock math',
      (tester) async {
    // Parent phone clock is still on Dec 7, while family in Asia/Dubai crossed into Dec 8
    // so the server marks this Dec 7 family-day request expired.
    final tzJson = <String, dynamic>{
      'id': 'req-tz-boundary',
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'category': 'app_blocked',
      'severity': 'info',
      'createdAt': '2026-12-07T19:50:00Z',
      'acknowledged': false,
      'metadata': {
        'requestType': 'time',
        'minutes': '15',
        'reason': 'daily_limit',
      },
      'timeRequestDay': '2026-12-07',
      'timeRequestExpired': true,
    };
    final alert = Alert.fromJson(tzJson);
    final api = FakeApiClient(standardRoutes(alerts: [tzJson]));
    final phoneNowStillDec7 = DateTime(2026, 12, 7, 12, 10);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => phoneNowStillDec7),
      ],
      child: localizedTestApp(Scaffold(body: AlertTile(alert: alert))),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('asked for 15 more minutes on '), findsOneWidget);
    expect(find.textContaining('Dec 7'), findsWidgets);
    expect(find.textContaining('today'), findsNothing);
    expect(find.byKey(const ValueKey('time-request-expired')), findsOneWidget);
    expect(_button('grant-15'), findsNothing);
    expect(_button('grant-30'), findsNothing);
    expect(_button('decline'), findsNothing);
  });

  testWidgets(
      'answered Dec 6 request viewed on Dec 8 keeps receipt with real decision date and no today wording',
      (tester) async {
    final answeredDec6Json = <String, dynamic>{
      'id': 'req-dec6-answered',
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'category': 'app_blocked',
      'severity': 'info',
      'createdAt': '2026-12-06T12:00:00Z',
      'acknowledged': true,
      'metadata': {
        'requestType': 'time',
        'minutes': '30',
        'reason': 'daily_limit',
      },
      'timeRequestDay': '2026-12-06',
      'timeRequestExpired': true,
      'timeRequestResolution': {
        'action': 'grant',
        'minutes': 30,
        'actorName': 'Sarah',
        'resolvedAt': '2026-12-06T12:05:00Z',
      },
    };
    final alert = Alert.fromJson(answeredDec6Json);
    final api = FakeApiClient(standardRoutes(alerts: [answeredDec6Json]));

    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 8, 8, 0)),
      ],
      child: localizedTestApp(Scaffold(body: AlertTile(alert: alert))),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('asked for 30 more minutes on '), findsOneWidget);
    expect(find.byKey(const ValueKey('time-request-receipt')), findsOneWidget);
    expect(find.textContaining('Sarah'), findsOneWidget);
    expect(find.textContaining('gave 30 minutes'), findsOneWidget);
    expect(find.textContaining('Decided '), findsOneWidget);
    expect(find.textContaining('Dec 6'), findsWidgets);
    expect(find.textContaining('today'), findsNothing);
    expect(find.byKey(const ValueKey('time-request-expired')), findsNothing);
    expect(_button('grant-15'), findsNothing);
  });

  testWidgets(
      '409 time_request_expired switches open actions into expired state without retry failure',
      (tester) async {
    final api = await _pump(
      tester,
      (_) => const FakeHttpError(409, {
        'error': 'time_request_expired',
        'timeRequestDay': '2026-12-07',
        'timeRequestExpired': true,
      }),
    );
    await tester.tap(_button('grant-15'));
    await tester.pumpAndSettle();

    expect(api.calls('POST', _decisionPath), hasLength(1));
    expect(find.byKey(const ValueKey('time-request-expired')), findsOneWidget);
    expect(find.textContaining('Dec 7'), findsOneWidget);
    expect(_button('grant-15'), findsNothing);
    expect(_button('grant-30'), findsNothing);
    expect(_button('decline'), findsNothing);
  });

  test('expired time requests do not pin ahead of newer alerts or add to P-14 Requests badge',
      () {
    final expired = Alert.fromJson({
      ..._alertJson,
      'id': 'req-old-expired',
      'createdAt': '2026-12-06T12:00:00Z',
      'timeRequestDay': '2026-12-06',
      'timeRequestExpired': true,
    });
    final staleUnexpired = Alert.fromJson({
      ..._alertJson,
      'id': 'req-old-expired',
      'createdAt': '2026-12-06T12:00:00Z',
      'timeRequestDay': '2026-12-06',
      'timeRequestExpired': false,
    });
    final newerInfo = Alert.fromJson({
      'id': 'newer-alert',
      'childId': 'child-1',
      'severity': 'warning',
      'category': 'web_threat',
      'title': 'Blocked site',
      'body': 'Body',
      'createdAt': '2026-12-08T10:00:00Z',
      'acknowledged': false,
    });
    final openToday = Alert.fromJson({
      ..._alertJson,
      'id': 'req-today',
      'createdAt': '2026-12-08T09:00:00Z',
      'timeRequestDay': '2026-12-08',
      'timeRequestExpired': false,
    });

    final merged = mergeAlertsInPlace([expired], [staleUnexpired, newerInfo, openToday]);
    expect(merged.map((a) => a.id).toList(), [
      'req-today',
      'newer-alert',
      'req-old-expired',
    ]);
    expect(merged.last.timeRequestExpired, isTrue);
    expect([expired, openToday].where(p14NeedsParent).length, 1);
  });

  // #1602 + #1583/#1584 review (Codex 7517064962): 60-minute (1 h) asks must classify identically
  // when current-day actionable and when expired in Alerts and Detail.
  testWidgets(
      'current-day 60-minute request stays actionable and grants 60 minutes via time-decision',
      (tester) async {
    final openHourJson = <String, dynamic>{
      'id': 'qa-request',
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'category': 'app_blocked',
      'severity': 'info',
      'createdAt': '2026-12-08T08:00:00Z',
      'acknowledged': false,
      'metadata': {
        'requestType': 'time',
        'minutes': '60',
        'reason': 'daily_limit',
      },
      'timeRequestDay': '2026-12-08',
      'timeRequestExpired': false,
    };
    final api = await _pump(
      tester,
      (_) => {
        'resolution': {
          'action': 'grant',
          'minutes': 60,
          'actorName': 'Sarah',
          'resolvedAt': '2026-12-08T08:05:00Z',
        },
      },
      alert: Alert.fromJson(openHourJson),
    );

    expect(_button('grant-60'), findsOneWidget);
    await tester.tap(_button('grant-60'));
    await tester.pumpAndSettle();

    expect(api.calls('POST', _decisionPath).single.body,
        {'action': 'grant', 'minutes': 60});
    expect(find.byKey(const ValueKey('time-request-receipt')), findsOneWidget);
    expect(find.text('You already gave 60 minutes today'), findsOneWidget);
    expect(_button('grant-60'), findsNothing);
  });

  testWidgets(
      'expired string-"60" hour request shows dated history and expired state in Alerts and Detail',
      (tester) async {
    final expiredHourJson = <String, dynamic>{
      'id': 'req-dec6-hour',
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'category': 'app_blocked',
      'severity': 'info',
      'createdAt': '2026-12-06T12:00:00Z',
      'acknowledged': false,
      'metadata': {
        'requestType': 'time',
        'minutes': '60',
        'reason': 'daily_limit',
      },
      'timeRequestDay': '2026-12-06',
      'timeRequestExpired': true,
    };
    final expiredHour = Alert.fromJson(expiredHourJson);
    expect(expiredHour.requestedScreenTimeMinutes, 60);
    final api = FakeApiClient(standardRoutes(alerts: [expiredHourJson]));

    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 8, 8, 0)),
      ],
      child: localizedTestApp(Scaffold(body: AlertTile(alert: expiredHour))),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('asked for 60 more minutes on '), findsOneWidget);
    expect(find.textContaining('Dec 6'), findsWidgets);
    expect(find.textContaining('today'), findsNothing);
    expect(find.byKey(const ValueKey('time-request-expired')), findsOneWidget);
    expect(_button('grant-15'), findsNothing);
    expect(_button('grant-30'), findsNothing);
    expect(_button('grant-60'), findsNothing);
    expect(_button('decline'), findsNothing);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 8, 8, 0)),
      ],
      child: localizedTestApp(
        AlertDetailScreen(
          alertId: expiredHour.id,
          initialAlert: expiredHour,
          nowProvider: () => DateTime.utc(2026, 12, 8, 8, 0),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('asked for 60 more minutes on '), findsOneWidget);
    expect(find.textContaining('Extra screen time for '), findsOneWidget);
    expect(find.textContaining('today'), findsNothing);
    expect(find.byKey(const ValueKey('time-request-expired')), findsOneWidget);
    expect(find.byKey(const ValueKey('alertDetailMarkReviewed')), findsNothing);
    expect(_button('grant-60'), findsNothing);
    expect(_button('decline'), findsNothing);
  });
}
