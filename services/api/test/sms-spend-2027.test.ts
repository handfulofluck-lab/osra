// #2027: US$100 a month for all texts, the last $25 only for SOS. Karim approved the numbers on 23 Dec 2026.
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const store = new Map<string, number>();
let redisDown = false;
const add = (key: string, by: number) => {
  if (redisDown) throw new Error("redis_down");
  store.set(key, (store.get(key) ?? 0) + by);
  return store.get(key)!;
};
const fakeRedis = {
  incrby: vi.fn(async (key: string, by: number) => add(key, by)),
  decrby: vi.fn(async (key: string, by: number) => add(key, -by)),
  expire: vi.fn(async () => 1),
};
vi.mock("../src/redis.js", () => ({ getRedis: () => fakeRedis }));

import { getSmsSender, type SmsMessage } from "../src/lib/sms/index.js";
import {
  SMS_SPEND_EVENT,
  SpendLimitedSmsSender,
  estimateSmsCostUsd,
  reserveSmsSpend,
  resetSmsSpendFallbackForTest,
  smsPartCount,
  smsSpendKey,
} from "../src/lib/sms/spend.js";

const NOW = new Date("2026-12-23T12:00:00.000Z");
const usd = (n: number) => Math.round(n * 1_000_000);
const code: SmsMessage = { to: "+971501112233", body: "OSRA code: 123456" };
const sos: SmsMessage = { ...code, purpose: "sos" };

describe("monthly SMS limit (#2027)", () => {
  let warn: ReturnType<typeof vi.spyOn>;
  beforeEach(() => {
    store.clear();
    redisDown = false;
    fakeRedis.expire.mockClear();
    resetSmsSpendFallbackForTest();
    warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
  });
  afterEach(() => vi.restoreAllMocks());

  it("counts billed parts the way SMS is billed", () => {
    expect(smsPartCount("a".repeat(160))).toBe(1);
    expect(smsPartCount("a".repeat(161))).toBe(2);
    expect(smsPartCount("€".repeat(80))).toBe(1);
    expect(smsPartCount("€".repeat(81))).toBe(2);
    expect(smsPartCount("ل".repeat(70))).toBe(1);
    expect(smsPartCount("ل".repeat(71))).toBe(2);
    expect(smsPartCount("ل".repeat(135))).toBe(3);
  });

  it("prices by country, and counts a number it has no price for at the dearest rate", () => {
    expect(estimateSmsCostUsd("+971501112233", "hi")).toBeCloseTo(0.10809);
    expect(estimateSmsCostUsd("+201099887766", "hi")).toBeCloseTo(0.31384);
    expect(estimateSmsCostUsd("+12025550123", "hi")).toBeCloseTo(0.02683);
    expect(estimateSmsCostUsd("+18765550123", "hi")).toBeCloseTo(0.64857);
    expect(estimateSmsCostUsd("+79991112233", "hi")).toBeCloseTo(0.64857);
  });

  // Mutant: one limit for every message, or a refused message left in the count.
  it("stops sign-in codes at $75, keeps SOS going to $100, and does not count what it refused", async () => {
    store.set(smsSpendKey(NOW), usd(74.95));
    expect(await reserveSmsSpend(code, NOW)).toBe(false);
    expect(store.get(smsSpendKey(NOW))).toBe(usd(74.95));
    expect(await reserveSmsSpend(sos, NOW)).toBe(true);

    store.set(smsSpendKey(NOW), usd(99.95));
    expect(await reserveSmsSpend(sos, NOW)).toBe(false);
    expect(store.get(smsSpendKey(NOW))).toBe(usd(99.95));
  });

  it("starts again each month and lets the old count expire", async () => {
    store.set(smsSpendKey(NOW), usd(100));
    expect(await reserveSmsSpend(code, new Date("2027-01-01T00:00:00.000Z"))).toBe(true);
    expect(fakeRedis.expire).toHaveBeenCalledWith("sms:spend:2027-01", 40 * 24 * 3600);
  });

  it("warns once each as the total passes $25, $50 and $75", async () => {
    for (const threshold of [25, 50, 75]) {
      store.set(smsSpendKey(NOW), usd(threshold - 0.05));
      await reserveSmsSpend(sos, NOW);
      await reserveSmsSpend(sos, NOW);
    }
    const lines = warn.mock.calls.map((c: unknown[]) => JSON.parse(String(c[0])));
    expect(lines).toEqual([25, 50, 75].map((thresholdUsd) => ({ event: SMS_SPEND_EVENT, thresholdUsd, month: "2026-12" })));
  });

  it("still sends while Redis is down, up to $25 per server process", async () => {
    redisDown = true;
    let sent = 0;
    while (sent < 1000 && (await reserveSmsSpend(sos, NOW))) sent += 1;
    expect(sent).toBe(Math.floor(25 / 0.10809));
  });

  it("never calls the provider for a refused message", async () => {
    const inner = { name: "aws", send: vi.fn(async () => ({ status: "accepted" as const })) };
    const sender = new SpendLimitedSmsSender(inner);
    store.set(smsSpendKey(), usd(99.99));
    expect(await sender.send(sos)).toEqual({ status: "temporarily_failed", reason: "monthly_spend_limit" });
    expect(inner.send).not.toHaveBeenCalled();
    store.clear();
    expect(await sender.send(sos)).toEqual({ status: "accepted" });
    expect(warn.mock.calls.flat().join(" ")).not.toContain("971501112233");
  });

  // Mutant: hand out the AWS sender without the limit.
  it("puts the limit on the real AWS sender", () => {
    expect(getSmsSender({ SMS_PROVIDER: "aws", AWS_REGION: "eu-central-1" })).toBeInstanceOf(SpendLimitedSmsSender);
  });

  it("the alarm matches the event the API writes", () => {
    const tf = readFileSync(
      fileURLToPath(new URL("../../../infra/terraform/env/sms_spend_alarms.tf", import.meta.url)),
      "utf8",
    );
    expect(tf).toContain(`{ $.event = \\"${SMS_SPEND_EVENT}\\" }`);
  });
});
