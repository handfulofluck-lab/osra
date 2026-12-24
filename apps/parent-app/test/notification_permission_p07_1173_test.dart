import 'dart:async';

import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/push/notification_permission_service.dart';
import 'package:familyshield_parent/push/push_registration.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';

const _sameAccountRestore = <String, Object>{
  'server_url': 'http://testserver',
  'parent_last_session_identity_v1': 'http://testserver|par-1|fam-1',
};

class _FakePlatform extends NotificationPermissionPlatform {
  _FakePlatform({this.enabled = false, this.requestResult = true});

  bool? enabled;
  bool? requestResult;
  int requestCalls = 0;
  int openSettingsCalls = 0;
  final StreamController<String> refreshController =
      StreamController<String>.broadcast();

  @override
  Future<bool?> areNotificationsEnabled() async => enabled;

  @override
  Future<bool?> requestPermission() async {
    requestCalls += 1;
    if (requestResult != null) {
      enabled = requestResult;
    }
    return requestResult;
  }

  @override
  Future<bool> openNotificationSettings() async {
    openSettingsCalls += 1;
    return true;
  }

  @override
  Stream<String> get onTokenRefresh => refreshController.stream;

  Future<void> dispose() => refreshController.close();
}

class _FakeSource implements PushTokenSource {
  PushPermission permission = PushPermission.granted;
  String? currentToken = 'fcm-token-parent-p07-1173';

  @override
  Future<PushPermission> requestPermission() async => permission;

  @override
  Future<String?> token() async => currentToken;
}

