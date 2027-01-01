import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #627: a device's card shows only the buttons that do something on that device.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  const all = ['ring', 'stopRing', 'lock', 'unlock', 'pause_internet', 'resume_internet', 'history'];

  Future<List<String>> buttons(
    WidgetTester tester,
    String platform, {
    Map<String, String>? features,
    List<Map<String, dynamic>> history = const [],
  }) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (request) {
        final me = Map<String, dynamic>.from(standardRoutes()['GET /v1/family/me']!(request) as Map);
        final device = Map<String, dynamic>.from((me['devices'] as List).first as Map);
        return {
          ...me,
          'devices': [
            {
              ...device,
              'platform': platform,
              'setup': {
                'reportedAt': features == null ? null : DateTime.now().toUtc().toIso8601String(),
                'features': features ?? const <String, String>{},
                'missing': <String>[],
              },
            }
          ],
        };
      },
      'GET /v1/devices/dev-1/commands/history': (_) => {'items': history},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();
    return [
      for (final name in all)
        if (find.byKey(ValueKey('deviceAction-$name-dev-1')).evaluate().isNotEmpty) name,
    ];
  }

  const phone = ['ring', 'stopRing', 'lock', 'unlock', 'pause_internet', 'history'];

  // What each app reports today: DesktopCapabilities.cs on Windows, MacCapabilityReport.swift on the Mac.
  for (final (name, platform, features, expected) in [
    ('an Android phone', 'android', null, phone),
    ('an iPhone', 'ios', null, phone),
    (
      'Windows',
      'windows',
      {'lock_screen': 'ready', 'pause_internet': 'degraded'},
      ['ring', 'lock', 'unlock', 'pause_internet', 'history'],
    ),
    (
      'Windows without a parent PIN',
      'windows',
      {'lock_screen': 'unavailable', 'pause_internet': 'degraded'},
      ['ring', 'pause_internet', 'history'],
    ),
    ('a Mac that can lock', 'macos', {'lock_screen': 'ready', 'pause_internet': 'unavailable'}, ['lock', 'unlock', 'history']),
    ('a Mac today', 'macos', {'lock_screen': 'unavailable', 'pause_internet': 'unavailable'}, ['history']),
    ('a Mac that has not reported', 'macos', null, ['history']),
  ]) {
    testWidgets(name, (tester) async {
      expect(await buttons(tester, platform, features: features), expected);
    });
  }

  // Mutant: hide Unlock and Resume together with Lock and Pause.
  testWidgets('a locked and paused computer can always be released', (tester) async {
    final now = DateTime.now();
    expect(
      await buttons(tester, 'windows', features: {
        'lock_screen': 'unavailable',
        'pause_internet': 'unavailable',
      }, history: [
        commandJson('c1', 'lock', 'acked', now),
        commandJson('c2', 'pause_internet', 'acked', now),
      ]),
      ['ring', 'unlock', 'resume_internet', 'history'],
    );
  });

  testWidgets('a lock that was taken back or failed leaves no Unlock behind', (tester) async {
    final now = DateTime.now();
    expect(
      await buttons(tester, 'macos', features: {
        'lock_screen': 'unavailable'
      }, history: [
        commandJson('c3', 'lock', 'failed', now),
        commandJson('c2', 'unlock', 'acked', now.subtract(const Duration(minutes: 1))),
        commandJson('c1', 'lock', 'acked', now.subtract(const Duration(minutes: 2))),
      ]),
      ['history'],
    );
  });
}
