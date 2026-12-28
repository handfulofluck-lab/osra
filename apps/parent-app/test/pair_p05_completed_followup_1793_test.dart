import 'dart:async';

import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_qr_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/pairing_session_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';

/// Completed-result checks for P-05 (#1793): covers a completed result with a
/// synthetic delayed read arriving afterwards. Separate from pending/approved
/// recovery and layout.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  const code = '482913';
  final start = DateTime(2026, 11, 26, 17, 45);

  ({FakeApiClient api, void Function(String) setStage, void Function(bool) setDeferNext, Completer<Object?> gate, List<int> continueTaps}) build({
    required Completer<Object?> gate,
  }) {
    var stage = 'pending';
    var deferNext = false;
    final continueTaps = <int>[];
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/devices/pair': (_) => {
            'code': code,
            'expiresAt':
                start.add(const Duration(minutes: 10)).toUtc().toIso8601String(),
          },
      'GET /v1/devices/pair/$code/claim': (_) {
        if (deferNext) {
          deferNext = false;
          return FakeDeferred(gate.future);
        }
        return {
          'claimId': 'claim-1',
          'status': stage,
          'deviceName': "Sam's phone",
          if (stage == 'paired') 'deviceId': 'dev-1',
        };
      },
      'POST /v1/devices/pair/claims/claim-1/approve': (_) => {'ok': true},
      'POST /v1/devices/pair/claims/claim-1/deny': (_) => {'ok': true},
    });
    return (
      api: api,
      setStage: (s) => stage = s,
      setDeferNext: (d) => deferNext = d,
      gate: gate,
      continueTaps: continueTaps,
    );
  }

  int claimReads(FakeApiClient api) => api.requests
      .where((r) => r.method == 'GET' && r.path == '/v1/devices/pair/$code/claim')
      .length;

  Future<({ProviderContainer container, FakeApiClient api, void Function(String) setStage, void Function(bool) setDeferNext, void Function(DateTime) setNow, List<int> continueTaps})>
      pumpToApprovedWithSlowPoll(WidgetTester tester, Completer<Object?> gate) async {
    final h = build(gate: gate);
    var now = start;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(h.api),
        p05PairEnabledProvider.overrideWithValue(true),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: PairingQrScreen(
          childId: 'child-1',
          childName: 'Alex',
          clock: () => now,
          onContinue: () => h.continueTaps.add(1),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05ConfirmDeviceCard')), findsOneWidget);
    h.setStage('approved');
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('p05ConfirmLinkButton')), 200);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05ConfirmLinkButton')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05ApprovedCard')), findsOneWidget);

    // Start a slow claim poll that will resolve after the completed result.
    h.setDeferNext(true);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));

    final container =
        ProviderScope.containerOf(tester.element(find.byType(PairingQrScreen)));
    return (
      container: container,
      api: h.api,
      setStage: h.setStage,
      setDeferNext: h.setDeferNext,
      setNow: (d) => now = d,
      continueTaps: h.continueTaps,
    );
  }

  for (final late in <String, Object? Function()>{
    'stale denied response': () => {
          'claimId': 'claim-1',
          'status': 'denied',
          'deviceName': "Sam's phone",
        },
    'late transport error': () => const FakeHttpError(500),
  }.entries) {
    testWidgets(
        'completed result survives a delayed read ($late): Continue, other-attempt session and stopped timers',
        (tester) async {
      final gate = Completer<Object?>();
      final captured = <Timer>[];
      final h = await runZoned(
        () => pumpToApprovedWithSlowPoll(tester, gate),
        zoneSpecification: ZoneSpecification(
          createPeriodicTimer: (self, parent, zone, duration, fn) {
            final timer = parent.createPeriodicTimer(zone, duration, fn);
            if (duration == const Duration(seconds: 2)) captured.add(timer);
            return timer;
          },
        ),
      );
      expect(captured.where((t) => t.isActive), hasLength(1),
          reason: 'one live 2 s claim-poll timer while pairing is active');

      // Home's session now belongs to another pairing attempt.
      h.container.read(activePairingSessionProvider.notifier).state =
          ActivePairingSession(
        code: '999999',
        childId: 'child-1',
        expiresAt: start.add(const Duration(minutes: 10)),
      );

      // Next normal poll returns the completed paired result.
      h.setStage('paired');
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
      expect(find.byKey(const ValueKey('p05ContinueButton')), findsOneWidget);
      expect(
          h.container.read(activePairingSessionProvider)?.code, '999999',
          reason: 'another attempt session must stay intact');

      // Delayed read resolves after completion.
      gate.complete(late.value());
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
      expect(find.byKey(const ValueKey('p05ContinueButton')), findsOneWidget);
      expect(find.byKey(const ValueKey('p05DeniedCard')), findsNothing);
      expect(find.byKey(const ValueKey('p05PollErrorCard')), findsNothing);
      expect(find.text('Code expired'), findsNothing);
      expect(
          h.container.read(activePairingSessionProvider)?.code, '999999');

      // Both timers stop on the completed result: an elapsed second causes no
      // rebuild of the completed card (identical Text widget instance).
      final connectedBefore =
          tester.widget<Text>(find.text('Phone connected.'));
      final readsBeforeTimerCheck = claimReads(h.api);
      await tester.pump(const Duration(seconds: 1));
      final connectedAfter =
          tester.widget<Text>(find.text('Phone connected.'));
      expect(identical(connectedBefore, connectedAfter), isTrue,
          reason: 'countdown timer must stop on completion (no rebuild after 1 s)');
      // Claim timer stops independently: no claim read over further elapsed time.
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 2));
      expect(claimReads(h.api), readsBeforeTimerCheck,
          reason: 'claim timer must stop on completion (no further claim reads)');
      expect(captured.single.isActive, isFalse,
          reason: '2 s claim-poll timer must be cancelled on completion, not merely left waking');

      // Continue survives and works, and the callback is really invoked.
      await tester.tap(find.byKey(const ValueKey('p05ContinueButton')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
      expect(find.byKey(const ValueKey('p05ContinueButton')), findsOneWidget);
      expect(h.continueTaps.length, 1,
          reason: 'Continue callback must be invoked exactly once on tap');

      // Terminal status is enough past local expiry: no tick, no new claim
      // read, no expired text and no old error resurfacing.
      h.setNow(start.add(const Duration(seconds: 603)));
      final readsAtCompletion = claimReads(h.api);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
      expect(find.byKey(const ValueKey('p05ContinueButton')), findsOneWidget);
      expect(find.text('Code expired'), findsNothing);
      expect(find.textContaining('Waiting for'), findsNothing);
      expect(find.byKey(const ValueKey('p05PollErrorCard')), findsNothing);
      expect(find.byKey(const ValueKey('p05DeniedCard')), findsNothing);
      expect(claimReads(h.api), readsAtCompletion,
          reason: 'completed result needs no further claim reads');
    });
  }

  testWidgets(
      'control: paired clears the session only when it still belongs to this code',
      (tester) async {
    final gate = Completer<Object?>();
    final h = await pumpToApprovedWithSlowPoll(tester, gate);
    // This screen's own session was set on generation; paired must clear it.
    expect(h.container.read(activePairingSessionProvider)?.code, code);
    h.setStage('paired');
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
    expect(h.container.read(activePairingSessionProvider), isNull);
    gate.complete(const FakeHttpError(500));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
  });
}
