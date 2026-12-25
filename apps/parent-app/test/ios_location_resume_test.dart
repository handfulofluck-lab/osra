import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/features/map/child_location_view.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';

import 'fake_api_client.dart';

void main() {
  const latestRoute = '/v1/location/child-1/latest';
  const childId = 'child-1';

  // #1867: Android used to stay without the live channel after the retries ran out, also when the parent came
  // back to the app. Now it catches up like iOS, but only when the channel is down.
  // Mutants: iOS only again (row 2 red); reopen on every Android resume (row 3 red).
  for (final (platform, tries, catchesUp) in [
    (TargetPlatform.iOS, 10, true),
    (TargetPlatform.android, 10, true),
    (TargetPlatform.android, 0, false),
  ]) {
    testWidgets(
        'location and live channel on foreground resume on ${platform.name}, failed tries: $tries',
        (tester) async {
      FlutterSecureStorage.setMockInitialValues({'jwt': 'fixture-session'});
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: true,
        'server_url': 'http://testserver',
        'parent_last_session_identity_v1': 'http://testserver|par-1|fam-1',
      });

      var latitude = 1.0;
      var socketAttempts = 0;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET $latestRoute': (_) => {
              'latest': {'deviceId': 'device-1', 'lat': latitude, 'lng': 2.0},
            },
      });
      final container = ProviderContainer(overrides: [
        apiClientProvider.overrideWithValue(api),
        placeNameProvider.overrideWith((_, __) async => null),
        wsProvider.overrideWith((_) async {
          socketAttempts++;
          return null;
        }),
      ]);
      addTearDown(container.dispose);
      final location = container.listen(locationProvider(childId), (_, __) {});
      addTearDown(location.close);
      final socket = container.listen(wsProvider, (_, __) {});
      addTearDown(socket.close);

      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const FamilyShieldApp(),
      ));
      await tester.pumpAndSettle();
      expect(container.read(authProvider).isAuthenticated, isTrue);
      expect(location.read().valueOrNull?.lat, 1.0);
      final locationRequests = api.calls('GET', latestRoute).length;
      final connectionsBeforeResume = socketAttempts;
      latitude = 3.0;
      container.read(wsRetryCountProvider.notifier).state = tries;

      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();

      // Removing the resume handler leaves the cached location at 1.0 and
      // the exhausted realtime retry budget at 10.
      final refreshes = catchesUp ? 1 : 0;
      expect(api.calls('GET', latestRoute),
          hasLength(locationRequests + refreshes));
      expect(location.read().valueOrNull?.lat, refreshes == 1 ? 3.0 : 1.0);
      expect(socketAttempts, connectionsBeforeResume + refreshes);
      expect(container.read(wsRetryCountProvider), 0);

      // #1056: `FamilyShieldApp` now owns the bell badge's fallback poll, and a resume starts its 3 s
      // `BoundedRefetch` timer. Unmount so the poll is paused and no timer outlives this test.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    }, variant: TargetPlatformVariant({platform}));
  }
}
