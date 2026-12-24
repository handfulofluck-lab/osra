/** The most a stored preview may hold, in UTF-16 units. */
export const PREVIEW_MAX_CHARS = 240;

/** What the phone puts in place of a number, a phone number or an e-mail address before it sends a message. */
const REDACTION_MARK = /\[(?:num|phone|email)\]/g;

const graphemes = new Intl.Segmenter(undefined, { granularity: "grapheme" });

/**
 * The longest start of [text] that fits in [max] and ends between whole characters: it never splits an emoji, a
 * letter from its marks, or a redaction mark. A half mark or half emoji reads as damaged text to the parent.
 * Text that fits is returned as it is. When even the first character does not fit the answer is "", which the
 * Parent app shows as "no preview" for that message.
 */
export function cutPreview(text: string, max: number = PREVIEW_MAX_CHARS): string {
  if (text.length <= max) return text;
  const marks = [...text.matchAll(REDACTION_MARK)].map((m) => ({ start: m.index, end: m.index + m[0].length }));
  let cut = 0;
  for (const { index, segment } of graphemes.segment(text)) {
    const end = index + segment.length;
    if (end > max) break;
    if (!marks.some((mark) => mark.start < end && end < mark.end)) cut = end;
  }
  return text.slice(0, cut);
}
