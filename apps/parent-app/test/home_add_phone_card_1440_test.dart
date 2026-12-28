import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/api/phone_mfa_api.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/settings/phone_verify_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/phone_mfa_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Family;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

AuthNotifier _authedNotifier(FakeApiClient api, {required String role}) {
  final notifier = AuthNotifier(api);
  notifier.state = AuthState(
    isAuthenticated: true,
    parent: Parent(
      id: 'parent-1',
      familyId: 'fam-1',
      email: 'parent@example.com',
      displayName: 'Karim',
      role: role,
    ),
    family: const Family(id: 'fam-1', name: 'Al-Mansoor', region: 'AE'),
  );
  return notifier;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test('#1440: shouldShowAddPhoneNeedsYouCard enforces role and verified state', () {
    expect(
      shouldShowAddPhoneNeedsYouCard(
        parentRole: 'owner',
        phoneStatus: const PhoneMfaStatus(phoneVerified: false),
      ),
      isTrue,
    );
    expect(
      shouldShowAddPhoneNeedsYouCard(
        parentRole: 'co-parent',
        phoneStatus: const PhoneMfaStatus(phoneVerified: false),
      ),
      isTrue,
    );
    expect(
      shouldShowAddPhoneNeedsYouCard(
        parentRole: 'guardian',
        phoneStatus: const PhoneMfaStatus(phoneVerified: false),
      ),
      isFalse,
    );
    expect(
      shouldShowAddPhoneNeedsYouCard(
        parentRole: 'owner',
        phoneStatus: const PhoneMfaStatus(phoneVerified: true),
      ),
      isFalse,
    );
    expect(
      shouldShowAddPhoneNeedsYouCard(parentRole: 'owner', phoneStatus: null),
      isFalse,
    );
  });

  testWidgets(
    '#1440: owner without verified phone sees Add phone number card in Needs you and tapping opens PhoneVerifyScreen',
    (tester) async {
      final fam = familyMeTwoChildren();
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/family/me': (_) => fam,
        'GET /v1/alerts': (_) => {'items': [], 'meta': {'total': 0}},
        'GET /v1/auth/mfa/reset/pending': (_) => {'requests': []},
        'GET /v1/auth/mfa/status': (_) => {
              'phoneVerified': false,
              'smsEnabled': false,
              'totpEnabled': false,
              'recoveryCodesRemaining': 0,
            },
      });

      await tester.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          apiClientProvider.overrideWithValue(api),
          authProvider.overrideWith((_) => _authedNotifier(api, role: 'owner')),
          clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 3, 10, 0)),
        ],
        child: localizedTestApp(const HomeP07Screen()),
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homeNeedsYouSection')), findsOneWidget);
      expect(find.byKey(const ValueKey('homeAddPhoneCard')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('homeAddPhoneButton')));
      await tester.pumpAndSettle();

      expect(find.byType(PhoneVerifyScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('#1440: co-parent without verified phone sees card; guardian and verified owner do not', (tester) async {
    final fam = familyMeTwoChildren();

    Future<void> pumpFor({required String role, required bool phoneVerified}) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/family/me': (_) => fam,
        'GET /v1/alerts': (_) => {'items': [], 'meta': {'total': 0}},
        'GET /v1/auth/mfa/reset/pending': (_) => {'requests': []},
      });
      await tester.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          apiClientProvider.overrideWithValue(api),
          authProvider.overrideWith((_) => _authedNotifier(api, role: role)),
          clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 3, 10, 0)),
          phoneMfaStatusProvider.overrideWith(
            (_) async => PhoneMfaStatus(phoneVerified: phoneVerified),
          ),
        ],
        child: localizedTestApp(const HomeP07Screen()),
      ));
      await tester.pumpAndSettle();
    }

    await pumpFor(role: 'co-parent', phoneVerified: false);
    expect(find.byKey(const ValueKey('homeAddPhoneCard')), findsOneWidget);

    await pumpFor(role: 'guardian', phoneVerified: false);
    expect(find.byKey(const ValueKey('homeAddPhoneCard')), findsNothing);

    await pumpFor(role: 'owner', phoneVerified: true);
    expect(find.byKey(const ValueKey('homeAddPhoneCard')), findsNothing);
  });

  testWidgets('#1440: Add phone card renders with zero overflow at 320px and 2.0x text scale in EN and AR', (tester) async {
    final fam = familyMeTwoChildren();
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => fam,
      'GET /v1/alerts': (_) => {'items': [], 'meta': {'total': 0}},
      'GET /v1/auth/mfa/reset/pending': (_) => {'requests': []},
    });

    for (final locale in const [Locale('en'), Locale('ar')]) {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          apiClientProvider.overrideWithValue(api),
          authProvider.overrideWith((_) => _authedNotifier(api, role: 'owner')),
          clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 3, 10, 0)),
          phoneMfaStatusProvider.overrideWith(
            (_) async => const PhoneMfaStatus(phoneVerified: false),
          ),
        ],
        child: localizedTestApp(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 720),
              textScaler: TextScaler.linear(2.0),
            ),
            child: const HomeP07Screen(),
          ),
          locale: locale,
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homeAddPhoneCard')), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
