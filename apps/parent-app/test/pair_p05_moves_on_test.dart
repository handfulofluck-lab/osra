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
/// - Move the 30 seconds at the end of a code → rows 7 and 8; move the five-minute floor → rows 9 and 10.
/// - Renew under another page, or not at all once it is closed → rows 11 and 12.
/// - Replace the code without the last look, or ignore its answer → rows 13 to 15.
/// - Never stop → row 16.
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
      'POST /v1/devices/pair/claims/c/approve': (_) => {'ok': true},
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

  int reads(FakeApiClient api) =>
      api.requests.where((r) => r.method == 'GET' && r.path.endsWith('/claim')).length;

  const asked = {'status': 'pending', 'claimId': 'c', 'deviceName': 'Phone'};
  final confirmCard = find.byKey(const ValueKey('p05ConfirmDeviceCard'));

  testWidgets('7: refused with exactly 30 seconds left counts as run out', (tester) async {
    await open(tester);
    claim = const FakeHttpError(404);
    await later(tester, const Duration(minutes: 9, seconds: 30));
    expect(made, 2);
    await close(tester);
  });

  testWidgets('8: refused with 31 seconds left is an early refusal', (tester) async {
    await open(tester);
    claim = const FakeHttpError(404);
    await later(tester, const Duration(minutes: 9, seconds: 29));
    expect(made, 1);
    expect(find.text('Code expired'), findsOneWidget);
    await close(tester);
  });

  testWidgets('9: a code that lived just under five minutes is not replaced', (tester) async {
    const life = Duration(minutes: 4, seconds: 59);
    await open(tester, life: life);
    await later(tester, life);
    expect(made, 1);
    expect(find.text('Code expired'), findsOneWidget);
    await close(tester);
  });

  testWidgets('10: a code that lived exactly five minutes is replaced', (tester) async {
    const life = Duration(minutes: 5);
    await open(tester, life: life);
    await later(tester, life);
    expect(made, 2);
    await close(tester);
  });

  void cover(WidgetTester tester) {
    tester.state<NavigatorState>(find.byType(Navigator)).push(
        MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('on top'))));
  }

  Future<void> uncover(WidgetTester tester) async {
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('11: no new code under another page; one when that page is closed', (tester) async {
    await open(tester);
    cover(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await later(tester, const Duration(minutes: 11));
    await later(tester, const Duration(minutes: 11));
    expect(made, 1);
    await uncover(tester);
    expect(made, 2);
    await later(tester, const Duration(seconds: 5));
    expect(made, 2);
    await close(tester);
  });

  testWidgets('12: the page is closed and OSRA returns at the same moment: still one code', (tester) async {
    await open(tester);
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    cover(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    for (final s in const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await later(tester, const Duration(minutes: 11));
    for (final s in const [AppLifecycleState.hidden, AppLifecycleState.inactive]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 50));
    expect(made, 2);
    await close(tester);
  });

  testWidgets('13: a phone that asked in the last second is shown and can be allowed', (tester) async {
    final api = await open(tester);
    await later(tester, const Duration(minutes: 9, seconds: 58));
    final before = reads(api);
    claim = asked;
    now = start.add(const Duration(minutes: 10));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 50));
    expect(reads(api), before + 1, reason: 'one last look at the old code');
    expect(made, 1);
    expect(confirmCard, findsOneWidget);
    expect(find.byKey(const ValueKey('p05QrImage')), findsNothing, reason: 'no other phone can start with it');

    final allow = find.byKey(const ValueKey('p05ConfirmLinkButton'));
    await tester.ensureVisible(allow);
    await tester.pump();
    await tester.tap(allow);
    await tester.pump(const Duration(milliseconds: 50));
    claim = {...asked, 'status': 'paired'};
    await later(tester, const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
    expect(made, 1);
    await close(tester);
  });

  testWidgets('14: once the server drops that late request, the page says Code expired', (tester) async {
    await open(tester);
    await later(tester, const Duration(minutes: 9, seconds: 58));
    claim = asked;
    await later(tester, const Duration(seconds: 2));
    expect(confirmCard, findsOneWidget);
    claim = const FakeHttpError(404);
    await later(tester, const Duration(seconds: 2));
    expect(confirmCard, findsNothing);
    expect(find.text('Code expired'), findsOneWidget);
    expect(made, 1);
    await close(tester);
  });

  testWidgets('15: when the last look fails, no phone is hidden behind a new code', (tester) async {
    await open(tester);
    claim = const FakeHttpError(503);
    await later(tester, const Duration(minutes: 10));
    expect(made, 1);
    expect(find.text('Code expired'), findsOneWidget);
    await close(tester);
  });

  testWidgets('16: the seventh code does not come by itself; New code starts again', (tester) async {
    await open(tester);
    for (var i = 0; i < 8; i++) {
      await later(tester, const Duration(minutes: 10));
    }
    expect(made, kPairCodesInARow);
    expect(find.text('Code expired'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('p05NewCodeButton')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(made, 7);
    await later(tester, const Duration(minutes: 10));
    expect(made, 8);
    await close(tester);
  });
}
