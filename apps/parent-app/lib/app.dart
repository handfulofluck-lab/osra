import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'features/auth/no_connection_screen.dart';
import 'features/auth/verify_email_screen.dart';
import 'features/auth/login_screen.dart';
import 'features/dashboard/dashboard_screen.dart';
import 'features/children/child_detail_screen.dart';
import 'features/children/command_history_screen.dart';
import 'features/children/consent_screen.dart';
import 'features/children/remove_child_screen.dart';
import 'api/models.dart';
import 'features/alerts/alert_detail_screen.dart';
import 'features/alerts/alerts_p14_screen.dart';
import 'features/auth/mfa_reset_approval_screen.dart';
import 'features/family/family_screen.dart';
import 'features/map/family_map_screen.dart';
import 'features/auth/create_account_screen.dart';
import 'features/onboarding/setup_child_screen.dart';
import 'features/onboarding/setup_done_screen.dart';
import 'features/onboarding/setup_monitoring_screen.dart';
import 'features/onboarding/setup_pair_screen.dart';
import 'features/onboarding/setup_routine_screen.dart';
import 'features/onboarding/startup_screen.dart';
import 'features/onboarding/welcome_screen.dart';
import 'features/pairing/pair_qr_screen.dart';
import 'features/reports/reports_screen.dart';
import 'features/reports/usage_history_screen.dart';
import 'features/rules/rules_editor_screen.dart';
import 'features/rules/rules_overview_list.dart' show RulesSection;
import 'features/rules/web_filter_p12_screen.dart' show WebFilterP12Route;
import 'features/settings/ai_learning_screen.dart';
import 'features/settings/about_screen.dart';
import 'features/rules/screen_time_screen.dart';
import 'features/settings/appearance_screen.dart';
import 'features/plan/family_plan.dart';
import 'features/plan/plan_screen.dart';
import 'features/settings/settings_screen.dart';
import 'features/settings/digest_prefs_screen.dart';
import 'features/settings/notification_levels_screen.dart';
import 'features/settings/privacy_screen.dart';
import 'features/settings/delete_account_screen.dart';
import 'features/settings/change_password_screen.dart';
import 'features/settings/mfa_settings_screen.dart';
import 'features/settings/permissions_screen.dart';
import 'features/social/social_screen.dart';
import 'features/content/search_safety_screen.dart';
import 'l10n/l10n.dart';
import 'app_messenger.dart';
import 'l10n/app_copy.dart';
import 'core/alerts_badge_refresh.dart';
import 'providers/auth_provider.dart';
import 'providers/family_provider.dart';
import 'providers/locale_provider.dart';
import 'providers/onboarding_provider.dart';
import 'providers/social_provider.dart';
import 'providers/theme_provider.dart';
import 'push/foreground_push.dart';
import 'push/notification_permission_service.dart';
import 'push/notification_tap.dart';
import 'theme/app_theme.dart';
import 'core/phone_clock.dart';
import 'widgets/fitting_text.dart';

const _setupRoutes = {'/no-connection', '/verify-email', '/welcome', '/sign-in', '/create-account', '/setup/child', '/setup/routine', '/setup/pair', '/setup/monitoring', '/setup/done'};

bool _isSetupRoute(String location) => _setupRoutes.contains(location);

/// A page about one child. The router reuses a page when only the id in the address changes, and a page that keeps
/// its state would then show, or save, the previous child's edits under the new one. The key gives every child a
/// page of their own.
GoRoute _childRoute(String path, Widget Function(GoRouterState state, String childId) build) => GoRoute(
      path: path,
      builder: (_, state) {
        final childId = state.pathParameters['id']!;
        return KeyedSubtree(key: ValueKey('childRoute-$childId'), child: build(state, childId));
      },
    );

