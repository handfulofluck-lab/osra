import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/settings/permissions_screen.dart';
import 'package:familyshield_parent/features/settings/settings_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// M4 (#1305, Batch B2): move the device card's permission list (green Ready / red ✗)
/// off `ChildDetailScreen` and into `Settings > Permissions` (`/settings/permissions`).
///
/// Mutants covered:
/// - M4-1: leaving `PhoneSetupSection` inline on the device card breaks the ChildDetailScreen check.
/// - M4-2: omitting `settingsRow-permissions` or `/settings/permissions` route breaks the Settings navigation test.
/// - M4-3: dropping `PhoneSetupSection` or breaking narrow/RTL wrapping on `PermissionsScreen` breaks the matrix test.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  FakeApiClient apiWithCapabilities({bool emptyDevices = false}) {
    final now = DateTime.now().toUtc().toIso8601String();
    return FakeApiClient(standardRoutes(familyMe: {
      'family': {'id': 'fam-1', 'name': 'QA Family', 'region': 'US', 'utcOffsetMinutes': 240, 'createdAt': now},
      'parent': {
        'id': 'par-1',
        'familyId': 'fam-1',
        'email': 'qa@osratech.com',
        'displayName': 'QA Parent',
        'role': 'owner',
        'mfaEnabled': true,
      },
      'children': [
        {
          'id': 'child-1',
          'familyId': 'fam-1',
          'displayName': 'Lina',
          'birthYear': 2014,
          'screenTimeTodayMinutes': 30,
        },
      ],
      'devices': emptyDevices
          ? <Map<String, dynamic>>[]
          : [
              {
                'id': 'dev-1',
                'childId': 'child-1',
                'platform': 'android',
                'model': 'Galaxy Z Flip4',
                'osVersion': '15',
                'status': 'online',
                'batteryPct': 85,
                'lastSeen': now,
                'setup': {
                  'reportedAt': now,
                  'stale': false,
                  'features': {
                    'lock_screen': 'ready',
                    'app_blocking': 'degraded',
                    'call_sms_log': 'unavailable',
                  },
                  'missing': const ['accessibility'],
                },
              },
            ],
    }));
  }

  testWidgets('M4-1: ChildDetailScreen device card no longer embeds PhoneSetupSection', (tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(apiWithCapabilities())],
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Galaxy Z Flip4'), findsOneWidget);
    expect(find.byKey(const ValueKey('phoneSetupSection')), findsNothing,
        reason: 'M4 moved the permission list off the device card into Settings > Permissions');
  });

  testWidgets('M4-2: Settings > Permissions row opens PermissionsScreen with device capabilities', (tester) async {
    final router = GoRouter(
      initialLocation: '/settings',
      routes: [
        GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
        GoRoute(path: '/settings/permissions', builder: (_, __) => const PermissionsScreen()),
      ],
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(apiWithCapabilities()),
        p22SettingsEnabledProvider.overrideWithValue(true),
      ],
      child: MaterialApp.router(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router,
      ),
    ));
    await tester.pumpAndSettle();

    final row = find.byKey(const ValueKey('settingsRow-permissions'));
    expect(row, findsOneWidget);
    expect(find.text('Permissions'), findsOneWidget);

    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('settingsPermissionsList')), findsOneWidget);
    expect(find.byKey(const ValueKey('permissionsDeviceCard-dev-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('phoneSetupSection')), findsOneWidget);
    expect(find.textContaining('Galaxy Z Flip4'), findsOneWidget);
    expect(find.textContaining('Ready'), findsWidgets);
    expect(find.textContaining('Limited'), findsWidgets);
    expect(find.textContaining('Not available'), findsWidgets);
  });

  testWidgets('M4-3: PermissionsScreen handles empty devices and 320px/2.0x EN & AR without overflow', (tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(apiWithCapabilities(emptyDevices: true))],
      child: localizedTestApp(const PermissionsScreen()),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settingsPermissionsEmpty')), findsOneWidget);

    for (final locale in const [Locale('en'), Locale('ar')]) {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(apiWithCapabilities())],
        child: MediaQuery(
          data: const MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(2.0)),
          child: localizedTestApp(const PermissionsScreen(), locale: locale),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'PermissionsScreen overflowed at 320px/2.0x ($locale)');
      expect(find.byKey(const ValueKey('phoneSetupSection')), findsOneWidget);
    }
  });
}
