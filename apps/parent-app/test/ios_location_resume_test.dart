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

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
        'location and live channel on foreground resume on ${platform.name}',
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
      container.read(wsRetryCountProvider.notifier).state = 10;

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

      // Removing the iOS resume handler leaves the cached location at 1.0 and
      // the exhausted realtime retry budget at 10.
      final refreshes = platform == TargetPlatform.iOS ? 1 : 0;
      expect(api.calls('GET', latestRoute),
          hasLength(locationRequests + refreshes));
      expect(location.read().valueOrNull?.lat, refreshes == 1 ? 3.0 : 1.0);
      expect(socketAttempts, connectionsBeforeResume + refreshes);
      expect(container.read(wsRetryCountProvider), refreshes == 1 ? 0 : 10);

      // #1056: `FamilyShieldApp` now owns the bell badge's fallback poll, and a resume starts its 3 s
      // `BoundedRefetch` timer. Unmount so the poll is paused and no timer outlives this test.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    }, variant: TargetPlatformVariant({platform}));
  }
}
