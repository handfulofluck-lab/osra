import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/features/settings/reauth_dialog.dart';
import 'package:familyshield_parent/l10n/l10n.dart';

import 'test_app.dart';

/// Child-escape catalogue PA03 (#738, `docs/testing/CHILD-ESCAPE-CATALOGUE.md` row PA03):
///
/// > Remove the child's device, delete the account, turn off monitoring — Re-auth dialog (password or MFA)
/// > every time; never one tap.
///
/// This file covers the dialog's own contract, which every one of those actions depends on: **cancel means
/// nothing happened**, an empty proof is refused in place, and a submitted proof is returned to the caller.
/// The per-screen wiring (device removal, monitoring off, unblock, stop ring) is asserted in the screen tests
/// of the same slice; a dialog that let an empty proof through would make all of them meaningless.
///
/// Mutants (each must turn exactly the named rows red):
/// - cancel pops a `ReauthProof` instead of `null` and row 1 goes red;
/// - drop the `isEmpty` guard and row 2 goes red;
/// - drop `normalizeDigits` and row 4 goes red.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The harness exists because an earlier version of this file read the dialog's result before the button
  // that produces it was tapped, so a Cancel that leaked a proof could not be observed (Antigravity's F1,
  // `PR #978`). Holding the result and a "the await returned" flag makes that failure possible to see.
  Future<_Harness> open(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
    Size? size,
    double textScale = 1.0,
  }) async {
    if (size != null) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(() {
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
    }
    final harness = _Harness();
    await tester.pumpWidget(localizedTestApp(
      Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              harness.proof = await showReauthDialog(context);
              harness.settled = true;
            },
            child: const Text('open'),
          ),
        ),
      ),
      locale: locale,
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(harness.settled, isFalse, reason: 'the dialog must still be waiting for the parent');
    return harness;
  }

  testWidgets('cancel returns null, so the caller has no proof to send', (tester) async {
    final harness = await open(tester);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(harness.settled, isTrue, reason: 'Cancel must complete the await rather than leave it hanging');
    expect(harness.proof, isNull, reason: 'Cancel must yield no proof; a sentinel here would be sent as one');
    expect(find.byKey(const ValueKey('reauthPassword')), findsNothing);
  });

  testWidgets('an empty proof is refused in place and the dialog stays open', (tester) async {
    final harness = await open(tester);
    await tester.tap(find.byKey(const ValueKey('reauthConfirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reauthError')), findsOneWidget,
        reason: 'an empty proof must be refused rather than popped as valid');
    expect(find.byKey(const ValueKey('reauthConfirm')), findsOneWidget,
        reason: 'the dialog stays up so the parent can type a proof');
    expect(harness.settled, isFalse);
  });

  testWidgets('a password is returned to the caller', (tester) async {
    final harness = await open(tester);
    await tester.enterText(find.byKey(const ValueKey('reauthPassword')), 'correct horse');
    await tester.tap(find.byKey(const ValueKey('reauthConfirm')));
    await tester.pumpAndSettle();
    expect(harness.proof, isNotNull);
    expect(harness.proof!.password, 'correct horse');
  });

  testWidgets('an authenticator code alone is accepted and normalised', (tester) async {
    final harness = await open(tester);
    // Arabic-Indic digits: the API compares ASCII, so the dialog normalises before returning (#467).
    await tester.enterText(find.byKey(const ValueKey('reauthCode')), '١٢٣٤٥٦');
    await tester.tap(find.byKey(const ValueKey('reauthConfirm')));
    await tester.pumpAndSettle();
    expect(harness.proof, isNotNull);
    expect(harness.proof!.code, '123456');
  });

  // #2521: Confirm it's you dialog places accountPasswordLabel above the field with one accessible label,
  // preserving the field key and visibility toggle across 390/100 and 320/200 (en/ms).
  for (final (locale, size, textScale) in const [
    (Locale('en'), Size(390, 844), 1.0),
    (Locale('ms'), Size(390, 844), 1.0),
    (Locale('en'), Size(320, 568), 2.0),
    (Locale('ms'), Size(320, 568), 2.0),
  ]) {
    testWidgets(
      '#2521 places accountPasswordLabel above field with single semantics (${locale.languageCode} ${size.width.toInt()}/${(textScale * 100).toInt()}%)',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final l10n = lookupAppLocalizations(locale);
          await open(tester, locale: locale, size: size, textScale: textScale);

          final fieldFinder = find.byKey(const ValueKey('reauthPassword'));
          expect(fieldFinder, findsOneWidget);
          final field = tester.widget<TextField>(fieldFinder);
          expect(field.decoration?.labelText, isNull,
              reason: 'label stands above the field inside AlertDialog so narrow dialogs never shorten it');
          expect(find.text(l10n.accountPasswordLabel), findsOneWidget);
          expect(find.text(l10n.passwordLabel), findsNothing);
          expect(find.text(l10n.accountPasswordNotPin), findsNothing,
              reason: 'Confirm it is you uses label only, no helper line');
          expect(
            tester.getRect(find.text(l10n.accountPasswordLabel)).bottom,
            lessThanOrEqualTo(tester.getRect(fieldFinder).top),
          );

          final named = <SemanticsData>[];
          bool visit(SemanticsNode node) {
            final data = node.getSemanticsData();
            if (data.label.contains(l10n.accountPasswordLabel)) named.add(data);
            node.visitChildren(visit);
            return true;
          }

          tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!.visitChildren(visit);
          expect(named, hasLength(1), reason: 'screen reader must hear the account password label exactly once');
          expect(named.single.flagsCollection.isTextField, isTrue);

          expect(field.obscureText, isTrue);
          final toggleFinder = find.byIcon(Icons.visibility);
          await tester.ensureVisible(toggleFinder);
          await tester.pumpAndSettle();
          await tester.tap(toggleFinder);
          await tester.pump();
          expect(tester.widget<TextField>(fieldFinder).obscureText, isFalse);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );
  }
}

class _Harness {
  /// Deliberately pre-seeded with a value a leaking Cancel would leave in place: `null` here would make
  /// row 1 pass whether or not the dialog popped a proof.
  ReauthProof? proof = const ReauthProof(password: 'sentinel');
  bool settled = false;
}
