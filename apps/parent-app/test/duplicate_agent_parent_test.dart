import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/phone_setup_section.dart';
import 'package:familyshield_parent/features/settings/permissions_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// ADR-0039 D1 (PR B): Parent Phone setup duplicate-app row + `Protection removed with the parent PIN`
/// device-card status.
///
/// Mutants pinned here:
/// 1. Ignoring `protectionRemovedReason == 'parent_pin'` would mislabel desktop admin-password removals
///    or re-pair handoffs as "Protection removed with the parent PIN".
/// 2. Coloring the status with `tokens.danger` instead of `tokens.warn` breaks the color check.
/// 3. Rendering `phoneSetupDuplicateAgentRow` when `duplicateAgent` is `false` or omitted (`null`)
///    shows a false warning on clean phones, older APKs, or read failures.
/// 4. Showing "Protection removed..." on an online protecting entry or an offline entry with no
///    `protectionRemovedAt` would mislead the parent into deleting the wrong device.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  FakeApiClient apiWithDevices(List<Map<String, dynamic>> devices) {
    final now = DateTime.now().toUtc().toIso8601String();
    return FakeApiClient(standardRoutes(familyMe: {
      'family': {
        'id': 'fam-1',
        'name': 'QA Family',
        'region': 'US',
        'utcOffsetMinutes': 240,
        'createdAt': now,
      },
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
  }

  Map<String, dynamic> rawDevice({
    required String id,
    String platform = 'android',
    String model = 'Galaxy Z Flip4',
    String osVersion = '15',
    String status = 'online',
    String? protectionRemovedAt,
    String? protectionRemovedReason,
    bool? duplicateAgent,
  }) {
    final now = DateTime.now().toUtc().toIso8601String();
    return {
      'id': id,
      'childId': 'child-1',
      'platform': platform,
      'model': model,
      'osVersion': osVersion,
      'status': status,
      'batteryPct': 80,
      'lastSeen': now,
      if (protectionRemovedAt != null) 'protectionRemovedAt': protectionRemovedAt,
      if (protectionRemovedReason != null)
        'protectionRemovedReason': protectionRemovedReason,
      'setup': {
        'reportedAt': now,
        'stale': false,
        'features': {'lock_screen': 'ready'},
        'missing': const <String>[],
        if (duplicateAgent != null) 'duplicateAgent': duplicateAgent,
      },
    };
  }

  group('model parsing for duplicateAgent and protectionRemovedReason', () {
    test('DeviceSetup parses boolean duplicateAgent and omits non-bool or absent', () {
      expect(
        DeviceSetup.fromJson({'duplicateAgent': true}).duplicateAgent,
        isTrue,
      );
      expect(
        DeviceSetup.fromJson({'duplicateAgent': false}).duplicateAgent,
        isFalse,
      );
      expect(DeviceSetup.fromJson(const {}).duplicateAgent, isNull);
      expect(DeviceSetup.fromJson({'duplicateAgent': 'yes'}).duplicateAgent, isNull);
    });

    test('protectionRemovedWithParentPin is true only for protectionRemovedAt + parent_pin', () {
      final at = DateTime.now().toUtc().toIso8601String();
      final pinRemoved = Device.fromJson(rawDevice(
        id: 'd1',
        status: 'offline',
        protectionRemovedAt: at,
        protectionRemovedReason: 'parent_pin',
      ));
      expect(pinRemoved.protectionRemoved, isTrue);
      expect(pinRemoved.protectionRemovedReason, 'parent_pin');
      expect(pinRemoved.protectionRemovedWithParentPin, isTrue);
      expect(pinRemoved.withDisplayName('Renamed').protectionRemovedWithParentPin, isTrue);

      final repairHandoff = Device.fromJson(rawDevice(
        id: 'd2',
        status: 'offline',
        protectionRemovedAt: at,
        protectionRemovedReason: 'unpaired_by_parent_pin',
      ));
      expect(repairHandoff.protectionRemovedWithParentPin, isFalse);

      final desktopRemoved = Device.fromJson(rawDevice(
        id: 'd3',
        platform: 'windows',
        status: 'offline',
        protectionRemovedAt: at,
        protectionRemovedReason: 'admin_password',
      ));
      expect(desktopRemoved.protectionRemovedWithParentPin, isFalse);

      final noReason = Device.fromJson(rawDevice(
        id: 'd4',
        status: 'offline',
        protectionRemovedAt: at,
      ));
      expect(noReason.protectionRemovedWithParentPin, isFalse);

      final protecting = Device.fromJson(rawDevice(
        id: 'd5',
        status: 'online',
      ));
      expect(protecting.protectionRemovedWithParentPin, isFalse);
    });
  });

  group('PhoneSetupSection duplicate-agent row', () {
    Future<void> pumpSetup(
      WidgetTester tester,
      Device device, {
      Locale locale = const Locale('en'),
      String? childName,
    }) async {
      await tester.pumpWidget(MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData.light().copyWith(extensions: const [AppTokens.light]),
        home: Scaffold(
          body: SingleChildScrollView(
            child: PhoneSetupSection(device: device, childName: childName),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('shows named and nameless warning only when duplicateAgent is true', (tester) async {
      final dup = Device.fromJson(rawDevice(id: 'd1', duplicateAgent: true));
      await pumpSetup(tester, dup, childName: 'Lina');
      expect(find.byKey(const ValueKey('phoneSetupDuplicateAgentRow')), findsOneWidget);
      expect(find.textContaining('Lina'), findsOneWidget);
      expect(find.textContaining('Protection removed'), findsOneWidget);

      await pumpSetup(tester, dup, childName: null);
      expect(find.byKey(const ValueKey('phoneSetupDuplicateAgentRow')), findsOneWidget);
      expect(find.textContaining("your child's phone"), findsOneWidget);

      final clean = Device.fromJson(rawDevice(id: 'd2', duplicateAgent: false));
      await pumpSetup(tester, clean, childName: 'Lina');
      expect(find.byKey(const ValueKey('phoneSetupDuplicateAgentRow')), findsNothing);

      final unknown = Device.fromJson(rawDevice(id: 'd3', duplicateAgent: null));
      await pumpSetup(tester, unknown, childName: 'Lina');
      expect(find.byKey(const ValueKey('phoneSetupDuplicateAgentRow')), findsNothing);
    });

    testWidgets('renders Arabic duplicate-agent row verbatim', (tester) async {
      final dup = Device.fromJson(rawDevice(id: 'd1', duplicateAgent: true));
      await pumpSetup(tester, dup, locale: const Locale('ar'), childName: 'لينا');
      expect(find.byKey(const ValueKey('phoneSetupDuplicateAgentRow')), findsOneWidget);
      expect(find.textContaining('أسرة للأطفال'), findsOneWidget);
      expect(find.textContaining('أُزيلت الحماية'), findsOneWidget);
    });
  });

  group('device-card status: Protection removed with the parent PIN', () {
    testWidgets('row 1: removed and reported shows warning color; staying protecting entry stays online',
        (tester) async {
      final at = DateTime.now().toUtc().toIso8601String();
      final api = apiWithDevices([
        rawDevice(id: 'dev-staying', model: 'Redmi Note 12', status: 'online'),
        rawDevice(
          id: 'dev-removed',
          model: 'Redmi Note 12',
          status: 'offline',
          protectionRemovedAt: at,
          protectionRemovedReason: 'parent_pin',
        ),
      ]);
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
      ));
      await tester.pumpAndSettle();

      final stayingSubtitle = tester.widget<Text>(
        find.byKey(const ValueKey('deviceCardSubtitle-dev-staying')),
      );
      expect(stayingSubtitle.data, contains('online'));
      expect(stayingSubtitle.data, isNot(contains('Protection removed')));

      final removedSubtitle = tester.widget<Text>(
        find.byKey(const ValueKey('deviceCardSubtitle-dev-removed')),
      );
      expect(removedSubtitle.data, contains('Protection removed with the parent PIN'));
      expect(removedSubtitle.style?.color, AppTokens.light.warn);
      expect(removedSubtitle.style?.color, isNot(AppTokens.light.danger));
    });

    testWidgets('row 2: uninstalled while offline (no protectionRemovedAt) stays offline',
        (tester) async {
      final api = apiWithDevices([
        rawDevice(id: 'dev-offline-gone', model: 'Pixel 7a', status: 'offline'),
      ]);
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
      ));
      await tester.pumpAndSettle();

      final subtitle = tester.widget<Text>(
        find.byKey(const ValueKey('deviceCardSubtitle-dev-offline-gone')),
      );
      expect(subtitle.data, contains('offline'));
      expect(subtitle.data, isNot(contains('Protection removed')));
    });

    testWidgets('row 3: both entries offline without removal report stay offline without guessing',
        (tester) async {
      final api = apiWithDevices([
        rawDevice(id: 'dev-a', model: 'Galaxy A33', status: 'offline'),
        rawDevice(id: 'dev-b', model: 'Galaxy A33', status: 'offline'),
      ]);
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
      ));
      await tester.pumpAndSettle();

      for (final id in ['dev-a', 'dev-b']) {
        final subtitle = tester.widget<Text>(
          find.byKey(ValueKey('deviceCardSubtitle-$id')),
        );
        expect(subtitle.data, contains('offline'));
        expect(subtitle.data, isNot(contains('Protection removed')));
      }
    });

    testWidgets('desktop removal without parent_pin reason never gets parent-PIN label, and PermissionsScreen matches',
        (tester) async {
      final at = DateTime.now().toUtc().toIso8601String();
      final api = apiWithDevices([
        rawDevice(
          id: 'dev-win',
          platform: 'windows',
          model: 'Family PC',
          osVersion: '11',
          status: 'offline',
          protectionRemovedAt: at,
          protectionRemovedReason: 'admin_password',
        ),
        rawDevice(
          id: 'dev-android-pin',
          platform: 'android',
          model: 'Pixel 7a',
          status: 'offline',
          protectionRemovedAt: at,
          protectionRemovedReason: 'parent_pin',
          duplicateAgent: true,
        ),
      ]);
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(const PermissionsScreen()),
      ));
      await tester.pumpAndSettle();

      expect(find.textContaining('Protection removed with the parent PIN'), findsOneWidget);
      expect(find.byKey(const ValueKey('phoneSetupDuplicateAgentRow')), findsOneWidget);
    });
  });
}
