// #2027: US$100 a month for all texts, the last $25 only for SOS. Karim approved the numbers on 23 Dec 2026.
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// Stands in for the one SQL statement; `sms-spend-2027-db.test.ts` runs the real one.
const store = new Map<string, number>();
let databaseDown = false;
const refusedMonths = new Set<string>();
let markFails = false;
vi.mock("../src/db.js", () => ({
  prisma: {
    $queryRaw: async (_sql: TemplateStringsArray, month: string, micro: number, limit: number) => {
      if (databaseDown) throw new Error("db_down");
      const total = (store.get(month) ?? 0) + micro;
      if (store.has(month) && total > limit) return [];
      store.set(month, total);
      return [{ micro: BigInt(total) }];
    },
    smsSpend: {
      updateMany: async ({ where }: { where: { month: string } }) => {
        if (markFails) throw new Error("db_down");
        if (refusedMonths.has(where.month)) return { count: 0 };
        refusedMonths.add(where.month);
        return { count: 1 };
      },
    },
  },
}));

import { getSmsSender, type SmsMessage } from "../src/lib/sms/index.js";
import {
  SMS_SOS_REFUSED_EVENT,
  SMS_SPEND_EVENT,
  SpendLimitedSmsSender,
  estimateSmsCostUsd,
  reserveSmsSpend,
  smsPartCount,
  smsSpendMonth,
} from "../src/lib/sms/spend.js";

const NOW = new Date("2026-12-23T12:00:00.000Z");
const usd = (n: number) => Math.round(n * 1_000_000);
const code: SmsMessage = { to: "+971501112233", body: "OSRA code: 123456" };
const sos: SmsMessage = { ...code, purpose: "sos" };

describe("monthly SMS limit (#2027)", () => {
  let warn: ReturnType<typeof vi.spyOn>;
  beforeEach(() => {
    store.clear();
    databaseDown = false;
    refusedMonths.clear();
    markFails = false;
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
    store.set(smsSpendMonth(NOW), usd(74.95));
    expect(await reserveSmsSpend(code, NOW)).toBe(false);
    expect(store.get(smsSpendMonth(NOW))).toBe(usd(74.95));
    expect(await reserveSmsSpend(sos, NOW)).toBe(true);

    store.set(smsSpendMonth(NOW), usd(99.95));
    expect(await reserveSmsSpend(sos, NOW)).toBe(false);
    expect(store.get(smsSpendMonth(NOW))).toBe(usd(99.95));
  });

  it("starts again each month", async () => {
    store.set(smsSpendMonth(NOW), usd(100));
    expect(await reserveSmsSpend(code, new Date("2027-01-01T00:00:00.000Z"))).toBe(true);
    expect(store.get("2027-01")).toBe(usd(0.10809));
  });

  it("warns once each as the total passes $25, $50 and $75", async () => {
    for (const threshold of [25, 50, 75]) {
      store.set(smsSpendMonth(NOW), usd(threshold - 0.05));
      await reserveSmsSpend(sos, NOW);
      await reserveSmsSpend(sos, NOW);
    }
    const lines = warn.mock.calls.map((c: unknown[]) => JSON.parse(String(c[0])));
    expect(lines).toEqual([25, 50, 75].map((thresholdUsd) => ({ event: SMS_SPEND_EVENT, thresholdUsd, month: "2026-12" })));
  });

  // Mutant: leave the refusal as an ordinary log line, or alarm for a refused sign-in code.
  it("alarms once a month when an SOS text is refused, and never for a sign-in code", async () => {
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    store.set("2026-12", usd(100));
    await reserveSmsSpend(code, NOW);
    expect(error).not.toHaveBeenCalled();
    await reserveSmsSpend(sos, NOW);
    await reserveSmsSpend(sos, NOW);
    expect(error.mock.calls.map((c: unknown[]) => JSON.parse(String(c[0])))).toEqual([
      { event: SMS_SOS_REFUSED_EVENT, limitUsd: 100, month: "2026-12" },
    ]);
    markFails = true;
    await reserveSmsSpend(sos, NOW);
    expect(error).toHaveBeenCalledTimes(2);
  });

  it("sends nothing it could not count", async () => {
    vi.spyOn(console, "error").mockImplementation(() => undefined);
    databaseDown = true;
    expect(await reserveSmsSpend(sos, NOW)).toBe(false);
  });

  it("refuses a single message dearer than the limit, also as the first of a month", async () => {
    expect(await reserveSmsSpend({ ...sos, body: "a".repeat(153 * 1000) }, NOW)).toBe(false);
    expect(store.size).toBe(0);
  });

  it("never calls the provider for a refused message", async () => {
    const inner = { name: "aws", send: vi.fn(async () => ({ status: "accepted" as const })) };
    const sender = new SpendLimitedSmsSender(inner);
    store.set(smsSpendMonth(), usd(99.99));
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
    for (const event of [SMS_SPEND_EVENT, SMS_SOS_REFUSED_EVENT]) expect(tf).toContain(`{ $.event = \\"${event}\\" }`);
  });
});
