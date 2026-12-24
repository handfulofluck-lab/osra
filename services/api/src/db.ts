import { PrismaClient } from "@prisma/client";
export const prisma = new PrismaClient({
  log: process.env.NODE_ENV === "development" ? ["query", "warn", "error"] : ["error"],
});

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
export function resetPrismaPool(now = Date.now(), minIntervalMs = 15_000): boolean {
  if (now - lastReset < minIntervalMs) return false;
  lastReset = now;
  void prisma.$disconnect().catch(() => undefined);
  return true;
}
/** Tests only. */
export function _resetPoolThrottleForTests(): void {
  lastReset = 0;
}
