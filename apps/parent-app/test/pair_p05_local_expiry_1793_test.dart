import 'dart:async';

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

/// Regression for the P-05 local-expiry boundary (#1793): a paired result
/// available shortly before local expiry with the next poll landing at expiry.
///
/// Synthetic widget observations only with a fake API and injected clock.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  const code = '482913';

  int claimReads(FakeApiClient api) => api.requests
      .where((r) => r.method == 'GET' && r.path == '/v1/devices/pair/$code/claim')
      .length;

  int pairCreates(FakeApiClient api) => api.requests
      .where((r) => r.method == 'POST' && r.path == '/v1/devices/pair')
      .length;

  int approveCalls(FakeApiClient api) => api.requests
      .where((r) =>
          r.method == 'POST' &&
          r.path == '/v1/devices/pair/claims/claim-1/approve')
      .length;

  Future<({FakeApiClient api, void Function(String) setStage})>
      pumpApproved({
    required WidgetTester tester,
    required DateTime start,
    required Duration ttl,
    required DateTime Function() clock,
  }) async {
    var stage = 'pending';
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/devices/pair': (_) => {
            'code': code,
            'expiresAt': start.add(ttl).toUtc().toIso8601String(),
          },
      'GET /v1/devices/pair/$code/claim': (_) => {
            'claimId': 'claim-1',
            'status': stage,
            'model': 'Pixel 8',
            'deviceName': "Sam's phone",
            'dataCleared': false,
          },
      'POST /v1/devices/pair/claims/claim-1/approve': (_) => {'ok': true},
      'POST /v1/devices/pair/claims/claim-1/deny': (_) => {'ok': true},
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
          clock: clock,
          onContinue: () {},
          onSkip: () {},
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05QrCodeCard')), findsOneWidget);

    // First poll: pending claim -> Confirm card.
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05ConfirmDeviceCard')), findsOneWidget);

    // Real Allow action.
    stage = 'approved';
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('p05ConfirmLinkButton')), 200);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05ConfirmLinkButton')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));

    expect(approveCalls(api), 1);
    expect(find.byKey(const ValueKey('p05ApprovedCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsNothing);

    return (api: api, setStage: (s) => stage = s);
  }

  testWidgets(
      'control: paired result at 598 s of a 600 s code shows Phone connected',
      (tester) async {
    final start = DateTime(2026, 11, 26, 17, 45);
    const ttl = Duration(minutes: 10);
    var now = start;
    final harness = await pumpApproved(
      tester: tester,
      start: start,
      ttl: ttl,
      clock: () => now,
    );
    final api = harness.api;

    // Move the injected clock to 598 s and make the completed result available.
    now = start.add(const Duration(seconds: 598));
    harness.setStage('paired');
    final readsBefore = claimReads(api);

    // Next 2 s poll runs with 2 s still remaining: it reads once and shows Connected.
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));

    expect(claimReads(api), readsBefore + 1,
        reason: 'before local expiry polling must still read the claim');
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ContinueButton')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ApprovedCard')), findsNothing);
    expect(pairCreates(api), 1, reason: 'no automatic new code');
    expect(approveCalls(api), 1);
  });

  testWidgets(
      'local expiry stops polling: paired result ready at 599 s with next poll at 600 s must not leave the approved waiting card up',
      (tester) async {
    final start = DateTime(2026, 11, 26, 17, 45);
    const ttl = Duration(minutes: 10);
    var now = start;
    // A clock closure that reads the mutable `now` below.
    var stage = 'pending';
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/devices/pair': (_) => {
            'code': code,
            'expiresAt': start.add(ttl).toUtc().toIso8601String(),
          },
      'GET /v1/devices/pair/$code/claim': (_) => {
            'claimId': 'claim-1',
            'status': stage,
            'model': 'Pixel 8',
            'deviceName': "Sam's phone",
            'dataCleared': false,
          },
      'POST /v1/devices/pair/claims/claim-1/approve': (_) => {'ok': true},
      'POST /v1/devices/pair/claims/claim-1/deny': (_) => {'ok': true},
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
          onContinue: () {},
          onSkip: () {},
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Poll 1: pending claim, then real Allow.
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05ConfirmDeviceCard')), findsOneWidget);
    stage = 'approved';
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('p05ConfirmLinkButton')), 200);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05ConfirmLinkButton')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(approveCalls(api), 1);
    expect(find.byKey(const ValueKey('p05ApprovedCard')), findsOneWidget);

    // Poll at 4 s still sees approved while polling is active: waiting card is
    // honest here and the claim is read again.
    final readsWhileActive = claimReads(api);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    expect(claimReads(api), readsWhileActive + 1,
        reason: 'while unexpired the poll continues');
    expect(find.byKey(const ValueKey('p05ApprovedCard')), findsOneWidget);
    expect(find.text('Allowed. The phone is finishing pairing…'),
        findsOneWidget);

    // Paired result becomes available shortly before local expiry (at 599 s),
    // and the next poll timer tick lands at expiry (600 s).
    now = start.add(const Duration(seconds: 599));
    stage = 'paired';
    final readsBeforeExpiry = claimReads(api);
    now = start.add(const Duration(seconds: 600));

    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));

    // Polling has stopped at local expiry: no claim read was issued at 600 s.
    expect(claimReads(api), readsBeforeExpiry,
        reason: 'local expiry stops the claim poll before the timer tick reads');
    expect(find.text('Code expired'), findsOneWidget);
    expect(pairCreates(api), 1,
        reason: 'expiry must not mint a new code automatically');
    expect(find.byKey(const ValueKey('p05NewCodeButton')), findsOneWidget);

    // The screen must not tell the parent to keep waiting once polling stopped.
    expect(find.byKey(const ValueKey('p05ApprovedCard')), findsNothing,
        reason:
            'approved waiting card must not stay up when polling has stopped at local expiry');
    expect(find.text('Allowed. The phone is finishing pairing…'), findsNothing,
        reason: 'do not tell a parent to wait when polling has stopped');
    expect(find.byKey(const ValueKey('p05WaitingLine')), findsNothing);
    expect(find.textContaining('Waiting for'), findsNothing);

    // No automatic new code is minted, and later ticks stay silent.
    expect(pairCreates(api), 1, reason: 'expiry must not mint a new code automatically');
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    expect(pairCreates(api), 1);
    expect(claimReads(api), readsBeforeExpiry);
  });

  testWidgets('waiting state at expiry: no phone has asked, so a fresh code replaces the old one by itself',
      (tester) async {
    final start = DateTime(2026, 11, 26, 17, 45);
    var now = start;
    var made = 0;
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/devices/pair': (_) => {
            'code': made++ == 0 ? code : '730164',
            'expiresAt':
                now.add(const Duration(minutes: 10)).toUtc().toIso8601String(),
          },
      'GET /v1/devices/pair/$code/claim': (_) => {'status': 'waiting'},
      'GET /v1/devices/pair/730164/claim': (_) => {'status': 'waiting'},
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
          onContinue: () {},
          onSkip: () {},
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05WaitingLine')), findsOneWidget);

    now = start.add(const Duration(seconds: 600));
    final readsBefore = claimReads(api);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));

    // Karim, 24 Dec 2026: the code renews itself while its page is open, because the child's phone needs
    // its permissions first and that can take longer than one code lives.
    expect(claimReads(api), readsBefore + 1,
        reason: 'one last look: a phone may have asked after the last poll');
    expect(pairCreates(api), 2);
    expect(find.text('Code expired'), findsNothing);
    expect(find.textContaining('730'), findsOneWidget);
    expect(find.byKey(const ValueKey('p05WaitingLine')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05NewCodeButton')), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(pairCreates(api), 2, reason: 'one fresh code, not one after another');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('pending state at expiry: polling stops, no approved spinner or waiting line, expired recovery stays',
      (tester) async {
    final start = DateTime(2026, 11, 26, 17, 45);
    var now = start;
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/devices/pair': (_) => {
            'code': code,
            'expiresAt':
                start.add(const Duration(minutes: 10)).toUtc().toIso8601String(),
          },
      'GET /v1/devices/pair/$code/claim': (_) => {
            'claimId': 'claim-1',
            'status': 'pending',
            'deviceName': "Sam's phone",
            'dataCleared': false,
          },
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
          onContinue: () {},
          onSkip: () {},
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05ConfirmDeviceCard')), findsOneWidget);
    // Before expiry the pending decision card and both actions are valid.
    expect(find.byKey(const ValueKey('p05ConfirmLinkButton')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05DeclineButton')), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('p05ConfirmLinkButton')))
            .onPressed,
        isNotNull);
    expect(
        tester
            .widget<OutlinedButton>(
                find.byKey(const ValueKey('p05DeclineButton')))
            .onPressed,
        isNotNull);

    now = start.add(const Duration(seconds: 600));
    final readsBefore = claimReads(api);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));

    expect(claimReads(api), readsBefore);
    expect(find.text('Code expired'), findsOneWidget);
    expect(find.byKey(const ValueKey('p05NewCodeButton')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ApprovedCard')), findsNothing);
    expect(find.byKey(const ValueKey('p05WaitingLine')), findsNothing);
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsNothing);
    expect(find.byKey(const ValueKey('p05ConfirmDeviceCard')), findsNothing,
        reason: 'pending decision card must hide when expired');
    expect(find.byKey(const ValueKey('p05ConfirmLinkButton')), findsNothing,
        reason: 'Allow action must not stay on screen when expired');
    expect(find.byKey(const ValueKey('p05DeclineButton')), findsNothing,
        reason: 'Decline action must not stay on screen when expired');
    expect(pairCreates(api), 1);
  });

  testWidgets(
      'control: pending decision before expiry keeps both actions valid and Allow sends one decision',
      (tester) async {
    final start = DateTime(2026, 11, 26, 17, 45);
    var now = start;
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/devices/pair': (_) => {
            'code': code,
            'expiresAt':
                start.add(const Duration(minutes: 10)).toUtc().toIso8601String(),
          },
      'GET /v1/devices/pair/$code/claim': (_) => {
            'claimId': 'claim-1',
            'status': 'pending',
            'deviceName': "Sam's phone",
            'dataCleared': false,
          },
      'POST /v1/devices/pair/claims/claim-1/approve': (_) => {'ok': true},
      'POST /v1/devices/pair/claims/claim-1/deny': (_) => {'ok': true},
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
          onContinue: () {},
          onSkip: () {},
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));

    now = start.add(const Duration(seconds: 598));
    expect(find.byKey(const ValueKey('p05ConfirmDeviceCard')), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('p05ConfirmLinkButton')))
            .onPressed,
        isNotNull);
    expect(
        tester
            .widget<OutlinedButton>(
                find.byKey(const ValueKey('p05DeclineButton')))
            .onPressed,
        isNotNull);
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('p05ConfirmLinkButton')), 200);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05ConfirmLinkButton')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(approveCalls(api), 1);
    expect(find.byKey(const ValueKey('p05ApprovedCard')), findsOneWidget);
  });

  testWidgets('final in-flight read across expiry preserves a paired result and hides the spent code card',
      (tester) async {
    final start = DateTime(2026, 11, 26, 17, 45);
    var now = start;
    var stage = 'pending';
    var deferNext = false;
    final gate = Completer<Object?>();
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
          'dataCleared': false,
        };
      },
      'POST /v1/devices/pair/claims/claim-1/approve': (_) => {'ok': true},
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
          onContinue: () {},
          onSkip: () {},
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    stage = 'approved';
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('p05ConfirmLinkButton')), 200);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05ConfirmLinkButton')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05ApprovedCard')), findsOneWidget);

    // A poll starts before expiry and is still in flight when local expiry lands.
    now = start.add(const Duration(seconds: 598));
    stage = 'paired';
    deferNext = true;
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsNothing);

    now = start.add(const Duration(seconds: 600));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Code expired'), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ApprovedCard')), findsNothing,
        reason: 'approved spinner retires when expiry stops polling');

    // The final in-flight read resolves paired: valid result is preserved.
    gate.complete({
      'claimId': 'claim-1',
      'status': 'paired',
      'deviceName': "Sam's phone",
      'deviceId': 'dev-1',
    });
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ContinueButton')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05QrCodeCard')), findsNothing,
        reason: 'spent pairing code card hides once paired');
    expect(find.text('Code expired'), findsNothing);
    expect(pairCreates(api), 1);
  });

  testWidgets(
      'paired at 40 s with deviceId: success hides the spent code card and no Code expired appears even at 603 s',
      (tester) async {
    final start = DateTime(2026, 11, 26, 17, 45);
    var now = start;
    var stage = 'pending';
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/devices/pair': (_) => {
            'code': code,
            'expiresAt':
                start.add(const Duration(minutes: 10)).toUtc().toIso8601String(),
          },
      'GET /v1/devices/pair/$code/claim': (_) => {
            'claimId': 'claim-1',
            'status': stage,
            'deviceName': "Sam's phone",
            'deviceId': stage == 'paired' ? 'dev-1' : null,
          },
      'POST /v1/devices/pair/claims/claim-1/approve': (_) => {'ok': true},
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
          onContinue: () {},
          onSkip: () {},
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    stage = 'approved';
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('p05ConfirmLinkButton')), 200);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05ConfirmLinkButton')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));

    // Paired result at 40 s.
    now = start.add(const Duration(seconds: 40));
    stage = 'paired';
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ContinueButton')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05QrCodeCard')), findsNothing,
        reason: 'the spent pairing code card must hide once paired');
    expect(find.byKey(const ValueKey('p05NewCodeButton')), findsNothing,
        reason: 'New code is not offered alongside a completed pairing');
    expect(find.text('Code expired'), findsNothing);
    expect(pairCreates(api), 1);

    // 603 s: the success screen must still carry no expired text or code card.
    now = start.add(const Duration(seconds: 603));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ContinueButton')), findsOneWidget);
    expect(find.text('Code expired'), findsNothing);
    expect(find.byKey(const ValueKey('p05QrCodeCard')), findsNothing);
    expect(pairCreates(api), 1);
  });
}
