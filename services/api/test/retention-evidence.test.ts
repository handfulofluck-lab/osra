// #1377, legal pack of 29 Nov 2026, Schedule 5: the customer-facing periods, the deletion job's evidence, and
// what a push or a digest email may carry. Synthetic data only. The numbers below are the published ones: a
// change here is a change to the privacy notice, not a test update.
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { sendFamilyDigest } from "../src/jobs/digestScheduler.js";
import { runUsageRollup, runUsageRollupDue } from "../src/jobs/usageRollup.js";
import { setEmailSender, type EmailMessage } from "../src/lib/email/index.js";
import { MFA_RESET_RETENTION_MS } from "../src/lib/mfaReset.js";
import { FcmProvider } from "../src/lib/push/fcm.js";
import { buildParentAlertMessage } from "../src/lib/push/notify.js";
import { applyRetention, RetentionError } from "../src/lib/usageModel.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const DAY_MS = 86_400_000;
const NO_ENV = {} as NodeJS.ProcessEnv;
const TABLES = ["activityEvent", "webVisit", "socialEvent", "locationPing", "appUsageDaily", "appUsageLocalDaily", "usageTelemetryWindow", "alert"] as const;
const read = (relative: string) => readFileSync(fileURLToPath(new URL(relative, import.meta.url)), "utf8");

function emptyTables() {
  resetPrismaMock();
  for (const table of TABLES) prismaMock[table].deleteMany.mockResolvedValue({ count: 0 });
  prismaMock.child.findMany.mockResolvedValue([{ id: "c1" }]);
  prismaMock.activityEvent.findMany.mockResolvedValue([]);
  prismaMock.alert.findMany.mockResolvedValue([]);
}

describe("Schedule 5.1: the periods with no override set", () => {
  beforeEach(emptyTables);

  it("each category is deleted at its published age", async () => {
    const now = new Date("2026-12-23T02:00:00Z");
    const before = (days: number) => new Date(now.getTime() - days * DAY_MS);
    await applyRetention(now, NO_ENV);
    // Alert excerpts and searches live in SocialEvent.
    expect(prismaMock.socialEvent.deleteMany).toHaveBeenCalledWith({ where: { createdAt: { lt: before(90) } } });
    expect(prismaMock.activityEvent.deleteMany).toHaveBeenCalledWith({ where: { ts: { lt: before(90) } } });
    expect(prismaMock.locationPing.deleteMany).toHaveBeenCalledWith({ where: { timestamp: { lt: before(30) } } });
    expect(prismaMock.appUsageDaily.deleteMany).toHaveBeenCalledWith({ where: { day: { lt: new Date("2025-12-23T00:00:00Z") } } });
    expect(prismaMock.appUsageLocalDaily.deleteMany).toHaveBeenCalledWith({ where: { day: { lt: new Date("2025-12-23T00:00:00Z") } } });
    const alerts = prismaMock.alert.deleteMany.mock.calls[0][0] as { where: { OR: unknown[] } };
    expect(alerts.where.OR).toContainEqual({ createdAt: { lt: before(365) } });
  });

  it("two-step sign-in reset records go 12 months after the reset ends", () => {
    expect(MFA_RESET_RETENTION_MS).toBe(365 * DAY_MS);
  });
});

