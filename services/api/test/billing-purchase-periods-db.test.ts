import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import type { EntitlementState } from "../src/lib/entitlement.js";

/**
 * #621: refunds and reversals find the paid period they name, in any order, on a real Postgres and through the
 * real serializable transaction. Runs on the loopback, trust-only osra_test_* database CI provides, in its own
 * schema. Synthetic families and references only; no store is called.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "purchase_periods_621";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The purchase period tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "purchase_periods_621");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});

const { prisma } = await import("../src/db.js");
const { entitlement, grantEntitlement, hashStoreRef, refundEntitlement, reverseRefund, revokeEntitlement } = await import("../src/lib/entitlement.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const DAY = 86_400_000;
const T0 = Date.now();
let n = 0;
let familyId: string;

/** One subscription, one id for life: three months of it. `now` is inside B, or just after A when A is in grace. */
const PERIODS = { A: [-31, -1], B: [-1, 29], C: [29, 59] } as const;
type Period = keyof typeof PERIODS;
type Kind = "active" | "grace" | "expired" | "refund" | "reversal";
/** A message about a period, signed at minute `at`. Delivery order is the array order; signing order is `at`. */
interface Message { kind: Kind; period: Period; at: number }
const m = (kind: Kind, period: Period, at: number): Message => ({ kind, period, at });
const day = (d: number) => new Date(T0 + d * DAY).toISOString();
const UNTIL = Object.fromEntries(Object.entries(PERIODS).map(([p, [, end]]) => [p, day(end)])) as Record<Period, string>;

async function deliver({ kind, period, at }: Message): Promise<void> {
  const base = {
    familyId, source: "app_store" as const, productId: "family.monthly", autoRenews: true, storeRef: `life-${n}`,
    periodRef: `${period}-${n}`, periodStart: day(PERIODS[period][0]), expiresAt: UNTIL[period],
    effectiveAt: new Date(T0 - 3_600_000 + at * 60_000).toISOString(), cause: kind,
  };
  if (kind === "refund") await refundEntitlement(base);
  else if (kind === "expired") await revokeEntitlement({ ...base, state: "expired" });
  else if (kind === "grace") await grantEntitlement({ ...base, state: "grace", expiresAt: day(2) });
  else await grantEntitlement({ ...base, state: "active", ...(kind === "reversal" ? { reversesRefund: true as const } : {}) });
}
const orders = <T,>(items: T[]): T[][] =>
  items.length < 2 ? [items] : items.flatMap((x, i) => orders([...items.slice(0, i), ...items.slice(i + 1)]).map((rest) => [x, ...rest]));
const newFamily = async () => {
  n++;
  familyId = (await prisma.family.create({ data: { name: "Purchase Period Test", region: "EU" } })).id;
};
const until = async () => (await entitlement(familyId)).until;
const row = () => prisma.familyPurchase.findFirstOrThrow({ where: { familyId } });

