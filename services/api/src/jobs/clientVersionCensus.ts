import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { census } from "../ops/clientVersions.js";

/**
 * ADR-0060 decision 4 (#1683): one `client_version_census` log line a day, so CloudWatch Logs Insights can answer
 * "how many devices per build" over time without anyone running the ops tool.
 *
 * In-process like the other jobs (no new Terraform): every API task ticks hourly, and the first to take the day's
 * Redis claim (`SET NX`, kept 2 days) writes the line, so N tasks still give one line a day. The line holds counts
 * only (`ops/clientVersions.ts`), and the read is a READ ONLY transaction. `JOBS_ENABLED=0` turns it off.
 */
const TICK_MS = 60 * 60_000;
const CLAIM_TTL_SECONDS = 2 * 24 * 3600;

export function censusClaimKey(now: Date): string {
  return `jobs:client-version-census:${now.toISOString().slice(0, 10)}`;
}

/** Returns true when this task took the day's claim and logged the census. */
export async function runClientVersionCensus(
  now: Date = new Date(),
  log: (line: string) => void = (line) => console.log(line),
): Promise<boolean> {
  const claimed = await getRedis().set(censusClaimKey(now), now.toISOString(), "EX", CLAIM_TTL_SECONDS, "NX");
  if (claimed !== "OK") return false;
  const result = await census(prisma, now);
  log(JSON.stringify({ msg: "client_version_census", ...result }));
  return true;
}

export function startClientVersionCensusJob(env: NodeJS.ProcessEnv = process.env): () => void {
  if (env.JOBS_ENABLED === "0") return () => {};
  const tick = () =>
    runClientVersionCensus().catch((err) => {
      console.error("[client-version-census] tick failed", err instanceof Error ? err.message : err);
    });
  const timer = setInterval(tick, TICK_MS);
  timer.unref?.();
  return () => clearInterval(timer);
}
