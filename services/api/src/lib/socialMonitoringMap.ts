// Kept apart from ruleSync.ts, which opens the realtime Redis connection when it is loaded: a one-shot command
// that only reads this map (the monthly training batch, #1305) would then never exit.

/** Normalize legacy `"x"` socialMonitoring key to canonical `"twitter"` when `"twitter"` is absent (#1036). */
export function normalizeSocialMonitoring(raw: unknown): Record<string, boolean> {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return {};
  const out: Record<string, boolean> = { ...(raw as Record<string, boolean>) };
  if (!Object.hasOwn(out, "twitter") && Object.hasOwn(out, "x") && typeof out.x === "boolean") {
    out.twitter = out.x;
  }
  return out;
}
