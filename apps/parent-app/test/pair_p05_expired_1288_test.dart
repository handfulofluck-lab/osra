import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_qr_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/l10n/app_localizations_en.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'fake_api_client.dart';

/// #1288: an expired pairing code must never be blamed on the parent's connection.
///
/// Mutants, each of which fails the test named beside it:
/// - Render the poll card whenever `_pollError != null` (drop `&& !_expired`): test 1.
/// - Store a 404 poll answer in `_pollError` instead of marking the code dead: test 2.
/// - Put `errorNoConnection` back as the poll card's fallback: test 3.
/// - Map every poll failure to the neutral line (drop the transport case): test 4.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = AppLocalizationsEn();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  FakeApiClient buildApi({required DateTime expiresAt, required Object? Function() claim}) =>
      FakeApiClient({
        ...standardRoutes(),
        'POST /v1/devices/pair': (_) =>
            {'code': '482913', 'expiresAt': expiresAt.toUtc().toIso8601String()},
        'GET /v1/devices/pair/482913/claim': (_) => claim(),
      });

  Future<void> pumpScreen(WidgetTester tester, FakeApiClient api, DateTime Function() clock) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p05PairEnabledProvider.overrideWithValue(true),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: PairingQrScreen(childId: 'child-1', childName: 'Alex', clock: clock),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
  }

  int claimReads(FakeApiClient api) =>
      api.requests.where((r) => r.path.endsWith('/claim')).length;

  testWidgets('#1288 1: a poll error still on screen when the code expires gives way to Code expired', (tester) async {
    var now = DateTime(2026, 11, 28, 12, 0);
    final api = buildApi(
      expiresAt: now.add(const Duration(minutes: 10)),
      claim: () => const FakeHttpError(500),
    );
    await pumpScreen(tester, api, () => now);
    expect(find.byKey(const ValueKey('p05PollErrorCard')), findsOneWidget);

    now = now.add(const Duration(minutes: 11));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text(en.pairP05CodeExpired), findsOneWidget);
    expect(find.byKey(const ValueKey('p05PollErrorCard')), findsNothing);
    expect(find.byKey(const ValueKey('p05PollRetryButton')), findsNothing);
    expect(find.text(en.errorNoConnection), findsNothing);
    expect(find.byKey(const ValueKey('p05NewCodeButton')), findsOneWidget);
  });

  testWidgets('#1288 2: a 404 for the code shows Code expired, no connection card, and polling stops', (tester) async {
    final now = DateTime(2026, 11, 28, 12, 0);
    final api = buildApi(
      // The local clock still thinks the code is live: the server's 404 is what says it is dead.
      expiresAt: now.add(const Duration(minutes: 10)),
      claim: () => const FakeHttpError(404, {'error': 'invalid_or_expired_code'}),
    );
    await pumpScreen(tester, api, () => now);

    expect(find.text(en.pairP05CodeExpired), findsOneWidget);
    expect(find.byKey(const ValueKey('p05PollErrorCard')), findsNothing);
    expect(find.byKey(const ValueKey('p05PollRetryButton')), findsNothing);
    expect(find.text(en.errorNoConnection), findsNothing);
    expect(find.byType(QrImageView), findsNothing, reason: 'a dead code must not stay scannable');

    final readsWhenDead = claimReads(api);
    await tester.pump(const Duration(seconds: 6));
    expect(claimReads(api), readsWhenDead, reason: 'a dead code is not polled again');
  });

  testWidgets('#1288 3: a server failure on a live code is not called a connection problem', (tester) async {
    final now = DateTime(2026, 11, 28, 12, 0);
    final api = buildApi(
      expiresAt: now.add(const Duration(minutes: 10)),
      claim: () => const FakeHttpError(500),
    );
    await pumpScreen(tester, api, () => now);

    expect(find.byKey(const ValueKey('p05PollErrorCard')), findsOneWidget);
    expect(find.text(en.errorSomethingWentWrong), findsOneWidget);
    expect(find.text(en.errorNoConnection), findsNothing);
  });

  testWidgets('#1288 4: a real transport failure on a live code still says to check the connection', (tester) async {
    final now = DateTime(2026, 11, 28, 12, 0);
    final api = buildApi(
      expiresAt: now.add(const Duration(minutes: 10)),
      claim: () => throw const FakeNetworkError(),
    );
    await pumpScreen(tester, api, () => now);

    expect(find.byKey(const ValueKey('p05PollErrorCard')), findsOneWidget);
    expect(find.text(en.errorNoConnection), findsOneWidget);
    expect(find.byKey(const ValueKey('p05PollRetryButton')), findsOneWidget);
  });
}
