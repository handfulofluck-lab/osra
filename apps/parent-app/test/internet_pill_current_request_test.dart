import 'dart:async';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/controls_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

void main() {
  final child = Child.fromJson({'id': 'child-1', 'displayName': 'Test child', 'birthYear': 2015});

  // Mutant: an optimistic rebuild removes the retry button's ref and permits
  // a second command through the pill while the retry POST is still in flight.
  testWidgets('a delayed retry disables the pill until the server replies', (tester) async {
    final pending = Completer<Object?>();
    const base = '/v1/controls/children/child-1';
    final api = FakeApiClient({
      'GET $base/status': (_) => {
        'paused': true,
        'internetRequest': {
          'id': 'r1',
          'action': 'pause',
          'devices': [
            {'deviceId': 'one', 'commandId': 'c1', 'status': pending.isCompleted ? 'acked' : 'failed'},
          ],
        },
      },
      'POST $base/pause': (_) => FakeDeferred(pending.future),
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(Scaffold(body: InternetPill(
        child: child,
        devices: [Device.fromJson({'id': 'one', 'childId': child.id, 'platform': 'android', 'model': 'Tablet'})],
      )), theme: AppTheme.light),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('retryInternet-child-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(find.text('Pausing internet…'), findsOneWidget);
    await tester.tap(find.text('Pausing internet…'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    pending.complete({'ok': true});
    await tester.pumpAndSettle();
    expect(find.text('Internet paused'), findsOneWidget);
    expect(api.calls('POST', '$base/pause'), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  // Mutants: send the inverse, retry per device, retry without confirmation,
  // or replay an old dialog after a newer request replaces it.
  for (final action in ['pause', 'resume']) {
    for (final scenario in ['confirm', 'cancel', 'superseded', 'ios unavailable', 'no devices']) {
      testWidgets('$action child-wide retry / $scenario', (tester) async {
        var currentId = 'r1';
        const base = '/v1/controls/children/child-1';
        final api = FakeApiClient({
          'GET $base/status': (_) => {
            'paused': action == 'pause',
            'internetRequest': {
              'id': currentId,
              'action': action,
              'devices': [
                {'deviceId': 'one', 'commandId': 'c1', 'status': 'failed'},
                {'deviceId': 'two', 'commandId': null, 'status': 'unknown'},
              ],
            },
          },
          'POST $base/$action': (_) => {'ok': true},
        });
        final devices = [
          if (scenario != 'no devices')
            for (final id in ['one', 'two'])
              Device.fromJson({'id': id, 'childId': child.id, 'platform': scenario == 'ios unavailable' ? 'ios' : 'android', 'model': id}),
        ];
        await tester.pumpWidget(ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(Scaffold(body: InternetPill(child: child, devices: devices)), theme: AppTheme.light),
        ));
        await tester.pumpAndSettle();
        final retry = find.byKey(const ValueKey('retryInternet-child-1'));
        if (scenario == 'ios unavailable' || scenario == 'no devices') {
          expect(retry, findsNothing);
          return;
        }
        expect(find.text('Send $action to all devices again'), findsOneWidget);
        final scope = ProviderScope.containerOf(tester.element(retry), listen: false);
        await tester.tap(retry);
        await tester.pumpAndSettle();
        expect(api.calls('POST', '$base/$action'), isEmpty);
        if (scenario == 'superseded') {
          currentId = 'r2';
          scope.invalidate(childInternetStatusProvider(child.id));
          await tester.pumpAndSettle();
        }
        await tester.tap(scenario == 'cancel' ? find.text('Cancel') : find.byType(FilledButton));
        await tester.pumpAndSettle();
        expect(api.calls('POST', '$base/$action'), hasLength(scenario == 'confirm' ? 1 : 0));
        expect(api.calls('POST', '$base/${action == 'pause' ? 'resume' : 'pause'}'), isEmpty);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final row in [
    (
      'a pause returned before all devices acknowledge',
      'pause',
      ['delivered', 'pending'],
      'Pausing internet…',
      false,
    ),
    (
      'a pause confirmed by every target',
      'pause',
      ['acked', 'acked'],
      'Internet paused',
      false,
    ),
    (
      'a resume with one failed device',
      'resume',
      ['acked', 'failed'],
      'Resumed on some devices',
      true,
    ),
    (
      'a resume confirmed by every target',
      'resume',
      ['acked', 'acked'],
      'Internet resumed',
      false,
    ),
    (
      'a pause with no remaining device confirmation path',
      'pause',
      ['unknown', 'unknown'],
      'Pause not confirmed',
      true,
    ),
    (
      'a resume recorded with no paired devices',
      'resume',
      <String>[],
      'Resume not confirmed',
      true,
    ),
  ]) {
    final (description, action, statuses, ui, showsDelivery) = row;
    testWidgets(description, (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final api = FakeApiClient({
        'GET /v1/controls/children/child-1/status': (_) => {
          'paused': action == 'pause',
          'internetRequest': {
            'action': action,
            'devices': [
              for (final (i, status) in statuses.indexed)
                {'deviceId': 'dev-${1 + 2 * i}', 'commandId': 'cmd-$i', 'status': status},
            ],
          },
        },
      });
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(
          Scaffold(body: InternetPill(
            child: child,
            devices: [
              for (final i in statuses.asMap().keys)
                Device.fromJson({'id': 'dev-${1 + 2 * i}', 'childId': child.id, 'model': 'Phone $i'}),
            ],
          )),
          theme: AppTheme.light,
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text(ui), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(find.text('Command delivery'), showsDelivery ? findsOneWidget : findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }
}
