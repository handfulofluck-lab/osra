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
          'birthDate': '2014-06-15',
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

  testWidgets('M4-4: Settings > Permissions summary stays neutral for stale iPhone or mixed reported/unreported devices',
      (tester) async {
    final now = DateTime.now().toUtc().toIso8601String();
    FakeApiClient apiWithDevices(List<Map<String, dynamic>> devices) => FakeApiClient(standardRoutes(familyMe: {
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
              'birthDate': '2014-06-15',
              'screenTimeTodayMinutes': 30,
            },
          ],
          'devices': devices,
        }));

    Future<void> pumpSettings(FakeApiClient api) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p22SettingsEnabledProvider.overrideWithValue(true),
        ],
        child: localizedTestApp(const SettingsScreen()),
      ));
      await tester.pumpAndSettle();
    }

    // 1. Stale iPhone report (including degraded web_filter like CapabilityReport.swift) must stay neutral:
    // neither Ready nor Limited on the Settings summary row.
    await pumpSettings(apiWithDevices([
      {
        'id': 'ios-stale',
        'childId': 'child-1',
        'platform': 'ios',
        'model': 'iPhone 15',
        'osVersion': '18.1',
        'status': 'offline',
        'lastSeen': now,
        'setup': {
          'reportedAt': now,
          'stale': true,
          'features': {'lock_screen': 'ready', 'web_filter': 'degraded'},
          'missing': const <String>[],
        },
      },
    ]));
    final staleRow = find.byKey(const ValueKey('settingsRow-permissions'));
    expect(staleRow, findsOneWidget);
    expect(find.descendant(of: staleRow, matching: find.text('Ready')), findsNothing);
    expect(find.descendant(of: staleRow, matching: find.text('Limited')), findsNothing);

    // 2. Mixed fresh reported + unreported device must NOT claim Ready.
    await pumpSettings(apiWithDevices([
      {
        'id': 'ios-ready',
        'childId': 'child-1',
        'platform': 'ios',
        'model': 'iPhone 15',
        'osVersion': '18.1',
        'status': 'online',
        'lastSeen': now,
        'setup': {
          'reportedAt': now,
          'stale': false,
          'features': {'lock_screen': 'ready'},
          'missing': const <String>[],
        },
      },
      {
        'id': 'android-unreported',
        'childId': 'child-1',
        'platform': 'android',
        'model': 'Pixel 8',
        'osVersion': '15',
        'status': 'online',
        'lastSeen': now,
        'setup': {
          'reportedAt': null,
          'stale': true,
          'features': const <String, String>{},
          'missing': const <String>[],
        },
      },
    ]));
    final mixedRow = find.byKey(const ValueKey('settingsRow-permissions'));
    expect(find.descendant(of: mixedRow, matching: find.text('Ready')), findsNothing);
    expect(find.descendant(of: mixedRow, matching: find.text('Limited')), findsNothing);

    // 3. All devices fresh and ready with no missing grants displays Ready.
    await pumpSettings(apiWithDevices([
      {
        'id': 'ios-ready-only',
        'childId': 'child-1',
        'platform': 'ios',
        'model': 'iPhone 15',
        'osVersion': '18.1',
        'status': 'online',
        'lastSeen': now,
        'setup': {
          'reportedAt': now,
          'stale': false,
          'features': {'lock_screen': 'ready'},
          'missing': const <String>[],
        },
      },
    ]));
    final readyRow = find.byKey(const ValueKey('settingsRow-permissions'));
    expect(find.descendant(of: readyRow, matching: find.text('Ready')), findsOneWidget);
  });
}
