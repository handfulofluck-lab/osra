import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// How a piece of text fails to show in full.
enum CutKind {
  /// The text needs more lines than it may use, so the end is dropped or shown as "…".
  shortened,

  /// The text is taller or wider than its own box, so part of a line is cut.
  boxTooSmall,

  /// One word is wider than its box, so it breaks in the middle.
  wordBroken,

  /// Something around the text hides part of it (a fixed-height bar, a rounded box, the edge of a dialog).
  hidden,

  /// Part of the text is outside the screen and no scrolling can bring it back.
  offScreen,

  /// A row or column is too small for what it holds (Flutter's striped "overflowed" bar).
  overflow,

  /// A page many times longer than it should be, which happens when a column is squeezed to one letter a line.
  pageTooLong,
}

/// One place where a parent could not read the whole text.
@immutable
class CutText {
  const CutText(this.kind, this.text, this.detail);

  final CutKind kind;
  final String text;

  /// How much is missing, in logical pixels. For a person; never part of the identity of a fault.
  final String detail;

  String get identity => '${kind.name}|$text';

  @override
  String toString() => '${kind.name}: "$text" ($detail)';
}

/// Rounding in text layout stays below this; a cut a person can see does not.
const double kFitTolerance = 1.0;

/// Finds every text under [root] that a person could not read in full on a screen of [screen] size.
///
/// It reads the laid-out render tree, so it sees what is painted rather than what a widget asked for. It does
/// not look at glyph ink: a stroke that paints outside its own line box is not found here.
///
/// Parts listed in [pannable] (a map) are left out: their labels move in and out of view as the parent drags.
List<CutText> findCutText(RenderObject root, Size screen, {Set<RenderObject> pannable = const {}}) {
  final found = <CutText>[];
  void visit(RenderObject node) {
    if (pannable.contains(node)) return;
    if (node is RenderFlex || node is RenderConstraintsTransformBox) {
      // The framework keeps the overflow private and only shows it in this debug string.
      if (node.toStringShort().endsWith('OVERFLOWING')) {
        found.add(CutText(CutKind.overflow, _firstText(node), '${node.runtimeType}'));
      }
    }
    if (node is RenderParagraph) {
      final fault = _paragraphFault(node, root, screen);
      if (fault != null) found.add(fault);
    }
    _visitShown(node, visit);
  }

  visit(root);
  return found;
}

/// Every text shown under [root], in tree order.
List<String> shownTexts(RenderObject root) {
  final texts = <String>[];
  void visit(RenderObject node) {
    if (node is RenderParagraph && !_isIcon(node)) {
      final text = _plain(node);
      if (text.isNotEmpty) texts.add(text);
    }
    _visitShown(node, visit);
  }

  visit(root);
  return texts;
}

/// Skips what is not painted: pages under an opaque page, hidden children, fully transparent parts.
/// The framework's own "children that matter" walk already leaves those out. Parts that are only hidden from
/// screen readers are still painted, so those are walked in full.
void _visitShown(RenderObject node, void Function(RenderObject) visit) {
  if (node is RenderExcludeSemantics) {
    node.visitChildren(visit);
  } else {
    node.visitChildrenForSemantics(visit);
  }
}

String _plain(RenderParagraph p) =>
    p.text.toPlainText(includeSemanticsLabels: false, includePlaceholders: false).trim();

bool _isIcon(RenderParagraph p) {
  var icon = false;
  p.text.visitChildren((span) {
    final family = span.style?.fontFamily ?? '';
    if (family.contains('MaterialIcons') || family.contains('CupertinoIcons')) icon = true;
    return !icon;
  });
  return icon;
}

String _firstText(RenderObject node) {
  String? first;
  void visit(RenderObject n) {
    if (first != null) return;
    if (n is RenderParagraph && !_isIcon(n)) {
      final text = _plain(n);
      if (text.isNotEmpty) first = text;
    }
    _visitShown(n, visit);
  }

  visit(node);
  return first ?? '(no text)';
}

/// How far down the text really reaches: the bottom of its last line without the empty space line height adds.
/// A child's initial or a step number has nothing below the line it stands on, so there the room for letter
/// tails is left out too; otherwise every round initial would count as cut at large text.
double _textBottom(RenderParagraph p, String text) {
  if (p.getMaxIntrinsicHeight(p.size.width) <= p.size.height) return 0;
  final all = TextSelection(baseOffset: 0, extentOffset: p.text.toPlainText().length);
  var bottom = 0.0;
  for (final box in p.getBoxesForSelection(all)) {
    final tail = _initial.hasMatch(text) ? 0.2 * (box.bottom - box.top) : 0.0;
    bottom = _max(bottom, box.bottom - tail);
  }
  return bottom;
}

