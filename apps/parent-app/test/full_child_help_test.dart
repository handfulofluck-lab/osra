import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/phone_setup_section.dart';
import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_qr_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/widgets/play_protect_update_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// A Parent app from a store never tells a parent to tap "Install anyway". Only a build that goes with OSRA
/// Kids Full (`--dart-define=OSRA_FULL_CHILD_HELP=true`) does.
void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => debugFullChildHelp = false);

  // The device card and the setup list show the help only while an update of OSRA Kids Full waits.
  final phone = {
    'id': 'dev-1',
    'childId': 'child-1',
    'platform': 'android',
    'model': 'Redmi 15C',
    'osVersion': '15',
    'status': 'online',
    'setup': {
      'reportedAt': '2026-12-25T06:00:00.000Z',
      'stale': false,
      'features': {'lock_screen': 'ready'},
      'missing': <String>[],
      'pendingUpdate': {'currentBuild': 1688, 'readyBuild': 1719, 'detectedAt': '2026-12-25T05:00:00.000Z'},
    },
  };
  final places = <String, Widget Function()>{
    'the pairing screen': () => const PairP05Screen(childId: 'child-1', childName: 'Maya'),
    'the older pairing screen': () => const PairingQrScreen(childId: 'child-1', childName: 'Maya'),
    'the device card': () => const ChildDetailScreen(childId: 'child-1'),
    'the setup list': () => Scaffold(
          body: SingleChildScrollView(child: PhoneSetupSection(device: Device.fromJson(phone), childName: 'Maya')),
        ),
  };

  for (final MapEntry(key: place, value: screen) in places.entries) {
    for (final on in [false, true]) {
      testWidgets('$place: "Install anyway" ${on ? 'shows with the switch' : 'is absent in a normal build'}',
          (tester) async {
        tester.view.physicalSize = const Size(400, 5000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        debugFullChildHelp = on;
        await tester.pumpWidget(ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(FakeApiClient({
              ...standardRoutes(familyMe: {...familyMeTwoChildren(), 'devices': [phone]}),
              'POST /v1/devices/pair': (_) => {
                    'code': '482916',
                    'expiresAt': DateTime.now().add(const Duration(minutes: 10)).toUtc().toIso8601String(),
                  },
            })),
          ],
          child: localizedTestApp(screen()),
        ));
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        // The screen itself is there, so an absent card is not an empty page.
        expect(find.textContaining(RegExp('482|Redmi|Phone setup|ready', caseSensitive: false)), findsWidgets);
        expect(find.byType(PlayProtectUpdateCard), on ? findsOneWidget : findsNothing);
        expect(find.textContaining('nstall anyway'), on ? findsWidgets : findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  test('off unless the build sets it', () => expect(kFullChildHelp, isFalse));
}
