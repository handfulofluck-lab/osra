import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';

/// Karim, 24 Dec 2026 ("Build the whole new way"): the pairing page renews a code that ran out and, during
/// setup, goes on by itself once the phone is connected.
///
/// Mutants these rows are written to fail on:
/// - Renew after the server refused the code early → row 2.
/// - Renew while OSRA is in the background → row 3.
/// - Drop the minimum life, so a fast phone clock asks for code after code → row 4.
/// - Go on by itself outside setup, or go on twice → rows 5 and 6.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  final start = DateTime(2026, 12, 24, 12, 0);
  late DateTime now;
  late int made;
  late Object claim;
  late int continued;

  Future<FakeApiClient> open(
    WidgetTester tester, {
    Duration life = const Duration(minutes: 10),
    bool setup = true,
  }) async {
    now = start;
    made = 0;
    continued = 0;
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/devices/pair': (_) => {
            'code': '10000${made++}',
            'expiresAt': now.add(life).toUtc().toIso8601String(),
          },
      for (var i = 0; i < 9; i++) 'GET /v1/devices/pair/10000$i/claim': (_) => claim,
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PairP05Screen(
          childId: 'child-1',
          childName: 'Alex',
          clock: () => now,
          continueByItself: setup,
          onContinue: () => continued++,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    return api;
  }

  Future<void> later(WidgetTester tester, Duration d) async {
    now = now.add(d);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
  }

  Future<void> close(WidgetTester tester) => tester.pumpWidget(const SizedBox());

  setUp(() => claim = {'status': 'waiting'});

  testWidgets('1: a refusal in the last seconds counts as run out, so a fresh code comes', (tester) async {
    await open(tester);
    claim = const FakeHttpError(404);
    await later(tester, const Duration(minutes: 9, seconds: 50));
    expect(made, 2);
    await close(tester);
  });

  testWidgets('2: a code the server refuses early is not replaced by itself, not even later', (tester) async {
    await open(tester);
    claim = const FakeHttpError(404);
    await later(tester, const Duration(minutes: 6));
    expect(find.text('Code expired'), findsOneWidget);
    await later(tester, const Duration(minutes: 6));
    expect(made, 1);
    await close(tester);
  });

  testWidgets('3: no new code while OSRA is in the background; one on return', (tester) async {
    await open(tester);
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    for (final s in const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await later(tester, const Duration(minutes: 30));
    expect(made, 1);
    for (final s in const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump(const Duration(milliseconds: 50));
    expect(made, 2);
    await close(tester);
  });

  testWidgets('4: a phone clock that runs fast does not ask for code after code', (tester) async {
    await open(tester, life: const Duration(seconds: 20));
    await later(tester, const Duration(seconds: 30));
    await later(tester, const Duration(seconds: 30));
    expect(made, 1);
    expect(find.text('Code expired'), findsOneWidget);
    expect(find.byKey(const ValueKey('p05NewCodeButton')), findsOneWidget);
    await close(tester);
  });

  testWidgets('5: in setup "Phone connected" goes on by itself, once', (tester) async {
    await open(tester);
    claim = {'status': 'paired', 'claimId': 'c', 'deviceName': 'Phone'};
    await later(tester, const Duration(seconds: 2));
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
    expect(continued, 0, reason: 'the parent sees that it worked first');
    await tester.pump(const Duration(seconds: 3));
    expect(continued, 1);
    await tester.pump(const Duration(seconds: 5));
    expect(continued, 1);
    await close(tester);
  });

  testWidgets('6: outside setup the parent leaves with Continue', (tester) async {
    await open(tester, setup: false);
    claim = {'status': 'paired', 'claimId': 'c', 'deviceName': 'Phone'};
    await later(tester, const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 5));
    expect(continued, 0);
    await tester.tap(find.byKey(const ValueKey('p05ContinueButton')));
    expect(continued, 1);
    await close(tester);
  });
}
