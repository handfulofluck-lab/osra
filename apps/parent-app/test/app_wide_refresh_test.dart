import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/client.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/push/notification_tap.dart';

/// Issue #1056, the wiring rows. `AlertsBadgeRefresh` is tested on its own in `alerts_badge_refresh_test.dart`;
/// these make sure the app connects it — the signal reaches the provider, and the count the bell watches is
/// re-read. Mutant: leave `appWideRefreshProvider` refreshing `socialEventsProvider` only, which is exactly the
/// state the issue reports, and both rows fail.
void main() {
  ProviderContainer containerCounting(void Function() onRead) => ProviderContainer(
        overrides: [
          unacknowledgedAlertsProvider.overrideWith((ref) async {
            onRead();
            return const UnacknowledgedAlertsSummary(total: 1, items: []);
          }),
        ],
      );

  Future<void> mount(WidgetTester tester, ProviderContainer container) async {
    final badge = container.read(appWideRefreshProvider);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: BadgePollLifecycle(badge: badge, child: const SizedBox()),
      ),
    );
    await tester.pump();
  }

  testWidgets('a resume re-reads the unacknowledged count the bell watches', (tester) async {
    var reads = 0;
    final container = containerCounting(() => reads++);
    final sub = container.listen(alertsBadgeCountProvider, (_, __) {});
    await mount(tester, container);
    expect(reads, 1, reason: 'the count is read once when the screen starts watching');

    // A real lifecycle change, through the same binding the observer listens to.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    final readsWhilePaused = reads;

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(reads, greaterThan(readsWhilePaused),
        reason: 'resume must re-read the count, not only social events');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    sub.close();
    container.dispose();
  });

  testWidgets('a page mounted while the app is already foregrounded starts the poll (cold start)',
      (tester) async {
    // Codex, #1056 review: `AppLifecycleListener` only fires on a transition, so a page created while Flutter
    // is already `resumed` used to start no poll at all — a quiet socket then meant one read forever.
    // Mutant: start the poll only on a resume transition; this row then sees one read at 121 s instead of two.
    var reads = 0;
    final container = containerCounting(() => reads++);
    final sub = container.listen(alertsBadgeCountProvider, (_, __) {});
    await mount(tester, container);
    expect(reads, 1, reason: 'the badge reads once when the screen starts watching');
    expect(reads, 1, reason: 'mounting must not add an immediate read of its own');

    await tester.pump(const Duration(seconds: 121));
    expect(reads, 2, reason: 'the fallback poll must be running for a cold start too');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    sub.close();
    container.dispose();
  });

  testWidgets('leaving the tree stops the poll, so no timer outlives the page', (tester) async {
    var reads = 0;
    final container = containerCounting(() => reads++);
    final sub = container.listen(alertsBadgeCountProvider, (_, __) {});
    await mount(tester, container);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    final readsAfterUnmount = reads;
    await tester.pump(const Duration(minutes: 5));
    expect(reads, readsAfterUnmount, reason: 'mutant: a provider-owned timer keeps polling after the page is gone');

    sub.close();
    container.dispose();
  });

  // #1801: appWideRefreshProvider used to invalidate only unacknowledgedAlertsProvider
  // and socialEventsProvider, leaving per-child `alertsProvider` stale across push wakes,
  // notification taps, and foreground resumes.
  // Mutant: omitting `ref.invalidate(alertsProvider)` from `AlertsBadgeRefresh.refresh`
  // or `notificationTapController` leaves `childAlertReads == 1`.
  testWidgets(
    'push wake, notification tap, and foreground resume invalidate per-child alertsProvider (#1801)',
    (tester) async {
      addTearDown(notificationTapController.consumePendingDestination);
      var childAlertReads = 0;
      const childFilter = AlertFilter(childId: 'child-1');
      final container = ProviderContainer(
        overrides: [
          unacknowledgedAlertsProvider.overrideWith((ref) async {
            return const UnacknowledgedAlertsSummary(total: 1, items: []);
          }),
          alertsProvider.overrideWith((ref, filter) async {
            if (filter == childFilter) childAlertReads++;
            return const AlertsPage(items: [], total: 0, page: 1);
          }),
        ],
      );
      final sub = container.listen(alertsProvider(childFilter), (_, __) {});
      await mount(tester, container);
      expect(childAlertReads, 1, reason: 'initial watch fetches once');

      final badge = container.read(appWideRefreshProvider);
      badge.onPush();
      await tester.pump(const Duration(milliseconds: 10));
      expect(
        childAlertReads,
        2,
        reason: 'mutant: omitting alertsProvider from badge refresh leaves child alerts stale on push wake',
      );

      notificationTapController.recordAlertsFeedTap();
      await tester.pump(const Duration(milliseconds: 10));
      expect(
        childAlertReads,
        3,
        reason: 'mutant: omitting alertsProvider from notification tap leaves child alerts stale on tap',
      );

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 10));
      expect(
        childAlertReads,
        greaterThanOrEqualTo(4),
        reason: 'mutant: omitting alertsProvider from resume leaves child alerts stale after overnight backgrounding',
      );

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      sub.close();
      container.dispose();
    },
  );

  // #1056 replaced main's `_appRefreshProvider` with `appWideRefreshProvider`, and that provider's iOS-resume
  // catch-up (locations + realtime channel) moved into it. These rows keep the merge from silently dropping it:
  // the two overridden providers count their own runs, so nothing here opens a socket or a request.
  group('iOS resume catch-up folded in from _appRefreshProvider', () {
    late int locationRuns;
    late int wsRuns;

    ProviderContainer catchUpContainer({required bool signedIn}) {
      locationRuns = 0;
      wsRuns = 0;
      return ProviderContainer(
        overrides: [
          unacknowledgedAlertsProvider.overrideWith((ref) async {
            return const UnacknowledgedAlertsSummary(total: 1, items: []);
          }),
          locationProvider.overrideWith((ref, childId) async {
            locationRuns++;
            return null;
          }),
          wsProvider.overrideWith((ref) async {
            wsRuns++;
            return null;
          }),
          // Always overridden: the real provider's body calls `bootstrap()`, which would try the network.
          authProvider.overrideWith((ref) => _TestAuthNotifier(signedIn: signedIn)),
        ],
      );
    }

    /// Brings the app back to the foreground the way a real lifecycle change does, and hands the test back
    /// with everything of its own unmounted so no poll timer outlives the row.
    Future<void> resume(WidgetTester tester, ProviderContainer container) async {
      final badge = container.read(appWideRefreshProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: BadgePollLifecycle(badge: badge, child: const SizedBox()),
        ),
      );
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
    }

    Future<void> tearDownContainer(WidgetTester tester, ProviderContainer container,
        List<ProviderSubscription<dynamic>> subs) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      for (final sub in subs) {
        sub.close();
      }
      container.dispose();
    }

    testWidgets('an authenticated iOS resume re-reads locations and reopens the channel', (tester) async {
      final container = catchUpContainer(signedIn: true);
      final subs = [
        container.listen(wsProvider, (_, __) {}),
        container.listen(locationProvider('child-1'), (_, __) {}),
      ];
      container.read(wsRetryCountProvider.notifier).state = 3;
      await tester.pump();
      expect(locationRuns, 1, reason: 'the listened family instance runs once up front');
      expect(wsRuns, 1, reason: 'the listened channel runs once up front');

      await resume(tester, container);

      expect(locationRuns, 2, reason: 'mutant: dropping the catch-up leaves the map on a stale fix');
      expect(wsRuns, 2, reason: 'mutant: dropping the catch-up leaves a socket that died in the background');
      expect(container.read(wsRetryCountProvider), 0,
          reason: 'mutant: a non-zero retry count makes the reopened channel wait out its backoff');
      await tearDownContainer(tester, container, subs);
    }, variant: TargetPlatformVariant({TargetPlatform.iOS}));

    testWidgets('a signed-out iOS resume leaves locations and the channel alone', (tester) async {
      final container = catchUpContainer(signedIn: false);
      final subs = [
        container.listen(wsProvider, (_, __) {}),
        container.listen(locationProvider('child-1'), (_, __) {}),
      ];
      await tester.pump();

      await resume(tester, container);

      expect(locationRuns, 1, reason: 'mutant: dropping the auth guard re-reads a family that is not signed in');
      expect(wsRuns, 1, reason: 'mutant: dropping the auth guard opens a channel with no session');
      await tearDownContainer(tester, container, subs);
    }, variant: TargetPlatformVariant({TargetPlatform.iOS}));

    testWidgets('an Android resume leaves locations and the channel alone', (tester) async {
      final container = catchUpContainer(signedIn: true);
      final subs = [
        container.listen(wsProvider, (_, __) {}),
        container.listen(locationProvider('child-1'), (_, __) {}),
      ];
      await tester.pump();

      await resume(tester, container);

      expect(locationRuns, 1, reason: 'mutant: dropping the platform guard makes Android pay for an iOS fix');
      expect(wsRuns, 1, reason: 'mutant: dropping the platform guard reopens Android\'s channel on every resume');
      await tearDownContainer(tester, container, subs);
    }, variant: TargetPlatformVariant({TargetPlatform.android}));

    // #1801: after overnight Android sleep, wsProvider exhausts its 10 reconnect retries
    // (`wsRetryCountProvider == 10`) and stays permanently dark unless resume resets it.
    // Mutant: gating wsProvider recovery strictly to iOS leaves wsRuns == 1 and retries == 10.
    testWidgets(
      'an Android resume reopens the realtime channel when reconnect retries were exhausted (#1801)',
      (tester) async {
        final container = catchUpContainer(signedIn: true);
        final subs = [
          container.listen(wsProvider, (_, __) {}),
          container.listen(locationProvider('child-1'), (_, __) {}),
        ];
        container.read(wsRetryCountProvider.notifier).state = 10;
        await tester.pump();

        await resume(tester, container);

        expect(locationRuns, 1, reason: 'Android resume still leaves locations untouched');
        expect(
          wsRuns,
          2,
          reason: 'mutant: Android resume must revive a channel whose reconnect loop gave up overnight',
        );
        expect(
          container.read(wsRetryCountProvider),
          0,
          reason: 'mutant: leaving retry count at 10 prevents future reconnects',
        );
        await tearDownContainer(tester, container, subs);
      },
      variant: TargetPlatformVariant({TargetPlatform.android}),
    );
  });
}

class _TestAuthNotifier extends AuthNotifier {
  _TestAuthNotifier({required bool signedIn}) : super(ApiClient()) {
    state = AuthState(isAuthenticated: signedIn);
  }
}
