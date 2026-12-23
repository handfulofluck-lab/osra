import { readFile } from "node:fs/promises";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #2027 against real Postgres: the one statement that holds all texts to US$100 a month. Two servers must never
 * both take the last cents. Mutant: read the total and write it in two steps, or drop the WHERE.
 * Runs on the loopback, trust-only osra_test_* database CI provides, in its own schema.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "sms_spend_2027";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (
  target &&
  (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) ||
    target.password)
) {
  throw new Error("The SMS spend test requires a dedicated, trust-only osra_test_* database on loopback");
}

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const u = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  u.searchParams.set("schema", "sms_spend_2027");
  return { prisma: new PrismaClient({ datasources: { db: { url: u.toString() } } }) };
});
vi.mock("../src/redis.js", () => ({
  getRedis: () => {
    throw new Error("redis is down");
  },
}));

const { prisma } = await import("../src/db.js");
const { reserveSmsSpend } = await import("../src/lib/sms/spend.js");

const NOW = new Date("2026-12-23T12:00:00.000Z");
const sos = { to: "+971501112233", body: "OSRA SOS", purpose: "sos" as const };
const code = { to: "+971501112233", body: "OSRA code" };
const PRICE = 108_090;

(databaseUrl ? describe.sequential : describe.skip)("monthly SMS limit on real Postgres (#2027)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$executeRawUnsafe(`CREATE SCHEMA "${SCHEMA}"`);
    const sql = await readFile(new URL("../prisma/migrations/0078_sms_spend/migration.sql", import.meta.url), "utf8");
    await prisma.$executeRawUnsafe(sql.replace(/^--.*$/gm, "").replace('"SmsSpend" (', `"${SCHEMA}"."SmsSpend" (`));
  }, 60_000);
  beforeEach(async () => {
    vi.spyOn(console, "warn").mockImplementation(() => undefined);
    await prisma.smsSpend.deleteMany();
  });
  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });
  const start = (micro: number) => prisma.smsSpend.create({ data: { month: "2026-12", micro } });
  const total = async () => Number((await prisma.smsSpend.findUniqueOrThrow({ where: { month: "2026-12" } })).micro);

  it("lets exactly one of many sends at once take the last room below $100", async () => {
    await start(100_000_000 - PRICE);
    const results = await Promise.all(Array.from({ length: 8 }, () => reserveSmsSpend(sos, NOW)));
    expect(results.filter(Boolean)).toHaveLength(1);
    expect(await total()).toBe(100_000_000);
  });

  it("refuses a sign-in code at $75 without counting it, while an SOS still goes out with Redis down", async () => {
    await start(75_000_000);
    expect(await reserveSmsSpend(code, NOW)).toBe(false);
    expect(await total()).toBe(75_000_000);
    expect(await reserveSmsSpend(sos, NOW)).toBe(true);
    expect(await total()).toBe(75_000_000 + PRICE);
  });

  it("alarms exactly once when many SOS texts are refused at the same time", async () => {
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    error.mockClear();
    await start(100_000_000);
    const results = await Promise.all(Array.from({ length: 8 }, () => reserveSmsSpend(sos, NOW)));
    expect(results).not.toContain(true);
    expect(error).toHaveBeenCalledTimes(1);
    expect(String(error.mock.calls[0][0])).toContain('"sms_sos_refused"');
  });

  it("counts every one of the month's first sends when they arrive together", async () => {
    await Promise.all(Array.from({ length: 5 }, () => reserveSmsSpend(sos, NOW)));
    expect(await total()).toBe(5 * PRICE);
  });
});
