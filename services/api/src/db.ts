import { Prisma, PrismaClient } from "@prisma/client";
import { recordDbSuccess } from "./lib/stuckPool.js";

// #1503: `query` is also emitted as an event so every completed query marks the pool as alive (the
// stuck-pool detector resets only when timeouts pile up with NO query completing). Cast keeps the
// exported client type plain `PrismaClient` for the rest of the codebase.
const logConfig: Prisma.LogDefinition[] = [
  { emit: "event", level: "query" },
  ...(process.env.NODE_ENV === "development"
    ? ([{ emit: "stdout", level: "query" }, { emit: "stdout", level: "warn" }] as Prisma.LogDefinition[])
    : []),
  { emit: "stdout", level: "error" },
];
export const prisma = new PrismaClient({ log: logConfig } as Prisma.PrismaClientOptions);
(prisma as unknown as { $on?: (e: "query", cb: () => void) => void }).$on?.("query", () => recordDbSuccess());

/**
 * Drop every pooled connection so the next query opens fresh ones.
 *
 * 29 Nov 2026 load test (chaos B): after an RDS Multi-AZ failover the pool kept sockets to the old primary.
 * Every query then waited out the pool timeout (P2024) for as long as the task lived, 55+ minutes, until the
 * service was redeployed. Prisma reconnects lazily after `$disconnect()`, resolving the endpoint again, so
 * the broken-connection path in `errorHandler.ts` calls this (not busy-pool P2024/P2028, #1327 review). At most once per `minIntervalMs` so a burst
 * of errors resets once, not thousands of times.
 */
let lastReset = 0;
/**
 * #1509 (Codex review): what one reset attempt did. `reset` = the pool was dropped, `throttled` = another reset ran
 * inside `minIntervalMs`, `failed` = `$disconnect()` rejected. The promise never rejects, so a caller can always
 * log the outcome; the error handler does that off the response path, so the 503 is never delayed.
 */
export type PoolResetResult = "reset" | "throttled" | "failed";
export async function resetPrismaPool(now = Date.now(), minIntervalMs = 15_000): Promise<PoolResetResult> {
  if (now - lastReset < minIntervalMs) return "throttled";
  lastReset = now; // set before awaiting, so concurrent errors in the same burst are throttled
  try {
    await prisma.$disconnect();
    return "reset";
  } catch {
    return "failed";
  }
}
/** Tests only. */
export function _resetPoolThrottleForTests(): void {
  lastReset = 0;
}