final List<RouteBase> appRoutes = [
  GoRoute(path: '/starting', builder: (_, __) => const StartupScreen()),
  // osra#2243: a saved sign-in that could not be used yet, e.g. the app was opened without internet.
  GoRoute(path: '/no-connection', builder: (_, __) => const NoConnectionScreen()),
  // #1305 item 12: a new parent confirms their email before anything else (ADR-0051).
  GoRoute(path: '/verify-email', builder: (_, __) => const VerifyEmailScreen()),
  GoRoute(path: '/welcome', builder: (_, __) => const WelcomeScreen()),
  GoRoute(path: '/sign-in', builder: (_, __) => const LoginScreen(onboarding: true)),
  GoRoute(path: '/create-account', builder: (_, __) => const CreateAccountScreen(onboarding: true)),
  GoRoute(path: '/setup/child', builder: (_, __) => const SetupChildScreen()),
  GoRoute(path: '/setup/routine', builder: (_, __) => const SetupRoutineScreen()),
  GoRoute(path: '/setup/pair', builder: (_, __) => const SetupPairScreen()),
  // Play decision 14 A: the parent picks the monitored apps here, between pairing and the hand-over, so the
  // first thing the family sees is a choice they made rather than a default.
  GoRoute(
    path: '/setup/monitoring',
    builder: (_, s) => SetupMonitoringScreen(childId: s.uri.queryParameters['childId']),
  ),
  GoRoute(path: '/setup/done', builder: (_, __) => const SetupDoneScreen()),
  GoRoute(path: '/login', builder: (_, __) => const LoginScreen()),
  GoRoute(
    path: '/',
    builder: (_, __) => const DashboardScreen(),
    routes: [
      GoRoute(
        path: 'alerts',
        builder: (_, s) => AlertsRouteEntry(initialChildId: s.uri.queryParameters['childId']),
        routes: [
          GoRoute(
            path: ':id',
            builder: (_, s) => AlertDetailScreen(
              alertId: s.pathParameters['id']!,
              initialAlert: s.extra is Alert ? s.extra as Alert : null,
            ),
          ),
        ],
      ),
    ],
  ),
  _childRoute(
    '/child/:id',
    (s, childId) => ChildDetailScreen(
      childId: childId,
      initialTab: s.uri.queryParameters['tab'] == 'location' ? ChildDetailScreen.locationTab : 0,
    ),
  ),
  // #1290: every dashboard entry to pairing passes the routine gate (home banner, dashboard, child page).
  _childRoute(
    '/child/:id/pair',
    (s, childId) => RoutineBeforePairing(
      childId: childId,
      child: PairingQrScreen(childId: childId),
    ),
  ),
  _childRoute('/child/:id/commands', (s, childId) => CommandHistoryScreen(childId: childId)),
  _childRoute('/child/:id/consent', (s, childId) => ConsentScreen(childId: childId)),
  _childRoute(
    '/child/:id/consent/revoke',
    (s, childId) => ConsentRevokeScreen(
      childId: childId,
      childName: s.extra is String ? s.extra as String : null,
    ),
  ),
  _childRoute(
    '/child/:id/remove',
    (s, childId) => RemoveChildScreen(
      childId: childId,
      initialChildName: s.extra is String ? s.extra as String : null,
    ),
  ),
  _childRoute('/child/:id/reports', (s, childId) => ReportsScreen(childId: childId)),
  _childRoute('/child/:id/history', (s, childId) => UsageHistoryScreen(childId: childId)),
  _childRoute('/child/:id/screen-time', (s, childId) => ScreenTimeScreen(childId: childId)),
  _childRoute(
    '/child/:id/rules',
    (s, childId) => RulesEditorScreen(
      childId: childId,
      initialSection: s.uri.queryParameters['tab'] == 'apps' ? RulesSection.apps : null,
    ),
  ),
  _childRoute(
    '/child/:id/social',
    (s, childId) => SocialScreen(
      childId: childId,
      concernId: s.uri.queryParameters['concernId'],
    ),
  ),
  _childRoute('/child/:id/searches', (s, childId) => SearchSafetyScreen(childId: childId)),
  // P-22 (#1179): the grouped Settings list, behind `OSRA_UX_P22`.
  GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
  // Settings and Home hide the way here while the plan is off. A link must not get past that.
  GoRoute(
    path: '/settings/plan',
    redirect: (context, _) =>
        ProviderScope.containerOf(context, listen: false).read(planEnabledProvider) ? null : '/settings',
    builder: (_, __) => const PlanScreen(),
  ),
  GoRoute(path: '/settings/about', builder: (_, __) => const AboutScreen()),

  // #1229 P-12: one entry point for the web filter. The switch decides between the
  // P-12 screen and the legacy web-filter tab, so a link never dead-ends.
  _childRoute(
    '/child/:id/web-filter',
    (s, childId) => WebFilterP12Route(childId: childId),
  ),
  GoRoute(path: '/settings/digests', builder: (_, __) => const DigestPrefsScreen()),
  GoRoute(path: '/settings/notifications', builder: (_, __) => const NotificationLevelsScreen()),
  GoRoute(path: '/settings/appearance', builder: (_, __) => const AppearanceScreen()),
  GoRoute(path: '/settings/mfa', builder: (_, __) => const MfaSettingsScreen()),
  // #716: change the password while signed in.
  GoRoute(path: '/settings/password', builder: (_, __) => const ChangePasswordScreen()),
  // M4 (#1305): device permission/capability list moved off the device card to Settings > Permissions.
  GoRoute(path: '/settings/permissions', builder: (_, __) => const PermissionsScreen()),
  // P-23: what is kept, where, and the privacy actions (UX final decisions, 25 Nov).
  GoRoute(path: '/settings/privacy', builder: (_, __) => const PrivacyScreen()),
  // #1373: the optional consent to AI model learning (Approval 2), with the signed words.
  GoRoute(
    path: aiLearningRoute,
    builder: (_, s) => AiLearningScreen(fromSetup: s.uri.queryParameters['from'] == 'setup'),
  ),
  // #442 PR 2: Play requires account deletion to be reachable in the app.
  GoRoute(path: '/settings/delete-account', builder: (_, __) => const DeleteAccountScreen()),
  // ADR-0031 step 3b: the co-parent's approval prompt. The dashboard and the
  // MFA settings screen open it from `GET /mfa/reset/pending`, with the id
  // and the requester's name; this deep link remains for a notification
  // (decision 4's templates are still unbuilt). It carries the id only — the
  // name, role and state are read from `/pending` by id, never trusted from
  // the URL (review of #314).
  GoRoute(
    path: '/mfa/reset/approve',
    builder: (_, s) => MfaResetApprovalLink(requestId: s.uri.queryParameters['requestId'] ?? ''),
  ),
  GoRoute(path: '/map', builder: (_, __) => const FamilyMapScreen()),
  GoRoute(path: '/family', builder: (_, __) => const FamilyScreen()),
];