describeDatabase("a refund or a reversal touches only the paid period it names (real Postgres)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: target!.toString() }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);

  beforeEach(async () => {
    await newFamily();
  });

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  const stories: [string, Message[], string | null][] = [
    ["the period in grace is refunded", [m("grace", "A", 1), m("refund", "A", 2)], null],
    ["the period in grace is refunded, and that is reversed", [m("grace", "A", 1), m("refund", "A", 2), m("reversal", "A", 3)], null],
    ["the running month is refunded", [m("active", "B", 1), m("refund", "B", 2)], null],
    ["the running month is refunded and reversed", [m("active", "B", 1), m("refund", "B", 2), m("reversal", "B", 3)], UNTIL.B],
    ["the running month is refunded and reversed, and heard of again (osra-security#233)",
      [m("refund", "B", 2), m("reversal", "B", 3), m("active", "B", 4)], UNTIL.B],
    ["the same, with a word from before the refund too",
      [m("active", "B", 1), m("refund", "B", 2), m("reversal", "B", 3), m("active", "B", 4)], UNTIL.B],
    ["the running month is refunded and reversed, and ends after that",
      [m("active", "B", 1), m("refund", "B", 2), m("reversal", "B", 3), m("expired", "B", 4)], null],
    ["the running month is reversed, heard of again and refunded for good",
      [m("reversal", "B", 3), m("active", "B", 4), m("refund", "B", 5)], null],
    ["the running month ends between its refund and the reversal",
      [m("refund", "B", 2), m("expired", "B", 3), m("reversal", "B", 4)], UNTIL.B],
    ["a refund and its reversal, with the next month paid in between",
      [m("refund", "B", 2), m("active", "C", 3), m("reversal", "B", 4)], UNTIL.C],
    ["the running month is refunded, reversed and refunded again",
      [m("active", "B", 1), m("refund", "B", 2), m("reversal", "B", 3), m("refund", "B", 4)], null],
    ["an earlier month is refunded", [m("active", "A", 1), m("active", "B", 2), m("refund", "A", 3)], UNTIL.B],
    ["an earlier month is refunded and reversed", [m("active", "B", 1), m("refund", "A", 2), m("reversal", "A", 3)], UNTIL.B],
    ["a renewal comes between a refund and its reversal",
      [m("active", "A", 1), m("refund", "A", 2), m("active", "B", 3), m("reversal", "A", 4)], UNTIL.B],
    ["the renewal that ended a grace period is refunded", [m("grace", "A", 1), m("active", "B", 2), m("refund", "B", 3)], null],
    ["the month before ended before the renewal", [m("expired", "A", 1), m("active", "B", 2), m("refund", "A", 3)], UNTIL.B],
    ["a late word about the month before does not outrank a reversal",
      [m("refund", "B", 2), m("reversal", "B", 3), m("expired", "A", 5)], UNTIL.B],
    ["an early renewal, with the month before it reversed", [m("active", "C", 1), m("refund", "B", 2), m("reversal", "B", 3)], UNTIL.C],
  ];

  for (const [story, messages, expected] of stories) {
    it(`${story}: every order of delivery, once and twice, ends the same`, async () => {
      for (const order of orders(messages)) {
        for (const delivered of [order, order.flatMap((x) => [x, x]), [...order, ...order]]) {
          await newFamily();
          for (const message of delivered) await deliver(message);
          expect(await until(), delivered.map((x) => `${x.kind} ${x.period}`).join(", ")).toBe(expected);
        }
      }
    }, 120_000);
  }

  it("a reversal before any family is known still beats a late copy of the refund", async () => {
    await reverseRefund("app_store", `B-${n}`, new Date(T0 - 60_000).toISOString());
    await deliver(m("refund", "B", 2));
    await deliver(m("active", "B", 1));
    expect(await until()).toBe(UNTIL.B);
  });

  it("two messages at the same moment, the refund and the renewal after it, keep the renewal", async () => {
    for (let i = 0; i < 5; i++) {
      await newFamily();
      await deliver(m("active", "A", 1));
      await Promise.all([deliver(m("refund", "A", 2)), deliver(m("active", "B", 3))]);
      expect(await until()).toBe(UNTIL.B);
    }
  });

  describe("a row from before periods were stored", () => {
    const old = (status: EntitlementState, expiresAt: string) => prisma.familyPurchase.create({ data: {
      familyId, source: "app_store", productId: "family.monthly", storeRefHash: hashStoreRef(`life-${n}`), status,
      expiresAt, autoRenews: true, lastVerifiedAt: new Date(T0 - 7_200_000), cause: "old",
    } });

    it("in grace: a refund of its own month ends it, a refund of the month before does not", async () => {
      await old("grace", day(2));
      await deliver(m("refund", "A", 1));
      expect(await until()).toBeNull();

      await newFamily();
      await old("grace", day(29 + 28));
      await deliver(m("refund", "A", 1));
      expect(await until()).toBe(day(29 + 28));
      await deliver(m("refund", "B", 2));
      expect(await until()).toBeNull();
    });

    it("active: an earlier month refunded and reversed leaves it, and its next message names its period", async () => {
      await old("active", UNTIL.B);
      await deliver(m("refund", "A", 1));
      await deliver(m("reversal", "A", 2));
      expect(await until()).toBe(UNTIL.B);
      expect(await row()).toMatchObject({ periodRefHash: null, periodStartedAt: null });
      await deliver(m("active", "B", 3));
      expect(await row()).toMatchObject({ periodRefHash: hashStoreRef(`B-${n}`), periodStartedAt: new Date(day(-1)) });
    });
  });
});