describe("Schedule 5.3: the deletion job leaves evidence and does not lose a day", () => {
  const env = { ROLLUP_HOUR_UTC: "2" } as NodeJS.ProcessEnv;
  const at2 = new Date("2026-12-23T02:10:00Z");
  const at3 = new Date("2026-12-23T03:10:00Z");
  const claimKey = "jobs:usage-rollup:2026-12-22";
  const retryKey = "jobs:usage-rollup-retry:2026-12-22";
  let store: Map<string, string>;
  let lines: string[];
  let redis: MockRedis;

  const events = () => lines.filter((l) => l.startsWith("{")).map((l) => JSON.parse(l) as Record<string, unknown>);

  beforeEach(() => {
    emptyTables();
    store = new Map();
    lines = [];
    vi.spyOn(console, "log").mockImplementation((line: unknown) => void lines.push(String(line)));
    vi.spyOn(console, "error").mockImplementation((line: unknown) => void lines.push(String(line)));
    redis = getRedis() as unknown as MockRedis;
    redis.get.mockImplementation(async (key: string) => store.get(key) ?? null);
    redis.set.mockImplementation(async (...args: unknown[]) => {
      const [key, value] = args as [string, string];
      if (args.includes("NX") && store.has(key)) return null;
      store.set(key, value);
      return "OK";
    });
    redis.del.mockImplementation(async (...keys: string[]) => keys.filter((key) => store.delete(key)).length);
  });
  afterEach(() => {
    vi.restoreAllMocks();
    redis.get.mockImplementation(async () => null);
    redis.set.mockImplementation(async () => "OK");
    redis.del.mockImplementation(async () => 0);
  });

  it("one failing category does not stop the others, and is named without the database's text", async () => {
    prismaMock.webVisit.deleteMany.mockRejectedValue(Object.assign(new Error("near 'canary.example'"), { code: "P2024" }));
    const error = await applyRetention(at2, NO_ENV).catch((err: unknown) => err);
    expect(error).toBeInstanceOf(RetentionError);
    expect((error as RetentionError).failed).toEqual(["web_visits"]);
    expect((error as RetentionError).message).not.toContain("canary");
    for (const table of TABLES) expect(prismaMock[table].deleteMany, table).toHaveBeenCalled();
    // The step after the deletes still runs: a coordinate must not outlive 30 days because a visit row failed.
    expect(prismaMock.$queryRaw).toHaveBeenCalled();
  });

  it("deletion still runs when the usage rollup fails, and the run counts as failed", async () => {
    prismaMock.activityEvent.findMany.mockRejectedValue(Object.assign(new Error("canary"), { code: "P1001" }));
    await expect(runUsageRollup(new Date("2026-12-22T00:00:00Z"), at2)).rejects.toThrow("usage_rollup");
    expect(prismaMock.socialEvent.deleteMany).toHaveBeenCalled();
    expect(events()).toEqual([{ event: "retention_run_failed", day: "2026-12-22", failed: ["usage_rollup"], reasons: ["P1001"] }]);
    expect(lines.join("\n")).not.toContain("canary");
  });

  it("a failed day is repeated at the next tick, then not again", async () => {
    prismaMock.socialEvent.deleteMany.mockRejectedValueOnce(new Error("canary"));
    await expect(runUsageRollupDue(at2, env)).rejects.toThrow("social_events");
    expect(store.has(claimKey)).toBe(false);
    expect(store.has(retryKey)).toBe(true);

    expect((await runUsageRollupDue(at3, env)).map((run) => run.day)).toEqual(["2026-12-22"]);
    expect(store.has(claimKey)).toBe(true);
    expect(store.has(retryKey)).toBe(false);
    expect(await runUsageRollupDue(new Date("2026-12-23T04:10:00Z"), env)).toEqual([]);
    expect(events().map((e) => e.event)).toEqual(["retention_run_failed", "retention_run_completed"]);
  });

  const days = async (at: string, rollupHour = env) => (await runUsageRollupDue(new Date(at), rollupHour)).map((run) => run.day);

  it.each([
    ["a run at 23:00", "23", "2026-12-23T23:10:00Z"],
    ["a run at 02:00 whose next tick comes after midnight", "2", "2026-12-23T02:10:00Z"],
  ])("a failed day keeps its retry across UTC midnight: %s", async (_name, hour, failedAt) => {
    const rollupHour = { ROLLUP_HOUR_UTC: hour } as NodeJS.ProcessEnv;
    prismaMock.socialEvent.deleteMany.mockRejectedValueOnce(new Error("canary"));
    await expect(runUsageRollupDue(new Date(failedAt), rollupHour)).rejects.toThrow("social_events");
    expect(await days("2026-12-24T00:10:00Z", rollupHour)).toEqual(["2026-12-22"]);
    expect(store.has(retryKey)).toBe(false);
    expect(await days("2026-12-24T01:10:00Z", rollupHour)).toEqual([]);
  });

  it("a failed usage rollup is repeated after midnight for its own day", async () => {
    prismaMock.activityEvent.findMany.mockRejectedValueOnce(new Error("canary"));
    await expect(runUsageRollupDue(at2, env)).rejects.toThrow("usage_rollup");
    prismaMock.activityEvent.findMany.mockClear();
    expect(await days("2026-12-24T00:10:00Z")).toEqual(["2026-12-22"]);
    const where = JSON.stringify(prismaMock.activityEvent.findMany.mock.calls[0][0]);
    expect(where).toContain("2026-12-22T00:00:00.000Z");
  });

  it("a pending day and the next scheduled day both run in the same tick, each once", async () => {
    store.set(retryKey, "1");
    expect(await days("2026-12-24T02:10:00Z")).toEqual(["2026-12-22", "2026-12-23"]);
    expect(await days("2026-12-24T02:50:00Z")).toEqual([]);
  });

  it("a pending day that fails again does not stop the scheduled day, and clears only the day that succeeded", async () => {
    store.set(retryKey, "1");
    prismaMock.socialEvent.deleteMany.mockRejectedValueOnce(new Error("canary"));
    await expect(runUsageRollupDue(new Date("2026-12-24T02:10:00Z"), env)).rejects.toThrow("2026-12-22");
    expect(store.has(retryKey)).toBe(true);
    expect(store.has(claimKey)).toBe(false);
    expect(store.has("jobs:usage-rollup:2026-12-23")).toBe(true);
    expect(store.has("jobs:usage-rollup-retry:2026-12-23")).toBe(false);
    expect(await days("2026-12-24T03:10:00Z")).toEqual(["2026-12-22"]);
  });

  it("two workers share the days: each day completes exactly once", async () => {
    store.set(retryKey, "1");
    const at = new Date("2026-12-24T02:10:00Z");
    const both = (await Promise.all([runUsageRollupDue(at, env), runUsageRollupDue(at, env)])).flat().map((run) => run.day);
    expect(both.sort()).toEqual(["2026-12-22", "2026-12-23"]);
  });

  it("a mark is reachable until it expires, and a repeated failure does not extend it", async () => {
    // First failure at the last possible moment: 23:59 on the day after. 36 hours later is 11:59 two days on.
    store.set(retryKey, "1");
    expect(await days("2026-12-25T11:10:00Z")).toEqual(["2026-12-22"]);

    store.set(retryKey, "1");
    store.delete(claimKey);
    redis.set.mockClear();
    prismaMock.socialEvent.deleteMany.mockRejectedValue(new Error("canary"));
    await expect(runUsageRollupDue(new Date("2026-12-24T05:10:00Z"), env)).rejects.toThrow("social_events");
    expect(redis.set.mock.calls.filter(([key]) => key === retryKey)).toEqual([]);
    store.delete(retryKey);
    await expect(runUsageRollupDue(at2, env)).rejects.toThrow("social_events");
    expect(redis.set.mock.calls.filter(([key]) => key === retryKey)).toEqual([[retryKey, "1", "EX", 36 * 3600, "NX"]]);
  });

  it("a completed run is one JSON line of counts", async () => {
    prismaMock.socialEvent.deleteMany.mockResolvedValue({ count: 3 });
    await runUsageRollupDue(at2, env);
    expect(events()).toEqual([
      expect.objectContaining({ event: "retention_run_completed", day: "2026-12-22", retention: expect.objectContaining({ socialEvents: 3 }) }),
    ]);
  });

  it("each event the job writes has its CloudWatch filter, and no other name is filtered", () => {
    const emitted = [...read("../src/jobs/usageRollup.ts").matchAll(/event: "([a-z_]+)"/g)].map((m) => m[1]);
    const filtered = [...read("../../../infra/terraform/env/retention_alarms.tf").matchAll(/event = "([a-z_]+)"/g)].map((m) => m[1]);
    expect(emitted.sort()).toEqual(["retention_run_completed", "retention_run_failed"]);
    expect(filtered.sort()).toEqual(emitted);
  });
});

