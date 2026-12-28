import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/app_messenger.dart';
import 'package:familyshield_parent/features/alerts/alert_acknowledge_button.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';

import 'fake_api_client.dart';

/// #1714 (Ahmed, Android Parent 1790): "Device renamed · Undo" showed on Home with no rename, and
/// "Reviewed · Undo" kept showing over Save on Edit rules. An Undo snackbar belongs to one action on
/// one screen, shows once and times out.
///
/// Mutants these rows are written to fail on:
/// - drop `persist: false` (Flutter 3.47 keeps a snackbar with an action until dismissed) → rows 1 and 2;
/// - queue instead of replace → rows 2 and 7;
/// - drop the route observer, or let it ignore pages → rows 3, 4 and 7.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final en = lookupAppLocalizations(const Locale('en'));

  /// One app-wide messenger above every page, as in the real app, with the app's observer.
  /// [accessible] mirrors a phone running TalkBack/VoiceOver (`MediaQuery.accessibleNavigation`).
  Widget app(Widget home, {bool accessible = false}) {
    final material = MaterialApp(
      navigatorObservers: [UndoSnackBarRouteObserver()],
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    );
    if (!accessible) return material;
    // The flag reaches the app the way the platform delivers it: a MediaQuery above MaterialApp, so the
    // app-wide ScaffoldMessenger below it can read it.
    return MediaQuery(data: const MediaQueryData(accessibleNavigation: true), child: material);
  }

  Widget nextPage() => Scaffold(
        appBar: AppBar(title: const Text('NEXT PAGE')),
        body: Align(
          alignment: Alignment.bottomCenter,
          child: FilledButton(onPressed: () {}, child: const Text('Save')),
        ),
      );

  Future<void> pumpHome(WidgetTester tester,
          {List<Widget> children = const [], bool accessible = false}) =>
      tester.pumpWidget(app(
        Builder(
          builder: (context) => Scaffold(
            body: Column(children: [
              const Text('HOME'),
              TextButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => nextPage())),
                child: const Text('open page'),
              ),
              TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const AlertDialog(content: Text('DIALOG')),
                ),
                child: const Text('open dialog'),
              ),
              ...children,
            ]),
          ),
        ),
        accessible: accessible,
      ));

  ScaffoldMessengerState messengerOf(WidgetTester tester) =>
      ScaffoldMessenger.of(tester.element(find.text('HOME')));

  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> show(
    WidgetTester tester,
    String message, {
    VoidCallback? onUndo,
  }) =>
      showUndoSnackBar(messengerOf(tester), message: message, undoLabel: en.undo, onUndo: onUndo ?? () {});

  testWidgets('#1714 1: an Undo snackbar times out on its own', (tester) async {
    await pumpHome(tester);
    SnackBarClosedReason? reason;
    show(tester, 'Device renamed').closed.then((r) => reason = r);
    await tester.pumpAndSettle();
    expect(find.text('Device renamed'), findsOneWidget);
    expect(find.text(en.undo), findsOneWidget);

    await tester.pump(kUndoSnackBarDuration + const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(find.text('Device renamed'), findsNothing);
    expect(reason, SnackBarClosedReason.timeout);
  });

  // #1733 (UI/UX Bureau): a parent on TalkBack or VoiceOver cannot reach "Undo" in four seconds, so in that
  // mode the snackbar stays until they act or leave the page. Rows 1 and 2 above keep the four-second rule for
  // everyone else; the guards below prove the switch is what changes it.
  testWidgets('#1733 1: with a screen reader on, Undo does not time out after four seconds', (tester) async {
    await pumpHome(tester, accessible: true);
    var undone = false;
    SnackBarClosedReason? reason;
    show(tester, 'Reviewed', onUndo: () => undone = true).closed.then((r) => reason = r);
    await tester.pumpAndSettle();
    expect(find.text('Reviewed'), findsOneWidget);

    await tester.pump(kUndoSnackBarDuration + const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('Reviewed'), findsOneWidget, reason: 'a screen-reader user needs longer than four seconds');
    expect(reason, isNull, reason: 'it must not have closed silently');

    await tester.tap(find.text(en.undo));
    await tester.pumpAndSettle();
    expect(undone, isTrue);
    expect(find.text('Reviewed'), findsNothing);
  });

  testWidgets('#1733 2: leaving the page still takes an accessible Undo snackbar with it', (tester) async {
    await pumpHome(tester, accessible: true);
    show(tester, 'Reviewed');
    await tester.pumpAndSettle();
    expect(find.text('Reviewed'), findsOneWidget);

    await tester.tap(find.text('open page'));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('Save'), findsOneWidget);
  });

  testWidgets('#1733 3 guard: with a screen reader off the four-second window is unchanged', (tester) async {
    await pumpHome(tester, accessible: false);
    SnackBarClosedReason? reason;
    show(tester, 'Device renamed').closed.then((r) => reason = r);
    await tester.pumpAndSettle();
    await tester.pump(kUndoSnackBarDuration + const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(find.text('Device renamed'), findsNothing);
    expect(reason, SnackBarClosedReason.timeout);
  });

  testWidgets('#1714 2: a new Undo snackbar replaces the one before it; nothing is queued to replay',
      (tester) async {
    await pumpHome(tester);
    final reasons = <String, SnackBarClosedReason>{};
    for (final name in const ['first', 'second', 'third']) {
      show(tester, name).closed.then((r) => reasons[name] = r);
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.pumpAndSettle();
    expect(find.text('first'), findsNothing);
    expect(find.text('second'), findsNothing);
    expect(find.text('third'), findsOneWidget);
    expect(reasons['first'], isNot(SnackBarClosedReason.action));
    expect(reasons['second'], isNot(SnackBarClosedReason.action));

    await tester.pump(kUndoSnackBarDuration + const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing, reason: 'the earlier ones must not come back');
    expect(reasons['third'], SnackBarClosedReason.timeout);
  });

  testWidgets('#1714 3: opening another page takes the Undo snackbar away; it never sits over that page\'s Save',
      (tester) async {
    await pumpHome(tester);
    SnackBarClosedReason? reason;
    var undone = false;
    show(tester, 'Reviewed', onUndo: () => undone = true).closed.then((r) => reason = r);
    await tester.pumpAndSettle();
    expect(find.text('Reviewed'), findsOneWidget);

    await tester.tap(find.text('open page'));
    await tester.pumpAndSettle();
    expect(find.text('NEXT PAGE'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('Reviewed'), findsNothing);
    expect(reason, SnackBarClosedReason.remove, reason: 'leaving the screen is "not undone"');
    expect(undone, isFalse);

    // And it does not come back when the parent returns.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('HOME'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('#1714 4: going back from a page takes that page\'s Undo snackbar away', (tester) async {
    await pumpHome(tester);
    await tester.tap(find.text('open page'));
    await tester.pumpAndSettle();
    showUndoSnackBar(
      ScaffoldMessenger.of(tester.element(find.text('Save'))),
      message: 'Device renamed',
      undoLabel: en.undo,
      onUndo: () {},
    );
    await tester.pumpAndSettle();
    expect(find.text('Device renamed'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('HOME'), findsOneWidget);
    expect(find.text('Device renamed'), findsNothing, reason: 'Home must not show a rename nobody made there');
  });

  testWidgets('#1714 5: a dialog is not a page, so the Undo snackbar stays and Undo still works', (tester) async {
    await pumpHome(tester);
    var undone = false;
    show(tester, 'Reviewed', onUndo: () => undone = true);
    await tester.pumpAndSettle();
    await tester.tap(find.text('open dialog'));
    await tester.pumpAndSettle();
    expect(find.text('DIALOG'), findsOneWidget);
    expect(find.text('Reviewed'), findsOneWidget);
    Navigator.of(tester.element(find.text('DIALOG'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.undo));
    await tester.pumpAndSettle();
    expect(undone, isTrue);
  });

  testWidgets('#1714 6: a plain snackbar is left alone by a page change', (tester) async {
    await pumpHome(tester);
    messengerOf(tester).showSnackBar(const SnackBar(content: Text('Saved')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('open page'));
    await tester.pumpAndSettle();
    expect(find.text('Saved'), findsOneWidget, reason: 'only Undo snackbars are tied to their screen');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('Saved'), findsNothing);
  });

  testWidgets(
      '#1714 7: reviewing two alerts shows one "Reviewed"; the first is saved at once, the second when the parent leaves',
      (tester) async {
    final saved = <String>[];
    Alert alert(String id) => Alert.fromJson(alertJson(id, 'warning', 'web_threat', 'Blocked site visited', DateTime(2026, 12, 12)));
    await pumpHome(tester, children: [
      for (final id in const ['a1', 'a2'])
        AlertAcknowledgeButton(
          alert: alert(id),
          buttonKey: ValueKey('ack-$id'),
          onAckOverride: () => saved.add(id),
        ),
    ]);
    await tester.tap(find.byKey(const ValueKey('ack-a1')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(saved, isEmpty, reason: 'the undo window is open');
    await tester.tap(find.byKey(const ValueKey('ack-a2')));
    await tester.pumpAndSettle();
    expect(saved, ['a1'], reason: 'the second review closes the first as not undone');
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.byKey(const ValueKey('alertAckUndoSnack-a2')), findsOneWidget);

    await tester.tap(find.text('open page'));
    await tester.pumpAndSettle();
    expect(saved, ['a1', 'a2']);
    expect(find.byType(SnackBar), findsNothing, reason: '"Reviewed" must not follow the parent');
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(saved, ['a1', 'a2'], reason: 'each review is saved once');
  });
}