final _initial = RegExp(r'^[\u2066-\u2069]*[\p{Lu}\d?]{1,2}[\u2066-\u2069]*$', unicode: true);

/// An e-mail or web address is one long "word" that has to break somewhere, so breaking it is not a fault.
final _address = RegExp(r'\S@\S|\w\.\u200B?\w{2,}');

String _px(double v) => '${v.toStringAsFixed(0)} px';

/// Whether every piece between spaces and hyphens stands whole on one line. The longest word above counts
/// "XXXX-XXXX" as one, although a line may end after its hyphen.
bool _breaksOnlyAfterHyphens(RenderParagraph p) {
  final text = p.text.toPlainText();
  if (!text.contains('-')) return false;
  return RegExp(r'[^\s-]+-?').allMatches(text).every((piece) {
    final boxes = p.getBoxesForSelection(TextSelection(baseOffset: piece.start, extentOffset: piece.end),
        boxHeightStyle: ui.BoxHeightStyle.max);
    return boxes.every((box) => (box.top - boxes.first.top).abs() < 1);
  });
}

CutText? _paragraphFault(RenderParagraph p, RenderObject root, Size screen) {
  final text = _plain(p);
  if (text.isEmpty || _isIcon(p) || !p.hasSize) return null;
  if (p.didExceedMaxLines) {
    return CutText(CutKind.shortened, text, 'more than ${p.maxLines ?? 1} line(s)');
  }
  final width = p.size.width;
  if (!p.softWrap) {
    final missing = p.getMaxIntrinsicWidth(double.infinity) - width;
    if (missing > kFitTolerance) return CutText(CutKind.boxTooSmall, text, '${_px(missing)} too narrow');
  }
  final missingHeight = _textBottom(p, text) - p.size.height;
  if (missingHeight > kFitTolerance) {
    return CutText(CutKind.boxTooSmall, text, '${_px(missingHeight)} too low');
  }
  final missingWord = p.getMinIntrinsicWidth(double.infinity) - width;
  if (p.softWrap && missingWord > kFitTolerance && !_address.hasMatch(text) && !_breaksOnlyAfterHyphens(p)) {
    return CutText(CutKind.wordBroken, text, 'longest word ${_px(missingWord)} too wide');
  }
  return _hiddenFault(p, text, root, screen);
}

CutText? _hiddenFault(RenderParagraph p, String text, RenderObject root, Size screen) {
  // Whether a scroll view around the text can still bring it into view along that axis.
  var scrollsX = false;
  var scrollsY = false;
  RenderObject child = p;
  for (var parent = p.parent; parent != null; child = parent, parent = parent.parent) {
    final clip = parent.describeApproximatePaintClip(child);
    if (parent is RenderAbstractViewport) {
      // Every scroll view has an `axis`, but `SingleChildScrollView`'s render object is a private class.
      final axis = (parent as dynamic).axis as Axis;
      if (axis == Axis.horizontal) scrollsX = true;
      if (axis == Axis.vertical) scrollsY = true;
    }
    if (clip != null) {
      final box = MatrixUtils.transformRect(p.getTransformTo(parent), Offset.zero & p.size);
      final missing = _outside(box, clip, scrollsX, scrollsY);
      if (missing > kFitTolerance) return CutText(CutKind.hidden, text, '${_px(missing)} hidden');
    }
    if (identical(parent, root)) break;
  }
  final box = MatrixUtils.transformRect(p.getTransformTo(root), Offset.zero & p.size);
  final missing = _outside(box, Offset.zero & screen, scrollsX, scrollsY);
  if (missing > kFitTolerance) return CutText(CutKind.offScreen, text, '${_px(missing)} outside');
  return null;
}

double _outside(Rect box, Rect clip, bool scrollsX, bool scrollsY) {
  final x = scrollsX ? 0.0 : _max(clip.left - box.left, box.right - clip.right);
  final y = scrollsY ? 0.0 : _max(clip.top - box.top, box.bottom - clip.bottom);
  return _max(_max(x, y), 0);
}

double _max(double a, double b) => a > b ? a : b;
