import { DEFAULT_RULESET } from "./defaultRules.js";

// Kept apart from ruleSync.ts, which opens the realtime Redis connection when it is loaded: a one-shot command
// that only reads this map (the monthly training batch, #1305) would then never exit.

/**
 * Normalize legacy `"x"` socialMonitoring key to canonical `"twitter"` when `"twitter"` is absent (#1036).
 * A stored `"x"` that is neither true nor false is a damaged choice and counts as off, not as "no choice".
 */
export function normalizeSocialMonitoring(raw: unknown): Record<string, boolean> {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return {};
  const out: Record<string, boolean> = { ...(raw as Record<string, boolean>) };
  if (!Object.hasOwn(out, "twitter") && Object.hasOwn(out, "x")) {
    out.twitter = out.x === true;
  }
  return out;
}

/**
 * Whether the parent has this app's messages checked, for a message a phone uploads. It reads the map as the Parent
 * app and the phone show it: an app without a stored choice is on, and a child without a rules row has the defaults.
 * A damaged map or value is off. `x` and `twitter` are one app.
 */
export function messageChecksOn(ruleSet: { socialMonitoring?: unknown } | null | undefined, appName: string): boolean {
  const raw = ruleSet ? ruleSet.socialMonitoring : DEFAULT_RULESET.socialMonitoring;
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return false;
  const name = appName.trim().toLowerCase();
  const key = name === "x" ? "twitter" : name;
  const map: Record<string, unknown> = normalizeSocialMonitoring(raw);
  return !Object.hasOwn(map, key) || map[key] === true;
}
