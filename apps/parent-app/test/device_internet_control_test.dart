import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #1305 work item 2: the device card's internet control reaches one handset, not the family.
///
/// Before this row the card could only pause the internet for every device of the child, so a
/// parent could not cut one phone's network and leave the others online. The control follows the
/// same server-confirmed rule as the device pause: the label flips only on an `acked` command and a
/// queued one says so instead of looking idle.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<FakeApiClient> pump(
      WidgetTester tester, List<Map<String, dynamic>> items) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/devices/dev-1/commands/history': (_) => {'items': items},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  testWidgets('the device card offers Pause internet for this handset only',
      (tester) async {
    final api = await pump(tester, const []);

    final button = find.byKey(const ValueKey('deviceAction-pause_internet-dev-1'));
    expect(button, findsOneWidget,
        reason: 'a parent must be able to cut one phone without cutting the family');
    expect(
        find.descendant(of: button, matching: find.text('Pause internet')),
        findsOneWidget);

    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();

    final posts = api.calls('POST', '/v1/devices/dev-1/command');
    expect(posts, hasLength(1),
        reason: 'the per-device control posts the device command, not the child control');
    expect(posts.single.body['command'], 'pause_internet');

    // Run out the snackbar so no timer is left pending at test end.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('an acknowledged pause_internet flips the control to Resume internet',
      (tester) async {
    await pump(tester, [
      commandJson('c1', 'pause_internet', 'acked', DateTime.now()),
    ]);

    expect(find.byKey(const ValueKey('deviceAction-resume_internet-dev-1')),
        findsOneWidget,
        reason: 'the server confirmed this handset is offline; the control must offer the way back');
    expect(find.byKey(const ValueKey('deviceAction-pause_internet-dev-1')),
        findsNothing,
        reason: 'never show both Pause and Resume internet at once');
  });

  testWidgets('a queued pause_internet is shown as waiting and sends nothing',
      (tester) async {
    final api = await pump(tester, [
      commandJson('c2', 'pause_internet', 'pending', DateTime.now()),
    ]);

    expect(find.byKey(const ValueKey('internetControlPending-pause_internet')),
        findsOneWidget,
        reason: 'the POST only queued the command; the phone has not confirmed it');

    final button = find.byKey(const ValueKey('deviceAction-pause_internet-dev-1'));
    // #1317 review (Codex): the waiting control keeps the internet wording; "Pausing device…"
    // would misname an internet-only action as a whole-phone lock.
    expect(find.descendant(of: button, matching: find.text('Pause internet')),
        findsOneWidget);
    expect(find.text('Pausing…'), findsNothing,
        reason: 'the generic device-pause wording would misname an internet-only action');
    expect(tester.widget<FilledButton>(button).onPressed, isNull,
        reason: 'a waiting command disables the control instead of queueing a second one');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(api.calls('POST', '/v1/devices/dev-1/command'), isEmpty,
        reason: 'a waiting command disables the control instead of queueing a second one');
  });

  testWidgets('a newer resume_internet outvotes an older acknowledged pause',
      (tester) async {
    final now = DateTime.now();
    await pump(tester, [
      commandJson('c3', 'pause_internet', 'acked',
          now.subtract(const Duration(minutes: 5))),
      commandJson('c4', 'resume_internet', 'acked', now),
    ]);

    expect(find.byKey(const ValueKey('deviceAction-pause_internet-dev-1')),
        findsOneWidget,
        reason: 'the newest acknowledged command decides the label, not the oldest');
    expect(find.byKey(const ValueKey('deviceAction-resume_internet-dev-1')),
        findsNothing);
  });

  testWidgets('a device pause does not move the internet control',
      (tester) async {
    await pump(tester, [
      commandJson('c5', 'pause', 'acked', DateTime.now()),
    ]);

    expect(find.byKey(const ValueKey('deviceAction-pause_internet-dev-1')),
        findsOneWidget,
        reason: 'pausing the screen must not claim the internet was paused');
    expect(find.byKey(const ValueKey('deviceAction-resume_internet-dev-1')),
        findsNothing);
  });
}