/// osra#2355: a family that already has a connected device is not led through the first setup, on a new phone, for a
/// second parent or after a bad start. Decided once per start or sign-in, from the server's answer, before the
/// router steers.
void _finishSetupOfConnectedFamily(Ref ref) {
  var due = false;
  void settle() {
    if (!due || !ref.read(onboardingProvider).loaded) return;
    due = false;
    unawaited(ref.read(onboardingProvider.notifier).familyAlreadyConnected());
  }

  ref.listen(authProvider.select((auth) => auth.familyHadDevice), (_, hadDevice) {
    due = hadDevice;
    settle();
  });
  ref.listen(onboardingProvider.select((onboarding) => onboarding.loaded), (_, __) => settle());
}

final routerProvider = Provider<GoRouter>((ref) {
  _finishSetupOfConnectedFamily(ref);
  final router = GoRouter(
  initialLocation: '/starting',
  // #1714: an Undo snackbar leaves the screen with the page it belongs to.
  observers: [UndoSnackBarRouteObserver()],
  refreshListenable: Listenable.merge([
    authRouterListenable,
    onboardingRouterListenable,
    notificationTapController,
  ]),
  redirect: (context, state) {
    final container = ProviderScope.containerOf(context);
    final auth = container.read(authProvider);
    final onboarding = container.read(onboardingProvider);
    final location = state.matchedLocation;
    final setupRoute = _isSetupRoute(location);

    // Both persisted reads are asynchronous. Hold the neutral frame until they
    // answer, so a fresh install never flashes Login and a resumed wizard never
    // flashes the wrong step.
    if (!onboarding.loaded || auth.restoring) {
      return location == '/starting' ? null : '/starting';
    }

    // osra#2243: the parent is still signed in on this phone, so the sign-in page would be wrong.
    if (auth.waiting != null) {
      return location == '/no-connection' ? null : '/no-connection';
    }

    // #1305 item 12 (ADR-0051): until the server says the address is confirmed, a new account sees only the
    // confirm step. The server holds back child data and pairing anyway; this keeps the app from showing an
    // empty family. An older server sends neither flag, so this never fires against it.
    // #1373 (ADR-0100 rule 9): an active AI model learning yes stays withdrawable before email confirmation
    // (AiLearningScreen itself withholds any new yes while unconfirmed).
    if (auth.isAuthenticated && (auth.parent?.needsEmailVerification ?? false)) {
      return location == '/verify-email' || location == aiLearningRoute ? null : '/verify-email';
    }

    if (onboarding.complete) {
      // A completed setup never shows the wizard again, even if the flag and
      // a stale step were both written by an older build.
      if (setupRoute || location == '/starting') {
        if (!auth.isAuthenticated) return '/login';
        return resolveNotificationAlertRedirect(
              authenticated: true,
              onboardingComplete: true,
              onboardingStep: onboarding.step,
              controller: notificationTapController,
            ) ??
            '/';
      }
      if (!auth.isAuthenticated && location != '/login') return '/login';
      if (auth.isAuthenticated && location == '/login') {
        return resolveNotificationAlertRedirect(
              authenticated: true,
              onboardingComplete: true,
              onboardingStep: onboarding.step,
              controller: notificationTapController,
            ) ??
            '/';
      }
      if (auth.isAuthenticated) {
        final tapTarget = resolveNotificationAlertRedirect(
          authenticated: true,
          onboardingComplete: true,
          onboardingStep: onboarding.step,
          controller: notificationTapController,
        );
        if (tapTarget != null && tapTarget != location) return tapTarget;
      }
      return null;
    }

    if (!auth.isAuthenticated) {
      // Sign-in cannot be skipped: every unauthenticated location resolves to
      // either Welcome (fresh) or the account step (a resume that lost its
      // session).
      // Welcome opens those two pages on top of itself, so the location stays '/welcome' while one of them
      // is open. Moving on from here would replace the open page, with everything typed into it.
      if (location == '/welcome' || location == '/sign-in' || location == '/create-account') return null;
      return onboarding.step == OnboardingStep.none ? '/welcome' : '/sign-in';
    }

    if (onboarding.step == OnboardingStep.none) {
      // A signed-in account that predates the wizard is not forced through it.
      if (setupRoute || location == '/login' || location == '/starting') {
        return resolveNotificationAlertRedirect(
              authenticated: true,
              onboardingComplete: false,
              onboardingStep: onboarding.step,
              controller: notificationTapController,
            ) ??
            '/';
      }
      final tapTarget = resolveNotificationAlertRedirect(
        authenticated: true,
        onboardingComplete: false,
        onboardingStep: onboarding.step,
        controller: notificationTapController,
      );
      if (tapTarget != null && tapTarget != location) return tapTarget;
      return null;
    }

    final target = switch (onboarding.step) {
      OnboardingStep.welcome || OnboardingStep.signIn || OnboardingStep.addChild => '/setup/child',
      OnboardingStep.routine => '/setup/routine',
      OnboardingStep.pair => '/setup/pair',
      OnboardingStep.monitoring => '/setup/monitoring',
      OnboardingStep.done => '/setup/done',
      OnboardingStep.none => '/',
    };
    // While the flow is in progress, every route belongs to the wizard: a
    // half-set-up account must not be left on the dashboard.
    if (location == target) return null;
    if (target == '/setup/monitoring' && onboarding.childId != null && onboarding.childId!.isNotEmpty) {
      return '/setup/monitoring?childId=${Uri.encodeQueryComponent(onboarding.childId!)}';
    }
    return target;
  },
  routes: appRoutes,
  );
  ref.onDispose(router.dispose);
  return router;
});

