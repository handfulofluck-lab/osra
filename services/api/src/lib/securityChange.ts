/**
 * #894 finding 3: how long after a password change or reset, or a changed or cleared second factor, this
 * account may not reset a child's PIN. It stops "reset the parent's password by email, then reset the PIN". `routes/auth.ts`
 * stamps `Parent.lastSecurityChangeAt` in the same transaction as each of those changes.
 */
export const SECURITY_CHANGE_COOLDOWN_MS = 24 * 60 * 60 * 1000;

/** The instant the wait ends, or null when there is none. */
export function recentSecurityChange(changedAt: Date | null | undefined, nowMs: number = Date.now()): Date | null {
  if (!changedAt) return null;
  const until = changedAt.getTime() + SECURITY_CHANGE_COOLDOWN_MS;
  return until > nowMs ? new Date(until) : null;
}
