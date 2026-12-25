import 'package:flutter/material.dart';

import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';

/// The exact tokens that stand for a detail OSRA hides in a stored message. Matched as they are written: a child who
/// types "[Date]" sees it unchanged. The stored text keeps the tokens; only the screen shows a word.
final RegExp _mask = RegExp(r'\[(?:date|num|phone|email)\]');

final RegExp _letter = RegExp(r'\p{L}', unicode: true);
// Extensions, because the Arabic elongation mark (U+0640) is a letter that several scripts share.
final RegExp _rtlLetter = RegExp(
  r'[\p{Script_Extensions=Arabic}\p{Script_Extensions=Hebrew}\p{Script_Extensions=Syriac}\p{Script_Extensions=Thaana}\p{Script_Extensions=Nko}]',
  unicode: true,
);

/// The direction of a quoted message from its own first letter, whatever the app's language. The mask words are OSRA's,
/// not the child's, so they don't count. Null when the message has no letters: it follows the app.
TextDirection? quotedMessageDirection(String text) {
  final first = _letter.firstMatch(text.replaceAll(_mask, ' '))?.group(0);
  if (first == null) return null;
  return _rtlLetter.hasMatch(first) ? TextDirection.rtl : TextDirection.ltr;
}

/// [text] with each mask as a word in the app's language. Each word is isolated, so an English word in an Arabic
/// message does not move the words around it.
String quotedMessageWords(AppLocalizations l10n, String text) => text.replaceAllMapped(
      _mask,
      (match) => firstStrongIsolate(switch (match[0]!) {
        '[date]' => l10n.quotedMaskDate,
        '[phone]' => l10n.quotedMaskPhone,
        '[email]' => l10n.quotedMaskEmail,
        _ => l10n.quotedMaskNumber,
      }),
    );

/// A quoted message inside a sentence of the app: its own direction, separated from the words around it.
String quotedMessageInline(AppLocalizations l10n, String text) {
  // Without a mask, the first letter that the isolate finds is the message's own.
  if (!_mask.hasMatch(text)) return firstStrongIsolate(text);
  final words = quotedMessageWords(l10n, text);
  return switch (quotedMessageDirection(text)) {
    TextDirection.rtl => '\u{2067}$words\u{2069}',
    TextDirection.ltr => ltrIsolate(words),
    null => firstStrongIsolate(words),
  };
}

/// What a parent copies: the words as shown, without the invisible direction marks.
String quotedMessageForCopy(AppLocalizations l10n, String text) =>
    text.replaceAllMapped(_mask, (match) => quotedMessageWords(l10n, match[0]!).replaceAll(RegExp('[\u2068\u2069]'), ''));

/// A child's message, search or comment as its own paragraph: direction and alignment from its own letters.
class QuotedMessageText extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final bool selectable;
  final int? maxLines;
  final TextOverflow? overflow;

  const QuotedMessageText(
    this.text, {
    super.key,
    this.style,
    this.selectable = false,
    this.maxLines,
    this.overflow,
  });

  @override
  Widget build(BuildContext context) {
    final words = quotedMessageWords(context.l10n, text);
    final direction = quotedMessageDirection(text) ?? Directionality.of(context);
    return selectable
        ? SelectableText(words, style: style, textDirection: direction, maxLines: maxLines)
        : Text(words, style: style, textDirection: direction, maxLines: maxLines, overflow: overflow);
  }
}