/// Refresh cached concerns and the bell count after app-wide signals that may lack a child ID.
///
/// #1056: the count used to refresh only on a realtime `alert` frame, so a push that woke the app, or the app
/// coming back to the foreground after a frame the socket missed, left the badge stale until the feed was
/// opened. Both signals already reached this provider; they refreshed social events only.
///
/// The provider owns the refresh actions; [BadgePollLifecycle] owns *when* the fallback poll runs, because a
/// timer tied to a provider outlives the widget tree — in a test that leaves a pending timer, and in production
/// it would keep polling with nothing on screen.
final appWideRefreshProvider = Provider<AlertsBadgeRefresh>((ref) {
  // #1136: an open alert detail reads its own concern providers, not the list's. These signals carry no
  // child ID, so every open detail re-reads its own events; a closed one is autoDispose and reads nothing.
  void refreshSocial() {
    ref.invalidate(socialEventsProvider);
    ref.invalidate(socialConcernProvider);
    ref.invalidate(socialConcernGroupProvider);
  }

  void refreshOnNotificationTap() {
    refreshSocial();
    ref.invalidate(alertsProvider);
  }

  final badge = AlertsBadgeRefresh(
    refresh: () {
      // `alertsBadgeCountProvider` watches this one, so the dashboard's badge
      // follows without watching the count itself. #1801: also invalidate
      // `alertsProvider` (all cached filters, including per-child tabs) so
      // push wakes, foreground resumes, and the fallback poll never leave
      // Child -> Alerts pinned on an hours-old snapshot.
      ref.invalidate(unacknowledgedAlertsProvider);
      ref.invalidate(unacknowledgedCountProvider);
      ref.invalidate(alertsProvider);
    },
  );

  void onWake() {
    refreshSocial();
    badge.onPush();
  }

  // Social concerns keep their own resume listener: the badge's poll is started by the widget below, and the
  // two signals answer different caches. On resume we also catch up on locations and reopen the realtime
  // channel (iOS always, others when it is down) — main's `_appRefreshProvider` did that; #1056 replaced that provider with this one, so its
  // behaviour lives here.
  final lifecycle = AppLifecycleListener(
    onResume: () {
      refreshSocial();
      if (ref.read(authProvider).isAuthenticated) {
        unawaited(ref.read(apiClientProvider).renewSessionIfOld());
      }
      // #1867: iOS drops the channel in the background without telling us, so it is always reopened there.
      // Elsewhere only when it is known to be down, so a quick look at another app opens nothing new.
      final reopen = defaultTargetPlatform == TargetPlatform.iOS || ref.read(wsRetryCountProvider) != 0;
      if (reopen && ref.read(authProvider).isAuthenticated) {
        ref.invalidate(locationProvider);
        ref.read(wsRetryCountProvider.notifier).state = 0;
        ref.invalidate(wsProvider);
      }
    },
  );
  foregroundAlertWakes.addListener(onWake);
  notificationTapController.addListener(refreshOnNotificationTap);
  ref.onDispose(() {
    lifecycle.dispose();
    badge.dispose();
    foregroundAlertWakes.removeListener(onWake);
    notificationTapController.removeListener(refreshOnNotificationTap);
  });
  return badge;
});