Future<void> _settle([int ticks = 12]) async {
  for (var i = 0; i < ticks; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Map<String, FakeRoute> _routes({bool emailVerified = true}) => {
      ...standardRoutes(),
      'GET /v1/family/me': (_) {
        final fam = familyMeTwoChildren();
        if (!emailVerified) {
          (fam['parent'] as Map<String, dynamic>)['emailVerified'] = false;
        }
        return fam;
      },
      'POST /v1/auth/login': (_) => {
            'token': 'jwt-token',
            'refreshToken': 'rt-token',
          },
      'POST /v1/me/push-token': (req) => {
            'id': 'push-row-1',
            'platform': req.body['platform'] ?? 'android',
            'registeredAt': '2026-12-03T01:00:00Z',
          },
      'DELETE /v1/me/push-token': (_) => const {'removed': 1},
    };

Widget _buildP07App({
  required FakeApiClient api,
  required _FakePlatform platform,
  required _FakeSource source,
  Locale locale = const Locale('en'),
  ThemeMode themeMode = ThemeMode.light,
}) {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        builder: (_, __) => Consumer(
          builder: (context, ref, _) {
            ref.watch(notificationLifecycleSyncProvider);
            return const DashboardScreen();
          },
        ),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      apiClientProvider.overrideWithValue(api),
      p07HomeEnabledProvider.overrideWithValue(true),
      notificationPermissionPlatformProvider.overrideWithValue(platform),
      pushTokenSourceProvider.overrideWithValue(source),
    ],
    child: MaterialApp.router(
      locale: locale,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      routerConfig: router,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final cfg in [
    (locale: const Locale('en'), size: const Size(390, 844), scale: 1.0),
    (locale: const Locale('ar'), size: const Size(320, 568), scale: 2.0),
  ]) {
    testWidgets(
      '#1173 P-07 Home renders AlertsOffBanner when notifications are off, opens Settings, and clears on resume (${cfg.locale.languageCode})',
      (tester) async {
        tester.view.physicalSize = cfg.size;
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = cfg.scale;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });

        FlutterSecureStorage.setMockInitialValues({'jwt': 'jwt-token'});
        SharedPreferences.setMockInitialValues({..._sameAccountRestore, kOnboardingCompleteKey: true});
        final api = FakeApiClient(_routes());
        final platform = _FakePlatform(enabled: false, requestResult: false);
        final source = _FakeSource();
        addTearDown(platform.dispose);

        await tester.pumpWidget(_buildP07App(
          api: api,
          platform: platform,
          source: source,
          locale: cfg.locale,
        ));
        await _flush(tester);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('p07HomeList')), findsOneWidget);
        expect(find.byKey(const ValueKey('alertsOffBanner')), findsOneWidget);
        if (cfg.locale.languageCode == 'ar') {
          expect(find.text('التنبيهات متوقفة، فلن يصلك أي تنبيه عاجل.'), findsOneWidget);
          expect(find.text('تفعيل التنبيهات'), findsOneWidget);
        } else {
          expect(find.text("Alerts are off. You won't hear about urgent messages."), findsOneWidget);
          expect(find.text('Turn on alerts'), findsOneWidget);
        }

        final turnOnBtn = find.byKey(const ValueKey('alertsOffTurnOnButton'));
        await tester.ensureVisible(turnOnBtn);
        await tester.pumpAndSettle();
        await tester.tap(turnOnBtn);
        await tester.pump();
        expect(platform.openSettingsCalls, 1);

        // Parent enables notifications in OS Settings and resumes.
        platform.enabled = true;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _flush(tester);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('alertsOffBanner')), findsNothing);
        expect(api.calls('POST', '/v1/me/push-token'), hasLength(1));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    '#1173 P-07 Home shows AlertsOffBanner when OS notifications are on but push token is unavailable or noToken',
    (tester) async {
      for (final (perm, tok) in [
        (PushPermission.unavailable, null),
        (PushPermission.granted, null),
      ]) {
        FlutterSecureStorage.setMockInitialValues({'jwt': 'jwt-token'});
        SharedPreferences.setMockInitialValues({..._sameAccountRestore, kOnboardingCompleteKey: true});
        final api = FakeApiClient(_routes());
        final platform = _FakePlatform(enabled: true, requestResult: true);
        final source = _FakeSource()
          ..permission = perm
          ..currentToken = tok;
        addTearDown(platform.dispose);

        await tester.pumpWidget(_buildP07App(
          api: api,
          platform: platform,
          source: source,
        ));
        await _flush(tester);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('alertsOffBanner')),
          findsOneWidget,
          reason: 'Expected banner when OS enabled=true and perm=$perm token=$tok',
        );
        expect(api.calls('POST', '/v1/me/push-token'), isEmpty);
      }
    },
  );

  testWidgets(
    '#1173 P-07 Home shows AlertsOffBanner when OS permission read is unknown (null) and push is unavailable or noToken on Android',
    (tester) async {
      for (final (perm, tok) in [
        (PushPermission.unavailable, null),
        (PushPermission.granted, null),
      ]) {
        FlutterSecureStorage.setMockInitialValues({'jwt': 'jwt-token'});
        SharedPreferences.setMockInitialValues({
          ..._sameAccountRestore,
          kOnboardingCompleteKey: true,
          kPushPermissionPromptedKey: true,
        });
        final api = FakeApiClient(_routes());
        final platform = _FakePlatform(enabled: null, requestResult: null);
        final source = _FakeSource()
          ..permission = perm
          ..currentToken = tok;
        addTearDown(platform.dispose);

        await tester.pumpWidget(_buildP07App(
          api: api,
          platform: platform,
          source: source,
        ));
        await _flush(tester);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('alertsOffBanner')),
          findsOneWidget,
          reason: 'Expected banner on Android when OS enabled=null and perm=$perm token=$tok',
        );
        expect(api.calls('POST', '/v1/me/push-token'), isEmpty);
      }
    },
  );

  testWidgets(
    '#1173 P-07 Home keeps AlertsOffBanner hidden on unsupported desktop surfaces when OS permission is unknown and push is unavailable or noToken',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        for (final (perm, tok) in [
          (PushPermission.unavailable, null),
          (PushPermission.granted, null),
        ]) {
          FlutterSecureStorage.setMockInitialValues({'jwt': 'jwt-token'});
          SharedPreferences.setMockInitialValues({
            ..._sameAccountRestore,
            kOnboardingCompleteKey: true,
            kPushPermissionPromptedKey: true,
          });
          final api = FakeApiClient(_routes());
          final platform = _FakePlatform(enabled: null, requestResult: null);
          final source = _FakeSource()
            ..permission = perm
            ..currentToken = tok;
          addTearDown(platform.dispose);

          await tester.pumpWidget(_buildP07App(
            api: api,
            platform: platform,
            source: source,
          ));
          await _flush(tester);
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey('alertsOffBanner')),
            findsNothing,
            reason: 'Expected unsupported desktop surface to stay quiet for perm=$perm token=$tok',
          );
        }
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    '#1173 P-01 fresh-install Sign in never burns permission prompt before onboarding completes',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      // Fresh install: onboarding step is still none (as when P-01 pushes /sign-in),
      // with server URL configured so LoginScreen submits.
      SharedPreferences.setMockInitialValues({
        'server_url': 'https://api.staging.osratech.com',
      });
      final api = FakeApiClient(_routes());
      final platform = _FakePlatform(enabled: false, requestResult: true);
      final source = _FakeSource();
      addTearDown(platform.dispose);

      late ProviderContainer container;
      final router = GoRouter(
        initialLocation: '/sign-in',
        routes: [
          GoRoute(
            path: '/sign-in',
            builder: (_, __) => Consumer(
              builder: (context, ref, _) {
                ref.watch(notificationLifecycleSyncProvider);
                return const LoginScreen(
                  onboarding: true,
                  debug: false,
                  builtIn: 'https://api.staging.osratech.com',
                );
              },
            ),
          ),
          GoRoute(
            path: '/',
            builder: (_, __) => const Scaffold(body: Text('Home')),
          ),
        ],
      );

      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          notificationPermissionPlatformProvider.overrideWithValue(platform),
          pushTokenSourceProvider.overrideWithValue(source),
        ],
        child: Builder(
          builder: (context) {
            container = ProviderScope.containerOf(context);
            return MaterialApp.router(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              routerConfig: router,
            );
          },
        ),
      ));
      await _flush(tester);

      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'parent@osratech.com');
      await tester.enterText(fields.at(1), 'StrongPass1234!');
      final submitBtn = find.byType(FilledButton).first;
      await tester.ensureVisible(submitBtn);
      await tester.tap(submitBtn);
      await _flush(tester);

      // Authenticated, but still in onboarding (addChild) -> MUST NOT have prompted or burned the flag!
      expect(container.read(authProvider).isAuthenticated, isTrue);
      expect(container.read(onboardingProvider).inProgress, isTrue);
      expect(platform.requestCalls, 0);
      expect(api.calls('POST', '/v1/me/push-token'), isEmpty);

      // Once setup completes, prompt fires exactly once and registers push token.
      await container.read(onboardingProvider.notifier).completeSetup();
      await _flush(tester);

      expect(platform.requestCalls, 1);
      expect(api.calls('POST', '/v1/me/push-token'), hasLength(1));
    },
  );

  test(
    '#1173 holds permission prompt while email verification is pending, then prompts once verified',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({..._sameAccountRestore, kOnboardingCompleteKey: true});
      var verified = false;
      final api = FakeApiClient({
        ..._routes(),
        'GET /v1/family/me': (_) {
          final fam = familyMeTwoChildren();
          final p = fam['parent'] as Map<String, dynamic>;
          p['emailVerificationRequired'] = true;
          p['emailVerified'] = verified;
          return fam;
        },
      });
      final platform = _FakePlatform(enabled: false, requestResult: true);
      final source = _FakeSource();
      final container = ProviderContainer(overrides: [
        apiClientProvider.overrideWithValue(api),
        notificationPermissionPlatformProvider.overrideWithValue(platform),
        pushTokenSourceProvider.overrideWithValue(source),
      ]);
      addTearDown(() async {
        container.dispose();
        await platform.dispose();
      });

      container.read(notificationLifecycleSyncProvider);
      await container.read(authProvider.notifier).login('new@osratech.com', 'StrongPass1234!');
      await _settle();

      // Still unverified -> must NOT prompt yet.
      expect(container.read(authProvider).parent?.needsEmailVerification, isTrue);
      expect(platform.requestCalls, 0);
      expect(api.calls('POST', '/v1/me/push-token'), isEmpty);

      // Email verified -> refreshVerification() clears needsEmailVerification -> prompt fires once & registers token!
      verified = true;
      await container.read(authProvider.notifier).refreshVerification();
      await _settle(16);

      expect(container.read(authProvider).parent?.needsEmailVerification, isFalse);
      expect(platform.requestCalls, 1);
      expect(api.calls('POST', '/v1/me/push-token'), hasLength(1));
    },
  );

  test(
    '#1173 interrupted OS prompt (null result) does not burn prompted flag; next evaluation prompts once',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({..._sameAccountRestore, kOnboardingCompleteKey: true});
      final api = FakeApiClient(_routes());
      final platform = _FakePlatform(enabled: false, requestResult: null);
      final source = _FakeSource();
      final container = ProviderContainer(overrides: [
        apiClientProvider.overrideWithValue(api),
        notificationPermissionPlatformProvider.overrideWithValue(platform),
        pushTokenSourceProvider.overrideWithValue(source),
      ]);
      addTearDown(() async {
        container.dispose();
        await platform.dispose();
      });

      container.read(notificationLifecycleSyncProvider);
      await container.read(authProvider.notifier).login('qa@osratech.com', 'StrongPass1234!');
      await _settle(16);

      // First prompt returned null (interrupted): prompted flag must stay unset.
      expect(platform.requestCalls, 1);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kPushPermissionPromptedKey), isNot(true));

      // Next evaluate with real parent answer (true) succeeds and registers token.
      platform.requestResult = true;
      await container
          .read(notificationPermissionControllerProvider.notifier)
          .evaluate(readyForAlerts: true);
      await _settle(16);
      expect(platform.requestCalls, 2);
      expect(api.calls('POST', '/v1/me/push-token'), hasLength(1));
      expect(prefs.getBool(kPushPermissionPromptedKey), isTrue);
    },
  );
}
