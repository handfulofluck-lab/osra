import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #969: a parent tapped Resume expecting apps to work again and nothing happened, because the row never said
/// which control reaches how far and never showed that a request was still waiting on the phone.
///
/// This row pins the second half only: while the newest command of a type is queued and the handset has not
/// confirmed it, that control must say so instead of looking idle. The labels themselves are the Bureaus' and
/// are not changed here.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pump(WidgetTester tester, Map<String, dynamic> history) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/devices/dev-1/commands/history': (_) => history,
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();
  }

  Map<String, dynamic> history(List<Map<String, dynamic>> items) => {'items': items};

  // #1317 review (Claude's 12:20 placement ruling): the card carries no Pause/Resume device control —
  // that pair sent a whole-phone block under a word now reserved for the internet — and no child-wide
  // internet action. One Lock/Unlock pair and one per-device internet control remain.
  testWidgets('the card offers one Lock/Unlock pair and no Pause device control', (tester) async {
    await pump(tester, history(const []));

    expect(find.text('Lock'), findsOneWidget);
    expect(find.text('Unlock'), findsOneWidget);
    expect(find.text('Pause device'), findsNothing,
        reason: 'the pause word belongs to the internet action only');
    expect(find.text('Resume device'), findsNothing);
    expect(find.byKey(const ValueKey('deviceAction-pause-dev-1')), findsNothing);
    expect(find.byKey(const ValueKey('deviceAction-resume-dev-1')), findsNothing);
    expect(find.byKey(const ValueKey('deviceAction-pauseFullRow-dev-1')), findsNothing);
    expect(find.byKey(const ValueKey('deviceAction-internet-dev-1')), findsNothing,
        reason: 'the child-wide internet action lives on the home child card, not here');
    expect(find.byKey(const ValueKey('deviceAction-pause_internet-dev-1')), findsOneWidget);
  });

  // #969's scope label, now single-scope: this card reaches one handset only, and the child-wide
  // wording must not appear here at all (#1317 review).
  testWidgets('the card names this device only', (tester) async {
    await pump(tester, history(const []));

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('scopeThisDevice')),
        matching: find.text('This device'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('scopeAllDevices')), findsNothing);
    expect(find.text('All paired devices'), findsNothing);
  });

  // The line, not the tooltip: #974 marked the button with a tooltip, which a parent on a phone never sees.
  // The Bureau's wording names *this* device, so the line is visible on the card (604 `7116638057`).
  testWidgets('a queued per-handset command shows the waiting line naming this device', (tester) async {
    await pump(tester, history([commandJson('c10', 'pause', 'pending', DateTime.now())]));

    expect(find.byKey(const ValueKey('deviceControlPending')), findsOneWidget);
    expect(find.text('Waiting for this device'), findsOneWidget);
    expect(find.byKey(const ValueKey('deviceControlFailed')), findsNothing,
        reason: 'waiting and refused are different sentences');
  });

  testWidgets('a failed per-handset command shows the refusal line', (tester) async {
    await pump(tester, history([commandJson('c11', 'pause', 'failed', DateTime.now())]));

    expect(find.byKey(const ValueKey('deviceControlFailed')), findsOneWidget);
    expect(find.text("This device couldn't apply the change"), findsOneWidget);
    expect(find.byKey(const ValueKey('deviceControlPending')), findsNothing);
  });

  // #1317 review: the internet command is per-device now (the child-wide control is gone), so its
  // waiting state drives the same per-handset line as every other command sent to this handset.
  testWidgets('a queued per-device internet command drives the per-handset line', (tester) async {
    await pump(tester, history([commandJson('c12', 'pause_internet', 'pending', DateTime.now())]));

    expect(find.byKey(const ValueKey('deviceControlPending')), findsOneWidget);
    expect(find.byKey(const ValueKey('deviceControlFailed')), findsNothing);
  });

  testWidgets('an acknowledged command leaves no line on the card', (tester) async {
    await pump(tester, history([commandJson('c13', 'pause', 'acked', DateTime.now())]));

    expect(find.byKey(const ValueKey('deviceControlPending')), findsNothing,
        reason: 'a confirmed command is done; the card should not keep explaining it');
    expect(find.byKey(const ValueKey('deviceControlFailed')), findsNothing);
  });

  // The Arabic half: the four strings are the Bureau's, verbatim, and the labels must render in an Arabic
  // locale with the same meaning as English — a missing catalog entry would show the English fallback.
  testWidgets('the scope labels and the waiting line render in Arabic', (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/devices/dev-1/commands/history': (_) =>
          history([commandJson('c14', 'pause_internet', 'pending', DateTime.now())]),
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(
        const ChildDetailScreen(childId: 'child-1'),
        locale: const Locale('ar'),
        textDirection: TextDirection.rtl,
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('هذا الجهاز'), findsOneWidget);
    expect(find.text('كل الأجهزة المقترنة'), findsNothing,
        reason: 'the child-wide wording is gone from this card');
    expect(find.text('بانتظار تأكيد هذا الجهاز'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: '320 px in Arabic must not overflow');
  });

  group('U60: 2-column tonal device action grid with 48 dp targets (#650, 7119037302)', () {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets('390px @ 200% (${locale.languageCode}): 2-column tonal grid, >=48dp targets, zero overflow',
          (tester) async {
        // Mutant 1: reverting to TextButton.icon fails the FilledButton type assertion.
        // Mutant 2: dropping minimumSize 48dp fails the height >= 48.0 assertion.
        // Mutant 3: reverting to single-column Wrap removes deviceActionGrid2Col.
        tester.view.physicalSize = const Size(390, 1600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/devices/dev-1/commands/history': (_) => history(const []),
        });
        await tester.pumpWidget(ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: MediaQuery(
            data: const MediaQueryData(size: Size(390, 1600), textScaler: TextScaler.linear(2.0)),
            child: localizedTestApp(
              const ChildDetailScreen(childId: 'child-1'),
              locale: locale,
              textDirection: locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr,
            ),
          ),
        ));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('deviceActionGrid2Col')), findsOneWidget);

        const keys = [
          'deviceAction-ring-dev-1',
          'deviceAction-stopRing-dev-1',
          'deviceAction-lock-dev-1',
          'deviceAction-unlock-dev-1',
          'deviceAction-pause_internet-dev-1',
          'deviceAction-history-dev-1',
        ];
        for (final k in keys) {
          final f = find.byKey(ValueKey(k));
          expect(f, findsOneWidget, reason: 'missing tonal button $k');
          expect(tester.widget(f), isA<FilledButton>(), reason: '$k must be a tonal FilledButton');
          expect(tester.getSize(f).height, greaterThanOrEqualTo(48.0), reason: '$k must have >= 48 dp target');
        }
      });
    }
  });

}
