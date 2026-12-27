import 'dart:ui' show CheckedState, Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

/// Everything on the page that can be tapped but that a screen reader can't use: it has no name, or it
/// doesn't say what kind of control it is. With [minSize], also what is smaller than a fingertip.
/// Needs a live `tester.ensureSemantics()` handle.
List<String> unusableControls(WidgetTester tester, {double? minSize}) {
  final out = <String>[];
  void visit(SemanticsNode node) {
    node.visitChildren((child) {
      visit(child);
      return true;
    });
    if (node.isMergedIntoParent || node.isInvisible) return;
    final data = node.getSemanticsData();
    if (!data.hasAction(SemanticsAction.tap)) return;
    final flags = data.flagsCollection;
    if (flags.isHidden || flags.isTextField) return;
    final name = [data.label, data.tooltip, data.value].where((t) => t.trim().isNotEmpty).join(' ');
    // The dimmed page behind a dialog: Flutter's own, and it covers the whole page.
    if (node.rect.size == tester.view.physicalSize / tester.view.devicePixelRatio) return;
    final what = '"$name" ${node.rect.width.round()} x ${node.rect.height.round()}';
    if (name.isEmpty) out.add('no name: $what');
    final saysKind = flags.isButton ||
        flags.isLink ||
        flags.isSlider ||
        flags.isChecked != CheckedState.none ||
        flags.isToggled != Tristate.none ||
        data.role == SemanticsRole.tab;
    if (!saysKind) out.add('no kind: $what');
    if (minSize != null && (node.rect.width < minSize || node.rect.height < minSize)) out.add('small: $what');
  }

  visit(tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!);
  return out;
}
