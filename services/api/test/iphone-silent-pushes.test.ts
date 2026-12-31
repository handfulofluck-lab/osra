import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  APPLE_UNINSTALL_PROBE_ENV,
  runDeviceUninstallProbe,
  uninstallProbeMinutesFor,
} from "../src/jobs/deviceSilence.js";
import { setDeviceWakeSender, setPushProviders, wakeDeviceDetached } from "../src/lib/push/notify.js";
import { RULE_WAKE_CLAIM_MS, RULE_WAKE_DELAY_MS } from "../src/lib/push/rule-wake.js";
import type { PushPlatform, PushProvider, PushResult } from "../src/lib/push/types.js";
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

/** Apple advises two or three silent pushes an hour. These rows count what we send to one iPhone. */

const START = new Date("2026-12-31T00:00:00.000Z").getTime();
const MINUTE = 60_000;
const redis = () => getRedis() as unknown as MockRedis;

/** Redis `SET ... NX` with expiry by the test's own clock. */
function keepClaims(now: () => number): void {
  const claims = new Map<string, number>();
  redis().set.mockImplementation(async (...args: unknown[]) => {
    const [key, , unit, length] = args as [string, string, string, number];
    if ((claims.get(key) ?? 0) > now()) return null;
    claims.set(key, now() + length * (unit === "EX" ? 1000 : 1));
    return "OK";
  });
}

class CountingProvider implements PushProvider {
  readonly canWakeDevices = true;
  sent = 0;
  constructor(readonly platform: PushPlatform) {}
  async send(): Promise<PushResult> {
    this.sent += 1;
    return { ok: true };
  }
}

beforeEach(() => {
  resetPrismaMock();
  setPushProviders([new CountingProvider("ios"), new CountingProvider("android")]);
  setDeviceWakeSender(null);
});

afterEach(() => {
  vi.useRealTimers();
  redis().set.mockReset();
  redis().set.mockResolvedValue("OK");
  setPushProviders(null);
  setDeviceWakeSender(null);
});

/** Runs the one-minute tick over [hours] and returns the minutes at which the device was asked. */
async function askedAt(platform: string, answers: boolean, hours = 24, env: NodeJS.ProcessEnv = {}): Promise<number[]> {
  let now = START;
  let lastSeen = START;
  const minutes: number[] = [];
  keepClaims(() => now);
  prismaMock.device.findMany.mockImplementation(async ({ where }: any) =>
    lastSeen < where.lastSeen.lt.getTime() && lastSeen >= where.lastSeen.gte.getTime()
      ? [{ id: "dev-1", lastSeen: new Date(lastSeen), pushToken: "token", platform }]
      : [],
  );
  setDeviceWakeSender(async () => {
    minutes.push((now - START) / MINUTE);
    if (answers) lastSeen = now;
    return { delivered: 1, clearedToken: false, skipped: null };
  });
  for (let minute = 1; minute <= hours * 60; minute += 1) {
    now = START + minute * MINUTE;
    await runDeviceUninstallProbe(new Date(now), env);
  }
  return minutes;
}

