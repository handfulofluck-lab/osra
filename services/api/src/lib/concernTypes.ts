/** The topics of a flagged message, most serious first: the order the Parent app's help text follows. */
const BY_SERIOUSNESS: readonly (readonly string[])[] = [
  ["self_harm"],
  ["grooming", "grooming_risk"],
  ["sexual_content", "explicit_content"],
  ["violence"],
  ["cyberbullying"],
  ["hate_speech"],
];

const rank = (type: string): number => {
  const found = BY_SERIOUSNESS.findIndex((names) => names.includes(type));
  return found < 0 ? BY_SERIOUSNESS.length : found;
};

/**
 * At most `max` topics, each once, in the order they came. When there are more, the least serious ones go, a topic
 * without a known rank before any known one, and of two equals the later one.
 */
export function keepMostSerious(types: readonly string[], max: number): string[] {
  const all = [...new Set(types)];
  if (all.length <= max) return all;
  const kept = new Set([...all].sort((a, b) => rank(a) - rank(b)).slice(0, max));
  return all.filter((type) => kept.has(type));
}
