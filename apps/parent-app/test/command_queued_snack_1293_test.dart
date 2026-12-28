import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/command_queued_snack.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #1293: the "queued, not confirmed yet" snackbar must not keep saying so after the phone has acted.
///
/// Mutants, each failing the row named beside it:
/// - Show a plain `Text(l10n.commandQueued(...))` again (never follows the command): rows 1 and 3.
/// - Treat `delivered` as confirmed: row 2 (#969: never say done before the ack).
/// - Match the newest command of any id instead of the one this snackbar was shown for: row 4.
/// - Drop the `failed` branch: row 3.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final l10n = lookupAppLocalizations(const Locale('en'));
  const queued = 'Lock queued for Pixel 7a — the device has not confirmed it yet.';
  final sentAt = DateTime.utc(2026, 12, 11, 14);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> flushFakeHttp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// The child page with a Lock that queues `cmd-1`; [status] is what the history says about it.
  Future<({FakeApiClient api, void Function(String) setStatus})> pumpAndLock(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    var status = 'pending';
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/devices/dev-1/command': (_) => {'published': true, 'status': 'pending', 'id': 'cmd-1'},
      'GET /v1/devices/dev-1/commands/history': (_) => {
            'items': [
              commandJson('cmd-1', 'lock', status, sentAt),
              // An older, already confirmed Lock: it must never answer for the new one.
              commandJson('cmd-0', 'lock', 'acked', sentAt.subtract(const Duration(hours: 1))),
            ],
          },
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('deviceAction-lock-dev-1')));
    await tester.tap(find.byKey(const ValueKey('deviceAction-lock-dev-1')));
    await flushFakeHttp(tester);
    return (api: api, setStatus: (String s) => status = s);
  }

  /// What the realtime `command_delivered` / `command_acked` frame does: the history is refetched.
  Future<void> historyRefreshed(WidgetTester tester) async {
    ProviderScope.containerOf(tester.element(find.byType(ChildDetailScreen)))
        .invalidate(deviceCommandHistoryProvider('dev-1'));
    await flushFakeHttp(tester);
  }

  testWidgets('#1293 1: the queued snackbar turns into Confirmed by device when the phone acks', (tester) async {
    final page = await pumpAndLock(tester);
    expect(find.descendant(of: find.byType(SnackBar), matching: find.text(queued)), findsOneWidget);
    expect(find.byKey(const ValueKey('commandSnackConfirmed')), findsNothing);

    page.setStatus('acked');
    await historyRefreshed(tester);

    expect(find.descendant(of: find.byType(SnackBar), matching: find.text(l10n.statusConfirmed)), findsOneWidget);
    expect(find.textContaining('has not confirmed it yet'), findsNothing,
        reason: 'a parent looking at a locked phone must not read "not confirmed"');
  });

  testWidgets('#1293 2: delivered is not confirmed, so the snackbar still says queued', (tester) async {
    final page = await pumpAndLock(tester);
    page.setStatus('delivered');
    await historyRefreshed(tester);

    expect(find.descendant(of: find.byType(SnackBar), matching: find.text(queued)), findsOneWidget);
    expect(find.byKey(const ValueKey('commandSnackConfirmed')), findsNothing);
  });

  testWidgets('#1293 3: a command the phone refuses reads as a failure, not as queued', (tester) async {
    final page = await pumpAndLock(tester);
    page.setStatus('failed');
    await historyRefreshed(tester);

    expect(
      find.descendant(of: find.byType(SnackBar), matching: find.text(l10n.deviceControlFailed)),
      findsOneWidget,
    );
    expect(find.textContaining('has not confirmed it yet'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('commandSnackFailed')),
        matching: find.byIcon(Icons.error_outline),
      ),
      findsOneWidget,
    );
  });

  testWidgets('#1293 4: an older confirmed command never confirms the new one', (tester) async {
    await pumpAndLock(tester);
    // cmd-0 (acked, an hour old) is in the history from the start; cmd-1 is still pending.
    await historyRefreshed(tester);

    expect(find.descendant(of: find.byType(SnackBar), matching: find.text(queued)), findsOneWidget);
    expect(find.byKey(const ValueKey('commandSnackConfirmed')), findsNothing);
  });

  // UI/UX Bureau: it stays up until the ack or about 30 s, then leaves on its own; never a stuck snackbar.
  // Mutants: a 4 s duration fails the first half; no duration cap (or days) fails the second.
  testWidgets('#1293 6: with no answer from the phone it waits 30 s, then dismisses by itself', (tester) async {
    await pumpAndLock(tester);
    await tester.pump(const Duration(seconds: 10));
    expect(find.descendant(of: find.byType(SnackBar), matching: find.text(queued)), findsOneWidget,
        reason: 'still waiting for the phone after 10 s');

    await tester.pump(const Duration(seconds: 25));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  // Mutant: drop the linger timer and the confirmed snackbar sits for the rest of the 30 s.
  testWidgets('#1293 7: once confirmed it stays readable for 4 s, then dismisses', (tester) async {
    final page = await pumpAndLock(tester);
    page.setStatus('acked');
    await historyRefreshed(tester);
    expect(find.byKey(const ValueKey('commandSnackConfirmed')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('commandSnackConfirmed')),
        matching: find.byIcon(Icons.check_circle_outline),
      ),
      findsOneWidget,
    );

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  test('#1293 5: commandIdOf reads only a real id', () {
    expect(CommandQueuedSnackText.commandIdOf({'status': 'pending', 'id': 'cmd-1'}), 'cmd-1');
    expect(CommandQueuedSnackText.commandIdOf({'ok': true}), isNull);
    expect(CommandQueuedSnackText.commandIdOf({'id': ''}), isNull);
    expect(CommandQueuedSnackText.commandIdOf({'id': 7}), isNull);
    expect(CommandQueuedSnackText.commandIdOf(null), isNull);
  });
}
