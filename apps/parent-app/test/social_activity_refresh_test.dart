import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/core/bounded_refetch.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/providers/social_provider.dart';
import 'package:familyshield_parent/push/background_push.dart';
import 'package:familyshield_parent/push/foreground_push.dart';
import 'package:familyshield_parent/push/notification_tap.dart';

import 'fake_api_client.dart';

final _realtimeEffectsProvider =
    Provider<RealtimeEffects>((ref) => RealtimeEffects.fromRef(ref));

void main() {
  const socialRoute = '/child/child-1/social';
  late FakeApiClient api;
  late ProviderContainer container;
  late bool hasNewConcern;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({'jwt': 'fixture-session'});
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: true,
      'server_url': 'http://testserver',
      'parent_last_session_identity_v1': 'http://testserver|par-1|fam-1',
    });
    notificationTapController.clear();
    hasNewConcern = false;
    Map<String, String> concern(String id, String contact) => {
          'id': id,
          'app': 'whatsapp',
          'contact': contact,
          'severity': 'warning',
        };
    api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/social/events': (_) => {
            'items': [
              if (hasNewConcern) concern('newer', 'Recent sender'),
              concern('older', 'First sender'),
            ],
          },
    });
    container = ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(api),
      wsProvider.overrideWith((_) async => null),
    ]);
    addTearDown(container.dispose);
  });

  /// Lets a refresh arrive. The page keeps what it shows meanwhile (#2550), so no frame is due until the answer is in.
  Future<void> arrive(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pumpAndSettle();
  }

  Future<void> openSocial(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const FamilyShieldApp(),
    ));
    await tester.pumpAndSettle();
    container.read(routerProvider).go(socialRoute);
    await tester.pumpAndSettle();
    expect(find.text('First sender'), findsOneWidget);
    expect(find.text('Recent sender'), findsNothing);
    hasNewConcern = true;
  }

  testWidgets('foreground APNs alert refreshes the open concerns',
      (tester) async {
    await openSocial(tester);
    final messages = StreamController<Map<String, dynamic>>();
    final subscription = await enablePushAlerts<Map<String, dynamic>>(
      ensureFirebaseInitialized: () async {},
      registerBackgroundHandler: () {},
      configureForegroundPresentation: () async {},
      foregroundMessages: messages.stream,
      openedMessageData: const Stream.empty(),
      readInitialMessageData: () async => null,
      isApplePlatform: true,
      hasNotificationPayload: (_) => true,
      extractData: (message) => message,
      runWake: () async => WakeOutcome.nothingNew,
    );
    addTearDown(() async {
      await subscription?.cancel();
      await messages.close();
    });

    expect(subscription, isNotNull);
    final requestsBefore = api.calls('GET', '/v1/social/events').length;
    messages.add(const {'w': '1'});
    // Riverpod schedules a scope rebuild, then fake Dio handles the request.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(
        api.calls('GET', '/v1/social/events'), hasLength(requestsBefore + 1));
    expect(find.text('Recent sender'), findsOneWidget);

    // #1056: the wake also schedules the bounded count read, and a push that arrives while the app is
    // foregrounded may leave the fallback poll running. Both have their own rows in
    // alerts_badge_refresh_test.dart; here, stop the poll and let the bounded read fire before the test ends.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('returning to the foreground refreshes the open concerns',
      (tester) async {
    await openSocial(tester);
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
    await arrive(tester);
    expect(find.text('Recent sender'), findsOneWidget);

    // #1056: the resume read has its own row in alerts_badge_refresh_test.dart; here it leaves a poll and a
    // bounded read running, so take the app out of the foreground (stopping the poll) and let the bounded read
    // fire before the test ends.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets(
      'an unbound generic notification keeps the current screen and independently refreshes concerns',
      (tester) async {
    await openSocial(tester);
    var tapSignals = 0;
    void onTap() => tapSignals++;
    notificationTapController.addListener(onTap);
    addTearDown(() => notificationTapController.removeListener(onTap));
    final requestsBefore = api.calls('GET', '/v1/social/events').length;
    await handleFcmNotificationTap(const {'w': '1'},
        fetchAlerts: () async => []);
    expect(tapSignals, 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(
        container
            .read(routerProvider)
            .routerDelegate
            .currentConfiguration
            .uri
            .path,
        socialRoute);
    expect(
        container
            .read(routerProvider)
            .routerDelegate
            .currentConfiguration
            .uri
            .path,
        isNot('/alerts'));
    expect(
        api.calls('GET', '/v1/social/events'), hasLength(requestsBefore + 1));
    expect(find.text('Recent sender'), findsOneWidget);
  });

  testWidgets(
      'a cold unbound native tap leaves the ordinary dashboard and independently refreshes the feed',
      (tester) async {
    tester.view.physicalSize = const Size(420, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const FamilyShieldApp(),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(DashboardScreen), findsOneWidget);
    final feed =
        container.listen(alertsProvider(const AlertFilter()), (_, __) {});
    addTearDown(feed.close);
    await tester.pumpAndSettle();
    final requestsBefore = api.calls('GET', '/v1/alerts').length;
    final messages = StreamController<Map<String, dynamic>>();
    final subscription = await enablePushAlerts<Map<String, dynamic>>(
      ensureFirebaseInitialized: () async {},
      registerBackgroundHandler: () {},
      configureForegroundPresentation: () async {},
      foregroundMessages: messages.stream,
      openedMessageData: const Stream.empty(),
      readInitialMessageData: () async => const {'w': '1'},
      isApplePlatform: true,
      fetchAlertsForTap: () async => [],
      runWake: () async => WakeOutcome.nothingNew,
    );
    addTearDown(() async {
      await subscription?.cancel();
      await messages.close();
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    expect(
        container
            .read(routerProvider)
            .routerDelegate
            .currentConfiguration
            .uri
            .path,
        '/');
    expect(find.byType(DashboardScreen), findsOneWidget);
    expect(api.calls('GET', '/v1/alerts'), hasLength(requestsBefore + 1));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a social realtime alert refreshes only the matching child',
      (tester) async {
    final other = container.listen(socialEventsProvider('child-2'), (_, __) {});
    addTearDown(other.close);
    await openSocial(tester);
    final input = container.read(_realtimeEffectsProvider);
    final requestsBefore = api.calls('GET', '/v1/social/events').length;
    applyRealtimeMessage(input, {
      'type': 'alert',
      'payload': {'childId': 'child-1', 'category': 'sos'},
    });
    await arrive(tester);
    expect(api.calls('GET', '/v1/social/events'), hasLength(requestsBefore));
    applyRealtimeMessage(input, {
      'type': 'alert',
      'payload': {'childId': 'child-1', 'category': 'social_concern'},
    });
    await arrive(tester);
    expect(find.text('Recent sender'), findsOneWidget);
    final requests = api.calls('GET', '/v1/social/events');
    expect(requests, hasLength(requestsBefore + 1));
    expect(requests.last.query['childId'], 'child-1');
    // Let the scheduled unread-count refetch run before test teardown.
    await tester.pump(kAlertRefetchDelay);
    await arrive(tester);
  });

  testWidgets(
      '#1136 push + matching realtime + resume keep one current card per event ID',
      (tester) async {
    var version = 0;
    Map<String, String> concern(String id, String contact) => {
          'id': id,
          'app': 'whatsapp',
          'contact': contact,
          'severity': 'warning',
        };
    String sameSender() => switch (version) {
          0 => 'First sender',
          1 => 'Same sender one',
          2 => 'Same sender two',
          _ => 'Same sender three',
        };
    final combinedApi = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/social/events': (_) => {
            'items': [
              concern('evt-same', sameSender()),
              concern('evt-other', 'Second sender'),
            ],
          },
    });
    api = combinedApi;
    container = ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(api),
      wsProvider.overrideWith((_) async => null),
    ]);
    addTearDown(container.dispose);

    Future<void> expectCards({
      required String current,
      required List<String> stale,
      required int reads,
    }) async {
      expect(api.calls('GET', '/v1/social/events'), hasLength(reads),
          reason: 'each signal must cause exactly one settled social refresh');
      expect(find.byKey(const ValueKey('evt-same')), findsOneWidget,
          reason: 'same event ID must render exactly one card (rejects append/duplicate)');
      expect(find.byKey(const ValueKey('evt-other')), findsOneWidget,
          reason: 'second distinct event ID must keep exactly one card');
      expect(find.text(current), findsOneWidget,
          reason: 'card must show the current snapshot value');
      for (final old in stale) {
        expect(find.text(old), findsNothing,
            reason: 'stale snapshot $old must be replaced');
      }
      expect(find.text('Second sender'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'no card/key/layout exception');
    }

    await openSocial(tester);
    final initialReads = api.calls('GET', '/v1/social/events').length;
    await expectCards(current: 'First sender', stale: const [], reads: initialReads);

    final messages = StreamController<Map<String, dynamic>>();
    final subscription = await enablePushAlerts<Map<String, dynamic>>(
      ensureFirebaseInitialized: () async {},
      registerBackgroundHandler: () {},
      configureForegroundPresentation: () async {},
      foregroundMessages: messages.stream,
      openedMessageData: const Stream.empty(),
      readInitialMessageData: () async => null,
      isApplePlatform: true,
      hasNotificationPayload: (_) => true,
      extractData: (message) => message,
      runWake: () async => WakeOutcome.nothingNew,
    );
    addTearDown(() async {
      await subscription?.cancel();
      await messages.close();
    });
    expect(subscription, isNotNull);

    version = 1;
    messages.add(const {'w': '1'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await arrive(tester);
    await expectCards(
      current: 'Same sender one',
      stale: const ['First sender'],
      reads: initialReads + 1,
    );

    version = 2;
    applyRealtimeMessage(container.read(_realtimeEffectsProvider), {
      'type': 'alert',
      'payload': {'childId': 'child-1', 'category': 'social_concern'},
    });
    await arrive(tester);
    await expectCards(
      current: 'Same sender two',
      stale: const ['First sender', 'Same sender one'],
      reads: initialReads + 2,
    );

    version = 3;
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
    await arrive(tester);
    await expectCards(
      current: 'Same sender three',
      stale: const ['First sender', 'Same sender one', 'Same sender two'],
      reads: initialReads + 3,
    );

    // Stop the badge poll and bounded count refetch before teardown.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 4));
  });
}