describe("the question whether OSRA is still installed", () => {
  // Mutant: give `ios` the minutes of the other platforms in `uninstallProbeMinutesFor` -> 288.
  it("asks an iPhone that answers once an hour, 24 times a day", async () => {
    expect(await askedAt("ios", true)).toHaveLength(24);
  });

  // Mutant: drop the platform check -> 24 on Android too.
  it("leaves Android as it was: every five minutes while it answers, then in widening steps", async () => {
    expect(await askedAt("android", true)).toHaveLength(288);
    expect(await askedAt("android", false)).toEqual([5, 10, 20, 40, 90, 180, 360, 720, 1440]);
  });

  // Mutant: skip iPhones in the probe altogether -> an iPhone without OSRA is never asked.
  it("still finds an iPhone that no longer answers, after an hour and then in the same widening steps", async () => {
    expect(await askedAt("ios", false)).toEqual([60, 90, 180, 360, 720, 1440]);
  });

  // Mutant: apply the hour after the fast path instead of before it -> first question at 60.
  it("keeps the fast way for a device that has just lost a protection", async () => {
    prismaMock.alert.findMany.mockResolvedValue([{ deviceId: "dev-1", metadata: { type: "protection_removed_for_uninstall" } }]);
    expect((await askedAt("ios", false, 1))[0]).toBeLessThanOrEqual(2);
  });

  it("takes 15 to 60 minutes from the environment and nothing else", () => {
    const minutes = (raw?: string) => uninstallProbeMinutesFor("ios", 5, raw === undefined ? {} : { [APPLE_UNINSTALL_PROBE_ENV]: raw });
    expect([minutes(), minutes(""), minutes("abc"), minutes("7.5")]).toEqual([60, 60, 60, 60]);
    expect([minutes("30"), minutes("15"), minutes("14"), minutes("0"), minutes("-5"), minutes("600")]).toEqual([30, 15, 15, 15, 15, 60]);
    for (const platform of ["android", "windows", "macos", undefined]) expect(uninstallProbeMinutesFor(platform, 5, {})).toBe(5);
  });
});

describe("rule changes within a few seconds", () => {
  let ios: CountingProvider;
  let android: CountingProvider;

  beforeEach(() => {
    vi.useFakeTimers({ now: START });
    ios = new CountingProvider("ios");
    android = new CountingProvider("android");
    setPushProviders([ios, android]);
    keepClaims(() => Date.now());
    prismaMock.device.findUnique.mockImplementation(async ({ where }: any) => ({
      id: where.id, pushToken: "5a".repeat(32), platform: where.id.startsWith("iphone") ? "ios" : "android",
    }));
  });

  const change = async (id: string, type = "rules_updated") => {
    wakeDeviceDetached(id, "cmd", type);
    await vi.advanceTimersByTimeAsync(0);
  };

  // Mutant: return false in `collectRuleWake` -> three pushes, the first one at once.
  it("cost an iPhone one push, three seconds after the first change", async () => {
    for (let i = 0; i < 3; i += 1) {
      await change("iphone-1");
      await vi.advanceTimersByTimeAsync(500);
    }
    expect(ios.sent).toBe(0);
    await vi.advanceTimersByTimeAsync(RULE_WAKE_DELAY_MS);
    expect(ios.sent).toBe(1);
  });

  // Mutant: a claim that lasts longer than the delay -> the later change gets no push.
  it("never leave a change without a push after it", async () => {
    expect(RULE_WAKE_CLAIM_MS).toBeLessThan(RULE_WAKE_DELAY_MS);
    await change("iphone-1");
    await vi.advanceTimersByTimeAsync(RULE_WAKE_DELAY_MS + 1);
    expect(ios.sent).toBe(1);
    await change("iphone-1");
    await vi.advanceTimersByTimeAsync(RULE_WAKE_DELAY_MS + 1);
    expect(ios.sent).toBe(2);
  });

  // Mutant: collect every type in `wakeForCommand` -> these wait.
  it("never hold back a command, even while a window is open", async () => {
    await change("iphone-1");
    const types = ["lock", "unlock", "pause", "resume", "pause_internet", "resume_internet", "ring", "stop_ring"];
    for (const [i, type] of types.entries()) {
      await change("iphone-1", type);
      expect(ios.sent, type).toBe(i + 1);
    }
  });

  it("are collected for each iPhone on its own, and not at all on Android", async () => {
    await change("iphone-1");
    await change("iphone-2");
    await change("android-1");
    await change("android-1");
    expect([ios.sent, android.sent]).toEqual([0, 2]);
    await vi.advanceTimersByTimeAsync(RULE_WAKE_DELAY_MS);
    expect(ios.sent).toBe(2);
  });

  it("go out at once when Redis does not answer", async () => {
    redis().set.mockRejectedValue(new Error("redis down"));
    await change("iphone-1");
    expect(ios.sent).toBe(1);
  });
});
