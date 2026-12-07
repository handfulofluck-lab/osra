import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #1088: a control this build cannot run is greyed with a chip and one line on tap, driven by the
/// server's `commands` word — never by `platform == 'ios'`, so the chip disappears by itself when the
/// iOS implementation lands.
///
/// Mutants: keying the chip on `platform`, or sending the command anyway while showing the chip, each
/// fail a row below.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<FakeApiClient> pump(
    WidgetTester tester, {
    required bool ringUnsupported,
    String platform = 'ios',
  }) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final family = familyMeTwoChildren(alexPlatform: platform);
    if (ringUnsupported) {
      final device = (family['devices'] as List).first as Map<String, dynamic>;
      device['setup'] = {
        'reportedAt': DateTime.now().toUtc().toIso8601String(),
        'stale': false,
        'features': <String, String>{},
        'commands': <String, String>{
          'ring': 'not_supported',
          'stop_ring': 'not_supported',
          'lock': 'supported',
        },
        'missing': <String>[],
      };
    }
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => family,
      'POST /v1/devices/dev-1/command': (_) => {'ok': true},
      'GET /v1/devices/dev-1/commands/history': (_) => {'items': <dynamic>[]},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  Future<void> reveal(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('an unsupported Ring shows the chip and sends no command',
      (tester) async {
    final api = await pump(tester, ringUnsupported: true);
    final ring = find.byKey(const ValueKey('deviceAction-ring-dev-1'));
    await reveal(tester, ring);

    expect(find.text('Not yet available on iPhone'), findsWidgets);
    await tester.tap(ring);
    await tester.pump();
    expect(api.calls('POST', '/v1/devices/dev-1/command'), isEmpty);
    expect(find.text('Not yet available on iPhone'), findsWidgets);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('an Android device with no word from the server still sends Ring',
      (tester) async {
    final api = await pump(tester,
        ringUnsupported: false, platform: 'android');
    final ring = find.byKey(const ValueKey('deviceAction-ring-dev-1'));
    await reveal(tester, ring);

    await tester.tap(ring);
    await tester.pumpAndSettle();
    final calls = api.calls('POST', '/v1/devices/dev-1/command');
    expect(calls, hasLength(1));
    expect(calls.single.body['command'], 'ring');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a supported iPhone command is a normal button, chip-free',
      (tester) async {
    final api = await pump(tester, ringUnsupported: false);
    final ring = find.byKey(const ValueKey('deviceAction-ring-dev-1'));
    await reveal(tester, ring);

    expect(find.text('Not yet available on iPhone'), findsNothing);
    await tester.tap(ring);
    await tester.pumpAndSettle();
    expect(api.calls('POST', '/v1/devices/dev-1/command'), hasLength(1));
    await tester.pump(const Duration(seconds: 5));
  });
}
