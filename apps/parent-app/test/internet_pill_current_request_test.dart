import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/controls_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

void main() {
  final child = Child.fromJson({'id': 'child-1', 'displayName': 'Test child', 'birthDate': '2015-06-15'});

  const route = '/v1/controls/children/child-1';
  Map<String, Object> receipt(String id, {String status = 'pending'}) => {
    'paused': true,
    'internetRequest': {
      'id': id,
      'action': 'pause',
      'devices': [
        {'deviceId': 'one', 'commandId': 'c1', 'status': 'failed'},
        {'deviceId': 'two', 'commandId': 'c2', 'status': status},
      ],
    },
  };

  Future<void> showPill(WidgetTester tester, FakeApiClient api) async {
    final devices = [
      for (final id in ['one', 'two'])
        Device.fromJson({'id': id, 'childId': child.id, 'platform': 'android', 'model': id}),
    ];
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(Scaffold(body: InternetPill(child: child, devices: devices)), theme: AppTheme.light),
    ));
    await tester.pumpAndSettle();
  }

  // Mutants: compare just the request/action, count devices instead of
  // matching IDs, trust a cached receipt, or ignore changed exclusions.
  for (final action in ['pause', 'resume']) {
    for (final change in ['add', 'remove', 'swap', 'exclude', 'family first', 'confirmed', 'reorder']) {
      testWidgets('retry roster / $action / $change', (tester) async {
        var changed = false;
        final api = FakeApiClient({
          'GET /v1/family/me': (_) => {
            'devices': [
              for (final id in changed ? ['one', 'three'] : ['one', 'two'])
                {'id': id, 'childId': child.id, 'platform': 'android', 'model': id},
            ],
          },
          'GET $route/status': (_) {
            final removed = changed && (change == 'remove' || change == 'swap');
            final excluded = changed && change == 'exclude';
            final done = changed && change == 'confirmed';
            final rows = [
              {'deviceId': 'one', 'commandId': 'c1', 'status': done ? 'acked' : 'failed'},
              {
                'deviceId': 'two',
                'commandId': excluded ? null : 'c2',
                'status': removed || change == 'exclude' ? 'unknown' : (done ? 'acked' : 'expired'),
              },
              if (changed && (change == 'add' || change == 'swap'))
                {'deviceId': 'three', 'commandId': null, 'status': 'unknown'},
            ];
            return {
              'internetRequest': {
                'id': 'r1',
                'action': action,
                'devices': changed && change == 'reorder' ? rows.reversed.toList() : rows,
              },
            };
          },
          'POST $route/$action': (_) => {'ok': true},
        });
        await showPill(tester, api);
        final retry = find.byKey(const ValueKey('retryInternet-child-1'));
        final scope = ProviderScope.containerOf(tester.element(retry), listen: false);
        await tester.tap(retry);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        changed = true;
        if (change == 'family first') {
          scope.read(familyProvider);
          await tester.pumpAndSettle();
          final devices = scope.read(familyProvider).requireValue.devicesFor(child.id);
          expect(devices.map((device) => device.id), ['one', 'three']);
        }
        await tester.tap(find.byType(FilledButton));
        await tester.pumpAndSettle();
        final posts = api.requests.where((request) => request.method == 'POST');
        if (change == 'reorder') {
          expect(posts.map((request) => request.path), ['$route/$action']);
        } else {
          expect(posts, isEmpty);
          expect(find.byType(SnackBar), findsNothing);
          expect(find.text('Pausing internet…'), findsNothing);
          expect(find.text('Resuming internet…'), findsNothing);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  // Mutants: drop the dialog-to-family comparison, drop the requirement that
  // every paired ID still has a receipt, or trust a cached family during a
  // pending or failed refresh. Each would send an unintended child-wide POST.
  for (final action in ['pause', 'resume']) {
    for (final change in ['subset', 'omitted', 'missing twice', 'loading', 'error', 'same']) {
      testWidgets('retry with refreshed family / $action / $change', (tester) async {
        var changed = false;
        final delayed = Completer<Object?>();
        Map<String, dynamic> family(List<String> ids) => {
          'devices': [
            for (final id in ids)
              {'id': id, 'childId': child.id, 'platform': 'android', 'model': id},
          ],
        };
        final api = FakeApiClient({
          'GET /v1/family/me': (_) {
            if (changed && change == 'loading') return FakeDeferred(delayed.future);
            if (changed && change == 'error') return const FakeHttpError(503);
            final ids = changed && change == 'subset' ? ['one'] : ['one', 'two'];
            return family(ids);
          },
          'GET $route/status': (_) => {
            'internetRequest': {
              'id': 'r1',
              'action': action,
              'devices': [
                {'deviceId': 'one', 'commandId': 'c1', 'status': 'failed'},
                // A missing row projects as unknown. The raw response must
                // still cover both devices before a retry can go ahead.
                if (change != 'missing twice' && !(changed && change == 'omitted'))
                  {'deviceId': 'two', 'commandId': 'c2', 'status': change == 'omitted' ? 'unknown' : 'expired'},
              ],
            },
          },
          'POST $route/$action': (_) => {'ok': true},
        });
        await showPill(tester, api);
        final retry = find.byKey(const ValueKey('retryInternet-child-1'));
        final scope = ProviderScope.containerOf(tester.element(retry), listen: false);
        scope.read(familyProvider);
        await tester.pumpAndSettle();
        expect(scope.read(familyProvider).requireValue.devicesFor(child.id).map((d) => d.id), ['one', 'two']);
        await tester.tap(retry);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);

        changed = true;
        scope.invalidate(familyProvider);
        scope.read(familyProvider);
        await tester.pumpAndSettle();
        final seen = scope.read(familyProvider);
        expect(seen.hasValue, isTrue, reason: 'the previous roster survives loading or error');
        expect(seen.isLoading, change == 'loading');
        expect(seen.hasError, change == 'error');
        expect(seen.requireValue.devicesFor(child.id).map((d) => d.id),
            change == 'subset' ? ['one'] : ['one', 'two']);
        await tester.tap(find.byType(FilledButton));
        await tester.pumpAndSettle();
        if (change == 'loading') {
          expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
          delayed.complete(family(['one', 'three']));
          await tester.pumpAndSettle();
          expect(scope.read(familyProvider).requireValue.devicesFor(child.id).map((d) => d.id), ['one', 'three']);
        }
        expect(api.calls('GET', '/v1/family/me'), hasLength(2));
        expect(api.calls('GET', '$route/status').length, greaterThanOrEqualTo(2));
        final posts = api.requests.where((r) => r.method == 'POST');
        expect(posts.map((r) => r.path), change == 'same' ? ['$route/$action'] : <String>[]);
        expect(find.byType(SnackBar), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }

  // Mutants: drop a confirmed retry during a refresh, use the stale value
  // after an error or replacement, or send before the refresh completes.
  for (final outcome in ['same', 'newer', 'failed']) {
    testWidgets('retry waits for an in-flight refresh / $outcome', (tester) async {
      final refresh = Completer<Object?>();
      var reads = 0;
      final api = FakeApiClient({
        'GET $route/status': (_) => ++reads == 2 ? FakeDeferred(refresh.future) : receipt('r1'),
        'POST $route/pause': (_) => {'ok': true},
      });
      await showPill(tester, api);
      await tester.tap(find.byKey(const ValueKey('retryInternet-child-1')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 15));
      await tester.pumpAndSettle(const Duration(milliseconds: 1));
      expect(reads, 2);
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(api.calls('POST', '$route/pause'), isEmpty);
      refresh.complete(outcome == 'failed' ? const FakeHttpError(503) : receipt(outcome == 'same' ? 'r1' : 'r2'));
      await tester.pumpAndSettle();
      expect(api.calls('POST', '$route/pause'), hasLength(outcome == 'same' ? 1 : 0));
      expect(api.calls('POST', '$route/resume'), isEmpty);
      if (outcome == 'failed') expect(find.byType(SnackBar), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle(const Duration(milliseconds: 1));
    });
  }

  // Mutants: poll every 15 seconds indefinitely, keep slowing down after
  // five minutes, carry the delay into a new request or poll after expiry.
  testWidgets('offline refresh backs off per request and stops on expiry', (tester) async {
    var id = 'r1';
    var status = 'pending';
    var reads = 0;
    final api = FakeApiClient({
      'GET $route/status': (_) {
        reads++;
        return receipt(id, status: status);
      },
    });
    await showPill(tester, api);
    expect(reads, 1);
    Future<void> expectNext(int seconds) async {
      final before = reads;
      await tester.pump(Duration(seconds: seconds - 1));
      await tester.pumpAndSettle(const Duration(milliseconds: 1));
      expect(reads, before);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(reads, before + 1);
    }

    for (final seconds in [15, 30, 60, 120, 240, 300, 300]) {
      await expectNext(seconds);
    }
    id = 'r2';
    status = 'delivered';
    final scope = ProviderScope.containerOf(tester.element(find.byType(InternetPill)), listen: false);
    final fresh = scope.refresh(childInternetStatusProvider(child.id).future);
    await tester.pumpAndSettle();
    expect((await fresh).requestId, id);
    expect(reads, 9);
    status = 'expired';
    await expectNext(15);
    await tester.pump(const Duration(minutes: 10));
    await tester.pumpAndSettle();
    expect(reads, 10);
  });

  // Mutant: isolate the live label from the node that has the tap action.
  testWidgets('the tappable pill announces its current state', (tester) async {
    final api = FakeApiClient({'GET $route/status': (_) => receipt('r1', status: 'acked')});
    await showPill(tester, api);
    final node = tester.getSemantics(find.text('Paused on some devices'));
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    expect(node.label, 'Paused on some devices');
    expect(node.flagsCollection.isLiveRegion, isTrue);
  });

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
