import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/map/child_location_view.dart';
import 'package:familyshield_parent/features/map/map_engine.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geocoding/geocoding.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #869: the parent app could *show* a `locate_now` in the command history but had no way to send one, so
/// "Locate the child" had nothing behind it. The action reuses the Bureau's existing label, and this row is what
/// makes it real rather than a button that exists and posts nothing.
void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  const deviceCommandPath = '/v1/devices/dev-1/command';

  testWidgets('the device card can ask the phone for its location',
      (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST $deviceCommandPath': (_) => {'status': 'pending'},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();

    // The action lives on the Location tab, next to the state a parent reads when there is no position.
    await tester.tap(find.text('Location'));
    await tester.pumpAndSettle();

    final locate = find.text('Locate now');
    expect(locate, findsOneWidget,
        reason: 'the parent must be able to ask for a position at all');
    await tester.ensureVisible(locate);
    await tester.tap(locate);
    await tester.pumpAndSettle();

    final commands =
        api.requests.where((request) => request.method == 'POST').toList();
    expect(commands.single.path, deviceCommandPath);
    expect(commands.single.body, {'command': 'locate_now'},
        reason: 'the POST must carry the command the server accepts');
    expect(
      find.text(
          'Locate now queued for Pixel 7a — the device has not confirmed it yet.'),
      findsOneWidget,
    );
  });

  /// The refusal the server already produces — a phone whose grant cannot answer — must reach the parent as the
  /// Bureau's sentence, not as `queued`. The API answers `{status: "failed", reason}` for exactly this case.
  testWidgets('a refused locate shows the reason instead of claiming it was queued',
      (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST $deviceCommandPath': (_) => {
            'status': 'failed',
            // The agent's real vocabulary (`command_messages.dart:31`), not a token I invented: the
            // first version of this row used a made-up reason and silently exercised the fallback.
            'reason': 'background_location_missing',
          },
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Location'));
    await tester.pumpAndSettle();

    final locate = find.text('Locate now');
    await tester.ensureVisible(locate);
    await tester.tap(locate);
    await tester.pumpAndSettle();

    expect(find.textContaining('was not sent'), findsOneWidget,
        reason: 'a refusal must say it was not sent, not that it was queued');
    expect(find.textContaining('queued for'), findsNothing);
  });

  /// Cross-family review F2 (`7039886009`): a child can have more than one phone. The first version of this PR
  /// wired one unlabelled button to `devices.first`, so an iPhone 13 would have been queried and the Galaxy Tab
  /// beside it could never be asked — with nothing on screen saying which phone the tap would reach.
  testWidgets('with two phones there is one locate button each, naming the phone',
      (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(familyMe: familyMeMixedDevices()),
      'POST /v1/devices/dev-3/command': (_) => {'status': 'pending'},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Location'));
    await tester.pumpAndSettle();

    final second = find.byKey(const ValueKey('locateNow-dev-3'));
    expect(second, findsOneWidget, reason: 'the second device needs its own action');
    expect(find.text('Locate now (${ltrIsolate('Galaxy Tab')})'), findsOneWidget,
        reason: 'the label names the phone, so the parent knows which one is asked');

    await tester.ensureVisible(second);
    await tester.tap(second);
    await tester.pumpAndSettle();

    final commands =
        api.requests.where((request) => request.method == 'POST').toList();
    expect(commands.single.path, '/v1/devices/dev-3/command',
        reason: 'an unlabelled button to devices.first is the bug this row pins');
    expect(commands.single.body, {'command': 'locate_now'});
  });

  /// Cross-family review F1/`M3` (`7039886009`): the server answers `{status: "pending"}` **before** the phone has
  /// the command, so re-reading `/latest` at that moment returns the same 404 or the same older fix. The first
  /// version did exactly that, and deleting the line left all six checks green — this row is what makes the
  /// behaviour visible either way. The fresh fix arrives through the `/v1/ws` `location` message instead, which
  /// `realtime_refresh_test.dart:85` already covers.
  testWidgets('a queued answer does not re-read the location it could not have changed',
      (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST $deviceCommandPath': (_) => {'status': 'pending'},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Location'));
    await tester.pumpAndSettle();

    int latestReads() => api.calls('GET', '/v1/location/child-1/latest').length;
    final before = latestReads();

    final locate = find.text('Locate now');
    await tester.ensureVisible(locate);
    await tester.tap(locate);
    await tester.pumpAndSettle();

    expect(latestReads(), before,
        reason: 'queueing the command cannot have produced a new fix, so asking for one is a wasted read; '
            'the position arrives on the location message from /v1/ws');
  });

  /// #1529: dragging the map pauses follow (`_following = false`). Pressing "Locate now" must turn
  /// follow back on so the map re-centres on the last known fix immediately and follows the fresh
  /// ping when it arrives.
  ///
  /// Mutants:
  /// 1. Omit incrementing `_followRequest` on "Locate now" in `_LocationTab` → camera stays dragged
  ///    away after tapping "Locate now", `recentreMap` stays visible, and the fresh ping does not re-centre.
  /// 2. Call `_recentre()` on `followRequest` change without setting `_following = true` → camera
  ///    snaps to the old fix but ignores the fresh ping when it arrives.
  testWidgets(
      'Locate now re-centres a dragged map at once and follows the fresh fix (#1529)',
      (tester) async {
    final now = DateTime.utc(2026, 12, 5, 11, 0);
    var currentPing = LocationPing(
      deviceId: 'dev-1',
      lat: 25.1124,
      lng: 55.1980,
      accuracyM: 18,
      timestamp: now,
    );
    final freshPing = LocationPing(
      deviceId: 'dev-1',
      lat: 25.2048,
      lng: 55.2708,
      accuracyM: 18,
      timestamp: now.add(const Duration(minutes: 1)),
    );
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/location/child-1/latest': (_) => {
            'latest': {
              'deviceId': currentPing.deviceId,
              'lat': currentPing.lat,
              'lng': currentPing.lng,
              'accuracyM': currentPing.accuracyM,
              'timestamp': currentPing.timestamp!.toIso8601String(),
            },
          },
      'POST $deviceCommandPath': (_) => {'status': 'pending'},
    });
    final container = ProviderContainer(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        placemarkLookupProvider.overrideWithValue(
          (_, __, ___) async => const [Placemark(locality: 'Dubai')],
        ),
        osmTestMapsProvider.overrideWithValue(true),
      ],
    );

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Location'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 100));

    MapCamera camera() =>
        tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!.camera;
    expect(camera().center.latitude, closeTo(currentPing.lat, 1e-6));
    expect(find.byKey(const ValueKey('recentreMap')), findsNothing);

    // Drag the map away so follow pauses.
    await tester.drag(find.byType(FlutterMap), const Offset(120, 80));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('recentreMap')), findsOneWidget);
    expect(camera().center.latitude, isNot(closeTo(currentPing.lat, 1e-3)));

    // Tap "Locate now": map re-centres immediately on the last fix and re-enables follow.
    final locate = find.byKey(const ValueKey('locateNow-dev-1'));
    await tester.ensureVisible(locate);
    await tester.tap(locate);
    await tester.pump(const Duration(milliseconds: 200));

    expect(camera().center.latitude, closeTo(currentPing.lat, 1e-6),
        reason: 'Locate now must re-centre on the last fix immediately');
    expect(camera().center.longitude, closeTo(currentPing.lng, 1e-6));
    expect(find.byKey(const ValueKey('recentreMap')), findsNothing,
        reason: 'Locate now must turn follow back on');

    // A fresh ping arrives (as /v1/ws invalidates locationProvider): map follows it.
    currentPing = freshPing;
    container.invalidate(locationProvider('child-1'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 100));

    expect(camera().center.latitude, closeTo(freshPing.lat, 1e-6),
        reason: 'after Locate now, the map must follow the fresh fix when it arrives');
    expect(camera().center.longitude, closeTo(freshPing.lng, 1e-6));

    // Dispose container before the fake-async pending-timer check runs (placeNameProvider caches for 1h).
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });

  /// The server asks for the right to read a location; without it the button is not there.
  /// Mutant: dropping `mayLocate` in the Location tab offers it to the guardian without the right.
  for (final (who, role, permissions, offered) in [
    ('a guardian without the location right', 'guardian', ['devices', 'alerts'], false),
    ('a guardian with the location right', 'guardian', ['devices', 'location'], true),
    ('a co-parent, who reads every location', 'co-parent', ['devices'], true),
    ('the owner', 'owner', <String>[], true),
  ]) {
    testWidgets('Locate now is ${offered ? '' : 'not '}offered to $who', (tester) async {
      final me = familyMeMixedDevices();
      me['parent'] = {...me['parent'] as Map<String, dynamic>, 'role': role, 'permissions': permissions};
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(FakeApiClient(standardRoutes(familyMe: me)))],
        child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Location'));
      await tester.pumpAndSettle();

      expect(find.text('No location reported yet'), findsOneWidget, reason: 'the tab itself is open');
      expect(find.textContaining('Locate now'), offered ? findsNWidgets(2) : findsNothing);
    });
  }
}
