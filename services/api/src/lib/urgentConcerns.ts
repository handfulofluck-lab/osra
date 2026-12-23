/**
 * #1375 (legal pack, Schedule 6.2): concerns that can mean immediate danger. The parent app shows the emergency line
 * when an alert carries one, so a full list must never drop it. The same four are in the parent app's
 * `alert_safety_notes.dart`; a test on each side names them.
 */
export const URGENT_CONCERNS: ReadonlySet<string> = new Set(["self_harm", "grooming", "grooming_risk", "violence"]);

/** The first [limit] different concerns, urgent ones before the others. The given order is kept inside each part. */
export function capConcerns(concerns: readonly string[], limit: number): string[] {
  const all = [...new Set(concerns)];
  const urgent = (type: string) => URGENT_CONCERNS.has(type.trim().toLowerCase());
  return [...all.filter(urgent), ...all.filter((type) => !urgent(type))].slice(0, limit);
}
