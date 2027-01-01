import 'package:familyshield_parent/features/children/consent_step.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// #2060: at a large text size a consent sentence gets the full width, under its box. Beside the box, a long word broke in
/// the middle in the dialog on a narrow phone.
void main() {
  const text = 'Saya telah menerangkan OSRA kepada anak ini, dan anak ini bersetuju.';
  const key = ValueKey('box');

  Future<void> show(WidgetTester tester, {required double scale, FocusNode? focus, bool enabled = true}) async {
    var value = false;
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Scaffold(
          body: Center(
            child: SizedBox(
              width: 192,
              child: SingleChildScrollView(
                child: StatefulBuilder(
                  builder: (_, setState) => StatementBox(
                    boxKey: key,
                    focusNode: focus,
                    value: value,
                    onChanged: enabled ? (v) => setState(() => value = v) : null,
                    text: text,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
  }

  bool ticked(WidgetTester tester) => tester.widget<Checkbox>(find.byType(Checkbox)).value!;

  testWidgets('at normal size the sentence stays beside the box', (tester) async {
    await show(tester, scale: 1);
    expect(tester.getTopLeft(find.text(text)).dx, greaterThan(tester.getCenter(find.byType(Checkbox)).dx));
  });

  // Mutant: always use the row with the box at the side.
  testWidgets('at 200 % the sentence has the full width under the box', (tester) async {
    await show(tester, scale: 2);
    expect(tester.getTopLeft(find.text(text)).dy, greaterThanOrEqualTo(tester.getBottomLeft(find.byType(Checkbox)).dy));
    expect(tester.getTopLeft(find.text(text)).dx, tester.getTopLeft(find.byKey(key)).dx);
  });

  // Mutants: leave out the tap on the sentence, the focus node, or the merging into one item.
  testWidgets('at 200 % the sentence, the box and the keyboard tick it, and it is one item for a screen reader', (tester) async {
    final semantics = tester.ensureSemantics();
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await show(tester, scale: 2, focus: focus);
    expect(tester.getSemantics(find.byKey(key)),
        isSemantics(label: text, hasCheckedState: true, isChecked: false, hasEnabledState: true, isEnabled: true, hasTapAction: true));
    await tester.tap(find.text(text));
    await tester.pump();
    expect(ticked(tester), isTrue);
    expect(tester.getSemantics(find.byKey(key)), isSemantics(label: text, hasCheckedState: true, isChecked: true));
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(ticked(tester), isFalse);
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(ticked(tester), isTrue);
    semantics.dispose();
  });

  // Mutant: keep the tap on the sentence while a request is running.
  testWidgets('at 200 % a disabled box cannot be ticked', (tester) async {
    await show(tester, scale: 2, enabled: false);
    await tester.tap(find.text(text));
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(ticked(tester), isFalse);
  });
}
