import { beforeEach, describe, expect, it, vi } from "vitest";
import { parseArgs } from "../src/ops/client-versions-cli.js";
import { censusClaimKey, runClientVersionCensus } from "../src/jobs/clientVersionCensus.js";
import { getRedis } from "../src/redis.js";
import { prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * ADR-0060 (#1683): the ops tool's argument rules and the daily census job's one-line-a-day claim. What the
 * queries return on real Postgres is pinned in `device-build-history-1683-db.test.ts`.
 */
describe("client-versions CLI arguments", () => {
  // Mutant: accept any value → the name and email rows parse and reach a query.
  it("takes exactly one mode, and only id-shaped values", () => {
    expect(parseArgs(["--census"])).toEqual({ mode: "census" });
    expect(parseArgs(["--device", "dev-1"])).toEqual({ mode: "lookup", target: { deviceId: "dev-1" } });
    expect(parseArgs(["--child", "5f0c9d1e-1111-4222-8333-944455556666"])).toEqual({
      mode: "lookup",
      target: { childId: "5f0c9d1e-1111-4222-8333-944455556666" },
    });
    expect(parseArgs(["--family", "fam-1"])).toEqual({ mode: "lookup", target: { familyId: "fam-1" } });
    for (const bad of [[], ["--device"], ["--census", "x"], ["--device", "a", "--census"], ["--email", "a@b.c"], ["--child", "Sarah Smith"], ["--family", "a@b.c"]]) {
      expect("error" in parseArgs(bad)).toBe(true);
    }
  });
});

describe("daily client_version_census line", () => {
  beforeEach(() => resetPrismaMock());

  // Mutant: drop the NX claim → the second task logs a second line for the same day.
  it("logs one line a day across tasks, counts only", async () => {
    prismaMock.$queryRaw.mockResolvedValue([]);
    // MockRedis.set always answers OK; Redis answers null to a second SET NX on the same key.
    const set = (getRedis() as unknown as { set: ReturnType<typeof vi.fn> }).set;
    set.mockResolvedValueOnce("OK").mockResolvedValueOnce(null);
    const lines: string[] = [];
    const now = new Date("2026-12-12T08:00:00Z");
    expect(await runClientVersionCensus(now, (l) => lines.push(l))).toBe(true);
    expect(await runClientVersionCensus(new Date("2026-12-12T09:00:00Z"), (l) => lines.push(l))).toBe(false);
    expect(lines).toHaveLength(1);
    expect(set.mock.calls[0]).toEqual([censusClaimKey(now), now.toISOString(), "EX", 2 * 24 * 3600, "NX"]);
    expect(set.mock.calls[1]?.[0]).toBe(censusClaimKey(now));
    const line = JSON.parse(lines[0] ?? "{}");
    expect(line.msg).toBe("client_version_census");
    expect(Object.keys(line).sort()).toEqual(["at", "devices", "msg", "parentInstalls"]);
  });
});
