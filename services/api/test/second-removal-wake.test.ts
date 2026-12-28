import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { getRedis } from "../src/redis.js";
import { runSecondRemovalWake, startSecondRemovalWakeScheduler, stopSecondRemovalWakeScheduler } from "../src/jobs/secondRemovalWake.js";
import { setRevokedDeviceWakeSender, wakeRevokedDeviceDetached, type RevokedDeviceWakeTarget } from "../src/lib/push/notify.js";
import { SECOND_REMOVAL_WAKE_TTL_SECONDS, secondRemovalWakeKey } from "../src/lib/push/second-removal-wake.js";
import { MockRedis, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const START = Date.parse("2026-12-25T10:00:00.000Z");
const IPHONE: RevokedDeviceWakeTarget = { id: "dev-1", pushToken: "token-1", platform: "ios" };
const after = (seconds: number) => new Date(START + seconds * 1000);

describe("the second wake of a removed iPhone", () => {
  let keys: Map<string, string>;
  let due: Map<string, number>;
  let wakes: RevokedDeviceWakeTarget[];
  let redis: MockRedis & Record<"zadd" | "zrem" | "zrangebyscore", ReturnType<typeof vi.fn>>;

  beforeEach(() => {
    vi.useFakeTimers({ now: START, toFake: ["Date"] });
    resetPrismaMock();
    prismaMock.device.findFirst.mockResolvedValue(null);
    keys = new Map();
    due = new Map();
    wakes = [];
    redis = getRedis() as unknown as typeof redis;
    redis.get.mockImplementation(async (key: string) => keys.get(key) ?? null);
    redis.set.mockImplementation(async (...args: unknown[]) => { keys.set(String(args[0]), String(args[1])); return "OK"; });
    redis.del.mockImplementation(async (...names: string[]) => names.filter((name) => keys.delete(name)).length);
    redis.zadd = vi.fn(async (_set: string, score: number, member: string) => { due.set(member, score); return 1; });
    redis.zrem = vi.fn(async (_set: string, member: string) => (due.delete(member) ? 1 : 0));
    redis.zrangebyscore = vi.fn(async (_set: string, min: number, max: number) =>
      [...due].filter(([, score]) => score >= min && score <= max).map(([member]) => member));
    setRevokedDeviceWakeSender(async (target) => {
      wakes.push(target);
      return { delivered: 1, clearedToken: false, skipped: null };
    });
  });

  afterEach(() => {
    setRevokedDeviceWakeSender(null);
    vi.useRealTimers();
  });

  /** The removal as both callers do it: first wake at once, second one planned in the background. */
  async function remove(target: RevokedDeviceWakeTarget): Promise<void> {
    wakeRevokedDeviceDetached(target);
    await new Promise((resolve) => setImmediate(resolve));
  }

  it("goes out once, two minutes after the first, to the same phone", async () => {
    // Mutants: plan it with no delay; leave the claim out (a wake on every tick).
    await remove(IPHONE);
    expect(wakes).toEqual([IPHONE]);
    await runSecondRemovalWake(after(119));
    expect(wakes).toHaveLength(1);
    await runSecondRemovalWake(after(120));
    expect(wakes).toEqual([IPHONE, IPHONE]);
    await runSecondRemovalWake(after(150));
    expect(wakes).toHaveLength(2);
    expect([keys.size, due.size]).toEqual([0, 0]);
  });

  it("isn't sent when the phone was paired again in between", async () => {
    // Mutant: send without asking whether the token belongs to a device again.
    await remove(IPHONE);
    prismaMock.device.findFirst.mockResolvedValue({ id: "dev-2" });
    await runSecondRemovalWake(after(120));
    expect(wakes).toHaveLength(1);
    expect(prismaMock.device.findFirst).toHaveBeenCalledWith(expect.objectContaining({ where: { pushToken: "token-1" } }));
    prismaMock.device.findFirst.mockResolvedValue(null);
    await runSecondRemovalWake(after(150));
    expect(wakes).toHaveLength(1);
  });

  it("two servers at the same moment send it once", async () => {
    // Mutant: claim without looking at the answer of DEL.
    await remove(IPHONE);
    await Promise.all([runSecondRemovalWake(after(120)), runSecondRemovalWake(after(120))]);
    expect(wakes).toHaveLength(2);
  });

  it("is only for an iPhone with a push token", async () => {
    // Mutant: drop either half of the first line of planSecondRemovalWake.
    await remove({ ...IPHONE, platform: "android" });
    await remove({ ...IPHONE, platform: "macos" });
    await remove({ ...IPHONE, pushToken: null });
    expect(due.size).toBe(0);
    expect(keys.size).toBe(0);
  });

  it("the stored token goes away by itself, and a token that is gone is not an error", async () => {
    // Mutant: store the token without an end.
    await remove(IPHONE);
    expect(redis.set).toHaveBeenCalledWith(secondRemovalWakeKey("dev-1"), "token-1", "EX", SECOND_REMOVAL_WAKE_TTL_SECONDS);
    keys.clear();
    await runSecondRemovalWake(after(700));
    expect(wakes).toHaveLength(1);
    expect(due.size).toBe(0);
  });

  it("waits for the next tick when the database is away, and the other phones still get theirs", async () => {
    // Mutants: claim before asking the database (the wake is lost); no try inside the loop.
    vi.spyOn(console, "error").mockImplementation(() => undefined);
    await remove(IPHONE);
    await remove({ id: "dev-3", pushToken: "token-3", platform: "ios" });
    prismaMock.device.findFirst.mockRejectedValueOnce(new Error("down"));
    expect((await runSecondRemovalWake(after(120))).woken).toEqual(["dev-3"]);
    expect((await runSecondRemovalWake(after(150))).woken).toEqual(["dev-1"]);
  });

  it("a removal still succeeds when Redis can't plan the second wake, and the token isn't logged", async () => {
    // Mutant: no catch around the plan (an unhandled rejection stops the server).
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    redis.zadd.mockRejectedValue(new Error("token-1"));
    await remove(IPHONE);
    expect(wakes).toHaveLength(1);
    expect(warn).toHaveBeenCalledTimes(1);
    expect(JSON.stringify(warn.mock.calls)).not.toContain("token-1");
  });

  it("starts no timer in tests or when jobs are off", () => {
    const interval = vi.spyOn(globalThis, "setInterval");
    startSecondRemovalWakeScheduler({ NODE_ENV: "test" });
    startSecondRemovalWakeScheduler({ NODE_ENV: "production", JOBS_ENABLED: "0" });
    expect(interval).not.toHaveBeenCalled();
    interval.mockRestore();
    stopSecondRemovalWakeScheduler();
  });
});
