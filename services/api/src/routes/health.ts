import type { FastifyInstance } from "fastify";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";

/** Liveness + readiness probes. */
export async function healthRoutes(app: FastifyInstance): Promise<void> {
  // Liveness: process is up. Intentionally skips dependency checks so a database
  // outage doesn't take the probe down with it — use /health/deep for the truth.
  app.get("/health", async () => ({ ok: true, version: "0.1.0" }));

  // Deep health: verifies the dependencies /health skips (Postgres, Redis).
  // When apps error while /health looks fine, a "db":"down" here means the API is
  // up but every data route will fail with 500 until the database comes back.
  app.get("/health/deep", async (_req, reply) => {
    const checks: Record<string, "up" | "down"> = {};
    try {
      await prisma.$queryRaw`SELECT 1`;
      checks.db = "up";
    } catch {
      checks.db = "down";
    }
    try {
      await getRedis().ping();
      checks.redis = "up";
    } catch {
      checks.redis = "down";
    }
    const ok = checks.db === "up" && checks.redis === "up";
    return reply.code(ok ? 200 : 503).send({ ok, version: "0.1.0", ...checks });
  });

  // Readiness for the load balancer: can THIS task still reach the database? The 1 Dec 2026 load test forced
  // an RDS Multi-AZ failover; the database was back after 94 s, but every task kept a dead connection pool and
  // answered each request in 10 s (the pool timeout) for 21 minutes, until someone redeployed. /health stayed
  // 200 the whole time, so nothing replaced the tasks. The target group checks this path instead, with a
  // threshold longer than a normal failover (env/ecs.tf), so a blip replaces nothing but a stuck pool is
  // replaced within about three minutes. Redis is left out on purpose: a cache blip must not cycle tasks.
  app.get("/health/ready", async (_req, reply) => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      await Promise.race([
        prisma.$queryRaw`SELECT 1`,
        new Promise((_, rejectTimeout) => {
          timer = setTimeout(() => rejectTimeout(new Error("readiness query timed out")), READY_TIMEOUT_MS);
        }),
      ]);
      return reply.code(200).send({ ok: true, version: "0.1.0", db: "up" });
    } catch {
      return reply.code(503).send({ ok: false, version: "0.1.0", db: "down" });
    } finally {
      if (timer) clearTimeout(timer);
    }
  });
}

/** Below the target group's 5 s check timeout, so a hung query answers 503 instead of a check timeout. */
export const READY_TIMEOUT_MS = 3000;