describe("push messages and digest emails carry no excerpt", () => {
  const CANARIES = ["ExcerptCanary", "SenderCanary", "TitleCanary", "BodyCanary", "+971500000000"];
  beforeEach(emptyTables);
  afterEach(() => setEmailSender(null));

  it.each(["android", "ios"] as const)("a %s push built from an alert full of text carries none of it", (platform) => {
    for (const category of ["social_concern", "ai_concern", "sos"]) {
      const alert = {
        id: "a1", childId: "c1", severity: "critical", category, title: "TitleCanary", body: "BodyCanary",
        metadata: { contact: "SenderCanary", preview: "ExcerptCanary", phone: "+971500000000" },
      };
      const wire = JSON.stringify(FcmProvider.buildMessage("tok", buildParentAlertMessage(platform, alert)));
      for (const canary of CANARIES) expect(wire).not.toContain(canary);
    }
  });

  it("a digest gives counts of concerns, messages and calls, never their text or sender", async () => {
    prismaMock.family.findUnique.mockResolvedValue({ id: "f1", name: "Fam", timezone: "UTC" });
    prismaMock.digestPrefs.findUnique.mockResolvedValue(null);
    prismaMock.parent.findMany.mockResolvedValue([{ email: "parent@example.invalid" }]);
    prismaMock.child.findMany.mockResolvedValue([{ id: "c1", displayName: "Sam" }]);
    prismaMock.deviceApp.findMany.mockResolvedValue([]);
    prismaMock.appUsageDaily.findMany.mockResolvedValue([]);
    prismaMock.activityEvent.findMany.mockResolvedValue([
      { type: "sms", payload: { contact: "SenderCanary", body: "ExcerptCanary", number: "+971500000000" } },
      { type: "call", payload: { contact: "SenderCanary", number: "+971500000000" } },
    ]);
    prismaMock.socialEvent.count.mockResolvedValue(7);
    const sent: EmailMessage[] = [];
    setEmailSender({ send: async (message: EmailMessage) => { sent.push(message); return { ok: true, id: "m1" }; } } as never);

    await sendFamilyDigest("f1", "weekly");
    expect(sent.length).toBeGreaterThan(0);
    const wire = JSON.stringify(sent);
    expect(wire).toContain("Sam");
    expect(wire).toContain("7");
    for (const canary of CANARIES) expect(wire).not.toContain(canary);
    // The excerpt rows are only counted; reading them is what would put their text within reach of the mail.
    expect(prismaMock.socialEvent.findMany).not.toHaveBeenCalled();
  });
});