/// Starts and stops the badge's fallback poll with the widget tree (#1056 review, Codex).
///
/// `AppLifecycleListener` only fires on a **transition**, so a page mounted while the app is already
/// foregrounded — the ordinary cold start — used to start no poll at all: a quiet socket then meant one read
/// forever. This widget starts the poll on mount when the app is already resumed (without an extra immediate
/// read), reads on a resume transition, and stops on pause or when it leaves the tree.
class BadgePollLifecycle extends StatefulWidget {
  const BadgePollLifecycle({super.key, required this.badge, required this.child});

  final AlertsBadgeRefresh badge;
  final Widget child;

  @override
  State<BadgePollLifecycle> createState() => _BadgePollLifecycleState();
}

class _BadgePollLifecycleState extends State<BadgePollLifecycle> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) widget.badge.startPolling();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.badge.onResume();
    } else if (state == AppLifecycleState.paused) {
      widget.badge.onPause();
    }
  }

  @override
  void dispose() {
    widget.badge.onPause();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class FamilyShieldApp extends ConsumerWidget {
  const FamilyShieldApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final badge = ref.watch(appWideRefreshProvider);
    final router = ref.watch(routerProvider);
    ref.watch(notificationLifecycleSyncProvider);
    final mode = ref.watch(themeModeProvider);
    final locale = ref.watch(localeProvider);
    return BadgePollLifecycle(
      badge: badge,
      child: MaterialApp.router(
      title: 'OSRA',
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      // ThemeMode.system follows MediaQuery.platformBrightness; Settings can
      // pin light or dark (persisted in shared_preferences).
      themeMode: mode,
      // A null locale follows the device; Appearance can pin English or
      // Arabic (persisted under the `app_locale` key).
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      scaffoldMessengerKey: appMessengerKey,
      routerConfig: router,
      // #742: the mutation gate runs inside a dio interceptor with no BuildContext; keep the current
      // locale's copy where it can read it. Set from exactly one place, so it always matches the screen.
      builder: (context, child) {
        AppCopy.set(AppLocalizations.of(context));
        return RememberPhoneClock(child: LargeTextTheme(child: child ?? const SizedBox.shrink()));
      },
      ),
    );
  }
}
