import type { KeyedRaiseAlertInput } from "./alerts.js";

/** From here on the parent reads when it was, instead of "right now" (#628). */
const LATE_AFTER_MS = 10 * 60_000;
const MAX_WAIT_MS = 24 * 60 * 60_000;

type LockScreenAlertText = { body: string } & Partial<Pick<KeyedRaiseAlertInput, "bodyKey" | "params">>;

/**
 * The words of the alert that a computer could not show the lock screen. `waitedMs` is how long the alert waited on
 * the computer, by a clock that counts sleep. Without it, as after a restart, the parent is told no time.
 */
export function lockScreenAlertText(model: string, waitedMs: unknown, now = Date.now()): LockScreenAlertText {
  const waited = typeof waitedMs === "string" && /^\d{1,9}$/.test(waitedMs) ? Number(waitedMs) : NaN;
  const isKnown = waited <= MAX_WAIT_MS;
  const computer = model || "the computer";
  if (isKnown && waited < LATE_AFTER_MS) {
    return {
      body: `OSRA can't show the lock screen on ${computer} right now and keeps trying. An error can cause this too. Please check the computer yourself.`,
      ...(model ? { bodyKey: "alertBodyLockScreenMissing", params: { model } } : {}),
    };
  }
  // The server doesn't know the parent's clock, so the time is only in the params.
  const body = `OSRA couldn't show the lock screen on ${computer} for at least two minutes. An error can cause this too. Please check the computer yourself.`;
  if (!model) return { body };
  return isKnown
    ? { body, bodyKey: "alertBodyLockScreenMissingAt", params: { model, missingAt: new Date(now - waited).toISOString() } }
    : { body, bodyKey: "alertBodyLockScreenWasMissing", params: { model } };
}
