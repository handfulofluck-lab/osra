/**
 * #1574: parent-chosen device display name validation and effective-name resolution.
 *
 * Pure module shared by `PATCH /v1/devices/:id` and alert/push producers so every surface
 * resolves the same label: custom `displayName` when set, otherwise hardware `model`.
 */

export const MAX_DEVICE_DISPLAY_NAME_LENGTH = 30;

/**
 * Reject ASCII/C1 control characters (including CR/LF/TAB), explicit Unicode bidi override/isolate
 * and direction-mark characters (U+061C, U+200E, U+200F, U+202A–U+202E, U+2066–U+2069), and
 * zero-width spoof spaces (U+200B, U+FEFF) while preserving ZWJ (U+200D) for emoji graphemes.
 */
const DISALLOWED_DISPLAY_NAME_CHARS = /[\u0000-\u001F\u007F-\u009F\u061C\u200B\u200E\u200F\u202A-\u202E\u2066-\u2069\uFEFF]/;

export type DeviceNameValidationResult =
  | { ok: true; value: string | null }
  | { ok: false; code: "empty" | "too_long" | "invalid_chars" };

function graphemeLength(value: string): number {
  const SegmenterCtor = (Intl as unknown as { Segmenter?: new (loc?: string, opts?: { granularity: string }) => { segment(s: string): Iterable<unknown> } }).Segmenter;
  if (typeof SegmenterCtor === "function") {
    let count = 0;
    for (const _ of new SegmenterCtor("und", { granularity: "grapheme" }).segment(value)) {
      count += 1;
    }
    return count;
  }
  return Array.from(value).length;
}

/**
 * Validate and normalize a parent-submitted device display name.
 * - `null` clears the custom name (reset to hardware `model`).
 * - Strings are trimmed, checked for control/bidi-override chars, and bounded to 1..30 graphemes
 *   (emoji and Arabic allowed).
 * - If the trimmed name equals the device's reported `model`, normalizes to `null` so the UI
 *   treats it as using the model name rather than a custom override.
 */
export function validateDeviceDisplayName(
  input: string | null,
  model?: string | null,
): DeviceNameValidationResult {
  if (input === null) return { ok: true, value: null };
  const trimmed = input.trim();
  if (trimmed.length === 0) return { ok: false, code: "empty" };
  if (DISALLOWED_DISPLAY_NAME_CHARS.test(trimmed)) return { ok: false, code: "invalid_chars" };
  if (graphemeLength(trimmed) > MAX_DEVICE_DISPLAY_NAME_LENGTH) return { ok: false, code: "too_long" };
  const normalizedModel = model?.trim() ?? "";
  if (normalizedModel.length > 0 && trimmed === normalizedModel) {
    return { ok: true, value: null };
  }
  return { ok: true, value: trimmed };
}

/** For a sentence about a computer: the parent's own name for it, otherwise "Mac" and not "Mac (Mac14,2)" (#628). */
export function computerNameInSentence(
  device: { displayName?: string | null; model?: string | null } | null | undefined,
): string {
  return device?.displayName?.trim() || (device?.model ?? "").replace(/\s*\([^()]*\)\s*$/, "").trim();
}

/** Single server-side source of truth for a device's parent-facing display label. */
export function deviceDisplayName(
  device: { displayName?: string | null; model?: string | null } | null | undefined,
  fallback = "",
): string {
  const custom = device?.displayName?.trim();
  if (custom && custom.length > 0) return custom;
  const model = device?.model?.trim();
  if (model && model.length > 0) return model;
  return fallback;
}
