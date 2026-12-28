import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    '#1454 item 1: HomeP07ChildCard picks the freshest online device for Seen line instead of a 103h stale first row',
    (tester) async {
      final now = DateTime.utc(2026, 12, 3, 2, 0);
      final staleSeen = now.subtract(const Duration(hours: 103));
      final freshSeen = now.subtract(const Duration(minutes: 2));

      final fam = familyMeTwoChildren();
      // Put the 103h-offline device row FIRST and the active online row SECOND (arbitrary DB order).
      fam['devices'] = [
        {
          'id': 'dev-old',
          'childId': 'child-1',
          'platform': 'android',
          'model': 'Redmi Old',
          'osVersion': '13',
          'status': 'offline',
          'batteryPct': 40,
          'lastSeen': staleSeen.toIso8601String(),
        },
        {
          'id': 'dev-live',
          'childId': 'child-1',
          'platform': 'android',
          'model': 'Redmi Live',
          'osVersion': '14',
          'status': 'online',
          'batteryPct': 85,
          'lastSeen': freshSeen.toIso8601String(),
        },
      ];
      final overview = FamilyOverview.fromJson(fam);
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/family/me': (_) => fam,
      });

      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          clockProvider.overrideWithValue(() => now),
        ],
        child: localizedTestApp(
          Scaffold(
            body: SingleChildScrollView(
              child: HomeP07ChildCard(
                child: overview.children.first,
                overview: overview,
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      // The Seen line must reflect the live online device (Seen 2 min ago · 85%), NOT the 103 h-old row!
      expect(find.textContaining('Seen 2 min ago'), findsOneWidget);
      expect(find.textContaining('85%'), findsOneWidget);
      expect(find.textContaining('Offline for 103 h'), findsOneWidget); // still shown on the offline device pill for dev-old
      expect(find.textContaining('Seen 103 h ago'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  test('#1454 item 1: selectPrimaryHomeDevice prefers online, then newest lastSeen, within non-iOS pool', () {
    final now = DateTime.utc(2026, 12, 3, 2, 0);
    final oldOffline = Device(
      id: 'old-off',
      childId: 'c1',
      platform: 'android',
      model: 'Old',
      osVersion: '13',
      status: 'offline',
      batteryPct: 20,
      lastSeen: now.subtract(const Duration(hours: 103)),
    );
    final newerOffline = Device(
      id: 'new-off',
      childId: 'c1',
      platform: 'android',
      model: 'Newer',
      osVersion: '14',
      status: 'offline',
      batteryPct: 50,
      lastSeen: now.subtract(const Duration(hours: 2)),
    );
    final liveOnline = Device(
      id: 'live-on',
      childId: 'c1',
      platform: 'android',
      model: 'Live',
      osVersion: '14',
      status: 'online',
      batteryPct: 90,
      lastSeen: now.subtract(const Duration(minutes: 1)),
    );

    expect(selectPrimaryHomeDevice(const []), isNull);
    expect(selectPrimaryHomeDevice([oldOffline, newerOffline])?.id, 'new-off');
    expect(selectPrimaryHomeDevice([oldOffline, liveOnline, newerOffline])?.id, 'live-on');
  });
}
