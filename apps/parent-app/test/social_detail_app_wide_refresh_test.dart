import 'dart:async';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_p15.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/social_provider.dart';
import 'package:familyshield_parent/push/background_push.dart';
import 'package:familyshield_parent/push/foreground_push.dart';
import 'package:familyshield_parent/push/notification_tap.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';

/// #1136: a push, a foreground resume and a notification tap carry no child ID, and each can follow a
/// realtime frame the socket missed. An alert detail that is already open must catch up on all three, the
/// same way the concerns list does, and must keep asking for its own events only.
void main() {
  late bool hasContext;
  late FakeApiClient api;
  late ProviderContainer container;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({'jwt': 'fixture-session'});
    notificationTapController.clear();
    hasContext = false;
    api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/social/events': (req) {
        final ids = ((req.query['eventIds'] ?? req.query['eventId'] ?? '')
                as String)
            .split(',')
            .where((id) => id.isNotEmpty);
        return {
          'items': [
            for (final id in ids)
              {
                'id': id,
                'childId': req.query['childId'],
                'app': 'whatsapp',
                'contact': 'Jay',
                'severity': 'warning',
                'concernTypes': ['cyberbullying'],
                'preview': 'Excerpt $id',
                'createdAt': '2026-11-26T11:42:00Z',
                'flaggedDirection': 'inbound',
                if (hasContext && id == 'ev-1')
                  'contextAfter': [
                    {'text': 'Later synthetic line', 'direction': 'outbound'},
                  ],
              },
          ],
        };
      },
    });
    container = ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(api),
      wsProvider.overrideWith((_) async => null),
      p15AlertDetailEnabledProvider.overrideWithValue(true),
    ]);
  });

  List<Map<String, dynamic>> reads() => [
        for (final call in api.calls('GET', '/v1/social/events'))
          Map<String, dynamic>.from(call.query),
      ];

  Alert alertFor(List<String> eventIds) => Alert(
        id: 'alert-1',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'warning',
        category: 'social_concern',
        title: 'Concerning message',
        body: '',
        createdAt: DateTime.utc(2026, 11, 26, 11, 42),
        metadata: {
          'app': 'whatsapp',
          'contact': 'Jay',
          'concernTypes': ['cyberbullying'],
          'sourceEventIds': eventIds,
          'primarySocialEventId': eventIds.first,
          'latestSourceEventId': eventIds.first,
          'socialMessageCount': eventIds.length,
        },
      );

  Future<void> openDetail(WidgetTester tester, List<String> eventIds) async {
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('en'),
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        // Watched exactly as FamilyShieldApp does, so the real push, tap and lifecycle listeners are live.
        home: Consumer(builder: (context, ref, _) {
          ref.watch(appWideRefreshProvider);
          return AlertDetailScreen(
            alertId: 'alert-1',
            initialAlert: alertFor(eventIds),
          );
        }),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDetailP15Body), findsOneWidget);
    expect(find.text('Later synthetic line'), findsNothing);
    expect(reads(), hasLength(1));
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
  }

  /// The badge's bounded count read outlives the signal; let it fire, then drop the listeners.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(const Duration(seconds: 4));
  }

  void background(WidgetTester tester) {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  void resume(WidgetTester tester) {
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  Future<void> push(WidgetTester tester) async {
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
    expect(subscription, isNotNull);
    addTearDown(() async {
      await subscription?.cancel();
      await messages.close();
    });
    messages.add(const {'w': '1'});
  }

  Future<void> returnToForeground(WidgetTester tester) async {
    background(tester);
    resume(tester);
  }

  final signals = <String, Future<void> Function(WidgetTester)>{
    'a foreground push': push,
    'a return to the foreground': returnToForeground,
    'a notification tap': (_) =>
        handleFcmNotificationTap(const {'w': '1'}, fetchAlerts: () async => []),
  };

  for (final MapEntry(key: name, value: signal) in signals.entries) {
    testWidgets('$name refreshes the open alert detail once', (tester) async {
      await openDetail(tester, ['ev-1']);
      final before = reads().single;
      hasContext = true;

      await signal(tester);
      await settle(tester);

      expect(reads(), hasLength(2), reason: 'one new scoped read: ${reads()}');
      expect(reads().last, before, reason: 'the query must not widen');
      expect(find.text('Later synthetic line'), findsOneWidget);
      expect(find.byType(AlertDetailP15Body), findsOneWidget);
      expect(api.calls('POST', '/v1/alerts/alert-1/ack'), isEmpty);
      expect(tester.takeException(), isNull);
      await finish(tester);
    });
  }

  testWidgets('a resume keeps the exact grouped query', (tester) async {
    await openDetail(tester, ['ev-1', 'ev-2']);
    final before = reads().single;
    expect(before['eventIds'], 'ev-1,ev-2');
    hasContext = true;

    await returnToForeground(tester);
    await settle(tester);

    expect(reads(), hasLength(2));
    expect(reads().last, before);
    expect(find.text('Later synthetic line'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('a resume refreshes an open single-event preview',
      (tester) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: Consumer(builder: (context, ref, _) {
        ref.watch(appWideRefreshProvider);
        ref.watch(
            socialConcernProvider((childId: 'child-1', eventId: 'ev-1')));
        return const SizedBox();
      }),
    ));
    await settle(tester);
    expect(reads(), hasLength(1));

    await returnToForeground(tester);
    await settle(tester);

    expect(reads(), hasLength(2));
    expect(reads().last, reads().first);
    await finish(tester);
  });

  testWidgets('a resume with no detail open reads no detail', (tester) async {
    await openDetail(tester, ['ev-1']);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: Consumer(builder: (context, ref, _) {
        ref.watch(appWideRefreshProvider);
        return const SizedBox();
      }),
    ));
    await settle(tester);

    await returnToForeground(tester);
    await settle(tester);

    expect(reads(), hasLength(1), reason: 'a closed detail must stay closed');
    await finish(tester);
  });
}
