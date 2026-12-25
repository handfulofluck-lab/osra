import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_qr_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';

/// Expired New code behavior for P-05 (#1793): after an expired pending or
/// expired approved code, New code mints a fresh code with zero /deny calls on
/// the prior claim and never shows denied/withdrawn wording.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  for (final approvedBeforeExpiry in [false, true]) {
    testWidgets(
        'expired ${approvedBeforeExpiry ? 'approved' : 'pending'}: New code mints a fresh code with zero deny calls and no withdrawn wording',
        (tester) async {
      final start = DateTime(2026, 11, 26, 17, 45);
      var now = start;
      var pairCreates = 0;
      final api = FakeApiClient({
        ...standardRoutes(),
        'POST /v1/devices/pair': (_) {
          pairCreates++;
          return {
            'code': pairCreates == 1 ? '482913' : '777777',
            'expiresAt': start
                .add(Duration(minutes: 10 * pairCreates))
                .toUtc()
                .toIso8601String(),
          };
        },
        'GET /v1/devices/pair/482913/claim': (_) => {
              'claimId': 'claim-1',
              'status': 'pending',
              'deviceName': "Sam's phone",
              'dataCleared': false,
            },
        'GET /v1/devices/pair/777777/claim': (_) => {'status': 'waiting'},
        'POST /v1/devices/pair/claims/claim-1/approve': (_) => {'ok': true},
        'POST /v1/devices/pair/claims/claim-1/deny': (_) => {'ok': true},
        'POST /v1/devices/pair/claims/claim-2/approve': (_) => {'ok': true},
        'POST /v1/devices/pair/claims/claim-2/deny': (_) => {'ok': true},
      });
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p05PairEnabledProvider.overrideWithValue(true),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: PairingQrScreen(
            childId: 'child-1',
            childName: 'Alex',
            clock: () => now,
          ),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('p05ConfirmDeviceCard')), findsOneWidget);

      if (approvedBeforeExpiry) {
        await tester.scrollUntilVisible(
            find.byKey(const ValueKey('p05ConfirmLinkButton')), 200);
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('p05ConfirmLinkButton')));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const ValueKey('p05ApprovedCard')), findsOneWidget);
      }

      now = start.add(const Duration(seconds: 600));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Code expired'), findsOneWidget);
      expect(find.byKey(const ValueKey('p05DeniedCard')), findsNothing);
      expect(find.text(lookupAppLocalizations(const Locale('en')).pairClaimDenied),
          findsNothing);
      expect(pairCreates, 1);

      await tester.tap(find.byKey(const ValueKey('p05NewCodeButton')));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));

      expect(pairCreates, 2, reason: 'explicit New code mints one fresh code');
      final denies = api.requests
          .where((r) => r.method == 'POST' && r.path.endsWith('/deny'))
          .toList();
      expect(denies, isEmpty, reason: 'no /deny call on the prior claim');
      expect(find.byKey(const ValueKey('p05DeniedCard')), findsNothing);
      expect(find.text(lookupAppLocalizations(const Locale('en')).pairClaimDenied),
          findsNothing);
      expect(find.text('Code expired'), findsNothing,
          reason: 'fresh code replaces the expired state');
      expect(find.textContaining('777 · 777'), findsOneWidget);
      expect(find.byKey(const ValueKey('p05ConfirmDeviceCard')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
