import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { PlayUnavailable, PurchaseRejected, type PlayClient, type VerifiedPurchase } from "../src/lib/billing/google.js";
import { AppStoreUnavailable } from "../src/lib/billing/apple.js";
import { decryptSecret, encryptSecret } from "../src/lib/secretVault.js";

/**
 * #815: a lost store notice is repaired by asking Google again, on a real Postgres. Runs on the loopback, trust-only
 * osra_test_* database CI provides, in its own schema. Synthetic families and references, and a stand-in for Google.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "billing_recheck_815";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The re-check tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "billing_recheck_815");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});

const { prisma } = await import("../src/db.js");
const { AnswerOvertaken, entitlement, grantEntitlement, hashStoreRef, openStoreRef, refundEntitlement, revokeEntitlement } = await import("../src/lib/entitlement.js");
const { MAX_PER_RUN, runBillingRecheck, startBillingRecheckScheduler, stopBillingRecheckScheduler } = await import("../src/jobs/billingRecheck.js");
const { reportUnansweredRefunds } = await import("../src/jobs/unansweredRefunds.js");
const { keepUnansweredRefund } = await import("../src/lib/billing/googleRefund.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const HOUR = 3_600_000;
const DAY = 24 * HOUR;
let n = 0;
let now: Date;
let familyId: string;
let says: Record<string, Partial<VerifiedPurchase> | Error | (() => Promise<Partial<VerifiedPurchase> | void>)>;
let asked: string[];
let acknowledged: string[] = [];
let log: ReturnType<typeof vi.fn>;

const at = (ms: number) => new Date(now.getTime() + ms);
const newFamily = async () => (await prisma.family.create({ data: { name: "Re-check Test", region: "EU" } })).id;
const play: PlayClient = {
  verifySubscription: async (token) => {
    asked.push(token);
    const said = says[token];
    if (said instanceof Error) throw said;
    const answer = typeof said === "function" ? await said() : said;
    return {
      familyIdFromObfuscatedAccountId: null, state: "active", storeRef: token, expiryTime: at(29 * DAY).toISOString(),
      productId: "family.monthly", linkedStoreRef: null, autoRenews: true, acknowledgementState: "acknowledged",
      ...answer,
    };
  },
  acknowledgeSubscription: async (token) => { acknowledged.push(token); },
};
const purchase = (storeRef: string, expiresAt: Date, extra: object = {}) => ({
  familyId, source: "google_play" as const, productId: "family.monthly", expiresAt: expiresAt.toISOString(), autoRenews: true,
  storeRef, effectiveAt: at(-120 * DAY).toISOString(), cause: "test", ...extra,
});
const stored = (state: "active" | "grace" | "on_hold" | "paused", expiresAt: Date, extra: object = {}, ref = "token-1") =>
  grantEntitlement({ ...purchase(ref, expiresAt, extra), state });
const run = () => runBillingRecheck({ google_play: play }, () => now, log);
const row = (id = familyId) => prisma.familyPurchase.findFirstOrThrow({ where: { familyId: id } });
const plan = async () => (await entitlement(familyId)).plan;
/** What the job may touch besides the plan. */
const withoutClock = async () => ({ ...(await row()), nextCheckAt: null });

describeDatabase("asking Google again about a purchase whose notice got lost (real Postgres)", () => {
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
    await prisma.family.deleteMany();
    await prisma.refundedPurchase.deleteMany();
    n++;
    now = new Date();
    says = {};
    asked = [];
    log = vi.fn();
    familyId = await newFamily();
  });

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  it.each(["grace", "on_hold", "paused", "active"] as const)("gives the plan back to a family in %s that paid", async (state) => {
    await stored(state, at(-2 * HOUR));
    expect(await run()).toEqual({ asked: 1, repaired: 1, unchanged: 0, unresolved: 0 });
    expect(await plan()).toBe("family");
    expect(await row()).toMatchObject({ status: "active", cause: "recheck", nextCheckAt: null });
    expect(await run()).toMatchObject({ asked: 0 });
  });

  it("ends a plan only when Google says it ended", async () => {
    await stored("grace", at(-2 * HOUR));
    says["token-1"] = { state: "expired", expiryTime: at(-2 * HOUR).toISOString(), autoRenews: false };
    expect(await run()).toMatchObject({ repaired: 1 });
    expect(await plan()).toBeNull();
    expect(await row()).toMatchObject({ status: "expired" });
  });

  it.each([
    ["Google is down", new PlayUnavailable("verify_status_500"), "verify_status_500"],
    ["Google refuses our access", new PlayUnavailable("verify_credentials_refused_403"), "verify_credentials_refused_403"],
    ["the network fails, saying what was sent", new PlayUnavailable("transport:GET /tokens/token-1"), "transport"],
    ["Google does not know the purchase", new PurchaseRejected("verify_status_404"), "verify_status_404"],
    ["something else breaks, saying what was sent", new Error("failed for token-1"), "error"],
  ])("changes nothing when %s, and never logs the reference", async (_name, error, reason) => {
    await stored("grace", at(-2 * HOUR));
    const before = await withoutClock();
    says["token-1"] = error;
    expect(await run()).toEqual({ asked: 1, repaired: 0, unchanged: 0, unresolved: 1 });
    expect(await withoutClock()).toEqual(before);
    expect(await plan()).toBe("family");
    expect(log).toHaveBeenCalledWith("billing.recheck.unresolved", { source: "google_play", familyId, ref: before.storeRefHash, reason });
    expect(JSON.stringify(log.mock.calls)).not.toContain("token-1");
  });

  // The store dates a notice by its own event, which is usually before our question even when we hear of it after.
  it.each([-2000, 1000])("lets a notice that arrives during the question win, dated %i ms from it", async (ms) => {
    const effectiveAt = at(ms).toISOString();
    // Ended meanwhile, and Google's answer still says active.
    await stored("on_hold", at(-2 * HOUR));
    says["token-1"] = async () => {
      await revokeEntitlement({ ...purchase("token-1", at(-2 * HOUR), { effectiveAt }), state: "expired" });
    };
    expect(await run()).toEqual({ asked: 1, repaired: 0, unchanged: 1, unresolved: 0 });
    expect(await row()).toMatchObject({ status: "expired", cause: "test" });
    expect(await plan()).toBeNull();
    // Paid meanwhile, and Google's answer still says on hold.
    familyId = await newFamily();
    await stored("on_hold", at(-2 * HOUR), {}, "token-2");
    says["token-2"] = async () => {
      await stored("active", at(30 * DAY), { effectiveAt }, "token-2");
      return { state: "on_hold", expiryTime: at(-2 * HOUR).toISOString() };
    };
    expect(await run()).toMatchObject({ asked: 1, repaired: 0 });
    expect(await row()).toMatchObject({ status: "active", cause: "test", nextCheckAt: null });
    expect(await plan()).toBe("family");
  });

  it("lets a refund that arrives during the question win, however old the store dates it", async () => {
    await stored("grace", at(-2 * HOUR));
    says["token-1"] = async () => {
      await refundEntitlement(purchase("token-1", at(-2 * HOUR), { effectiveAt: at(-200 * DAY).toISOString(), cause: "refund" }));
      return { state: "expired", expiryTime: at(-2 * HOUR).toISOString() };
    };
    await run();
    expect(await row()).toMatchObject({ status: "refunded", cause: "refund" });
    await prisma.refundedPurchase.deleteMany();
  });

  it("writes nothing of a refund read from an answer that the row has moved past", async () => {
    await stored("active", at(DAY));
    const seen = await row();
    const refund = { ...purchase("token-1", at(DAY)), effectiveAt: now.toISOString(), cause: "refund" };
    await stored("active", at(2 * DAY), { effectiveAt: at(-2000).toISOString() });
    for (const ifStill of [seen, null]) await expect(refundEntitlement({ ...refund, ifStill })).rejects.toThrow(AnswerOvertaken);
    expect(await prisma.refundedPurchase.count()).toBe(0);
    expect(await plan()).toBe("family");
    expect(await refundEntitlement({ ...refund, ifStill: await row() })).toBe(familyId);
    expect(await plan()).toBeNull();
    await prisma.refundedPurchase.deleteMany();
  });

  // Mutant: leave the time of the claim out of `overtaken`.
  it("does not use an answer once the purchase is due to be asked about again", async () => {
    await stored("grace", at(-2 * HOUR));
    says["token-1"] = async () => {
      await prisma.familyPurchase.updateMany({ data: { nextCheckAt: at(5 * HOUR) } });
      return { state: "expired", expiryTime: at(-2 * HOUR).toISOString() };
    };
    expect(await run()).toMatchObject({ asked: 1, repaired: 0, unchanged: 1 });
    expect(await row()).toMatchObject({ status: "grace", nextCheckAt: at(5 * HOUR) });
  });

  // Mutant: undo a refund whenever none is on record, not only when the store reversed it.
  it("an old message never undoes a refund, even if its record is missing", async () => {
    await stored("active", at(DAY), { periodRef: "order-1" });
    await refundEntitlement({ ...purchase("token-1", at(DAY), { periodRef: "order-1" }), effectiveAt: now.toISOString(), cause: "refund" });
    await prisma.refundedPurchase.deleteMany();
    await stored("active", at(DAY), { periodRef: "order-1", effectiveAt: at(-60 * DAY).toISOString() });
    expect(await row()).toMatchObject({ status: "refunded" });
    expect(await plan()).toBeNull();
  });

  it("keeps counting the silence when Google repeats what we knew without a date", async () => {
    await stored("on_hold", at(-2 * HOUR));
    const before = await row();
    says["token-1"] = { state: "on_hold", expiryTime: null };
    expect(await run()).toMatchObject({ asked: 1, unchanged: 1 });
    expect((await row()).storeNewsAt).toEqual(before.storeNewsAt);
    expect((await row()).nextCheckAt).not.toBeNull();
  });

  it("acknowledges a payment Google still waits to hear about", async () => {
    acknowledged = [];
    await stored("on_hold", at(-2 * HOUR));
    says["token-1"] = { acknowledgementState: "pending" };
    await run();
    expect(acknowledged).toEqual(["token-1"]);
  });

  it.each([
    [new PlayUnavailable("transport:POST /tokens/token-1:acknowledge"), "transport"],
    [new Error("failed for token-1"), "error"],
  ])("gives the plan back and never logs the reference when telling Google fails", async (error, reason) => {
    await stored("on_hold", at(-2 * HOUR));
    says["token-1"] = { acknowledgementState: "pending" };
    const failing: PlayClient = { ...play, acknowledgeSubscription: async () => { throw error; } };
    expect(await runBillingRecheck({ google_play: failing }, () => now, log)).toMatchObject({ repaired: 1 });
    expect(log).toHaveBeenCalledWith("billing.recheck.acknowledge_failed", { productId: "family.monthly", reason });
    expect(JSON.stringify(log.mock.calls)).not.toContain("token-1");
  });

  it("keeps the reference encrypted, and refuses one that does not open or belongs to another row", async () => {
    await stored("grace", at(-2 * HOUR));
    const good = await row();
    expect(good.storeRefEnc).toMatch(/^enc1:/);
    expect(good.storeRefEnc).not.toContain("token-1");
    expect(openStoreRef(good)).toBe("token-1");
    for (const storeRefEnc of ["enc1:broken", "token-1", encryptSecret("token-of-another-family")]) {
      await prisma.familyPurchase.update({ where: { id: good.id }, data: { storeRefEnc, nextCheckAt: null } });
      expect(await run()).toEqual({ asked: 0, repaired: 0, unchanged: 0, unresolved: 1 });
      expect(await row()).toMatchObject({ status: "grace", storeRefEnc });
    }
    expect(asked).toEqual([]);
    expect(log).toHaveBeenCalledWith("billing.recheck.unresolved", expect.objectContaining({ reason: "reference_unreadable" }));
    // The next notice writes it anew.
    await stored("active", at(DAY), { effectiveAt: now.toISOString() });
    expect(decryptSecret((await row()).storeRefEnc)).toBe("token-1");
  });

  it("asks after 1, 2, 4, 8 and 16 hours of silence, then once a day, and stops after 100 days", async () => {
    const paidUntil = at(0);
    await stored("on_hold", paidUntil);
    says["token-1"] = { state: "on_hold", expiryTime: paidUntil.toISOString() };
    const hours: number[] = [];
    const start = now;
    for (let hour = 0; hour <= 102 * 24; hour += hour < 72 ? 0.5 : 12) {
      now = new Date(start.getTime() + hour * HOUR);
      if ((await run()).asked) hours.push(hour);
    }
    expect(hours.slice(0, 8)).toEqual([1, 2, 4, 8, 16, 32, 56, 84]);
    expect(hours.at(-1)).toBeLessThan(100 * 24);
    expect(hours.length).toBeLessThanOrEqual(105);
    expect((await row()).status).toBe("on_hold");
  }, 120_000);

  it("starts again at 1 hour, and counts the 100 days anew, when the store has news", async () => {
    await stored("paused", at(-90 * DAY));
    says["token-1"] = { state: "on_hold", expiryTime: at(-90 * DAY).toISOString() };
    expect(await run()).toMatchObject({ asked: 1, repaired: 1 });
    const start = now;
    const askedAfter = async (ms: number) => { now = new Date(start.getTime() + ms); return (await run()).asked; };
    says["token-1"] = { state: "on_hold", expiryTime: at(-90 * DAY).toISOString() };
    expect(await askedAfter(HOUR / 2)).toBe(0);
    expect(await askedAfter(HOUR)).toBe(1);
    expect(await askedAfter(1.5 * HOUR)).toBe(0);
    expect(await askedAfter(2 * HOUR)).toBe(1);
    expect(await askedAfter(99 * DAY)).toBe(1);
    expect(await askedAfter(101 * DAY)).toBe(0);
  });

  it("asks about a yearly plan whose last news is a year old", async () => {
    await stored("active", at(-2 * HOUR), { effectiveAt: at(-365 * DAY).toISOString() });
    expect(await run()).toMatchObject({ asked: 1, repaired: 1 });
  });

  it("leaves alone what needs no question", async () => {
    await stored("active", at(DAY));
    await stored("active", at(-2 * HOUR), { autoRenews: false }, "token-2");
    await stored("active", at(-HOUR / 2), {}, "token-3");
    await stored("grace", at(-101 * DAY), {}, "token-4");
    await stored("grace", at(-2 * HOUR), { source: "app_store" }, "token-5");
    expect(await run()).toEqual({ asked: 0, repaired: 0, unchanged: 0, unresolved: 0 });
  });

  it("asks about a purchase that another family's purchase replaced, instead of ending it unasked", async () => {
    const first = familyId;
    await stored("active", at(10 * DAY));
    familyId = await newFamily();
    await grantEntitlement({ ...purchase("token-2", at(30 * DAY)), state: "active", replacesStoreRef: "token-1", effectiveAt: at(-1000).toISOString() });
    expect((await row(first)).status).toBe("active");
    says["token-1"] = { state: "expired", expiryTime: at(-1000).toISOString() };
    expect(await run()).toMatchObject({ asked: 1, repaired: 1 });
    expect(asked).toEqual(["token-1"]);
    expect((await row(first)).status).toBe("expired");
    expect(await plan()).toBe("family");
  });

  it("asks once when two servers run at the same time", async () => {
    await stored("grace", at(-2 * HOUR));
    // Every server has read the same due row before any of them goes on.
    const find = prisma.familyPurchase.findMany.bind(prisma.familyPurchase);
    let waiting = 0;
    let release!: () => void;
    const all = new Promise<void>((resolve) => { release = resolve; });
    prisma.familyPurchase.findMany = ((async (args: never) => {
      const rows = await find(args);
      if (++waiting === 3) release();
      await all;
      return rows;
    }) as never);
    const runs = await Promise.all([run(), run(), run()]);
    prisma.familyPurchase.findMany = find as never;
    expect(asked).toEqual(["token-1"]);
    expect(runs.reduce((sum, r) => sum + r.asked, 0)).toBe(1);
  });

  it("stops asking for this run after three failures in a row, and is limited per run", async () => {
    for (let i = 0; i < 6; i++) {
      await stored("grace", at(-2 * HOUR), {}, `token-${i}`);
      says[`token-${i}`] = new PlayUnavailable("verify_status_503");
    }
    expect(await run()).toMatchObject({ asked: 3, unresolved: 3 });
    // The ones not asked yet come first next time.
    const firstThree = [...asked];
    asked = [];
    await run();
    expect(asked.some((token) => firstThree.includes(token))).toBe(false);
    expect(MAX_PER_RUN).toBe(100);
  });

  describe("the App Store", () => {
    const month = (periodRef: string, end: Date, extra: object = {}): VerifiedPurchase => ({
      familyIdFromObfuscatedAccountId: null, state: "active", storeRef: "100", periodRef, periodStart: new Date(end.getTime() - 30 * DAY).toISOString(),
      expiryTime: end.toISOString(), productId: "family.monthly", linkedStoreRef: null, autoRenews: true, acknowledgementState: "acknowledged", ...extra,
    });
    const bought = (state: "active" | "grace" | "on_hold", end: Date) =>
      grantEntitlement({ ...purchase("100", end, { source: "app_store", periodRef: "100", periodStart: new Date(end.getTime() - 30 * DAY).toISOString() }), state });
    let answer: VerifiedPurchase | Error;
    let meanwhile: (() => Promise<unknown>) | undefined;
    let askedApple: string[];
    const apple = async (ref: string) => {
      askedApple.push(ref);
      await meanwhile?.();
      if (answer instanceof Error) throw answer;
      return answer;
    };
    beforeEach(async () => {
      askedApple = [];
      meanwhile = undefined;
      await prisma.refundedPurchase.deleteMany();
    });
    const ask = () => runBillingRecheck({ google_play: play, app_store: apple }, () => now, log);
    const paidAgain = (extra: object) => grantEntitlement({
      ...purchase("100", at(28 * DAY), { source: "app_store", periodRef: "101", periodStart: at(-2 * DAY).toISOString(), ...extra }), state: "active",
    });

    it("gives the plan back when the family paid, without telling Google anything", async () => {
      await bought("on_hold", at(-2 * HOUR));
      answer = month("101", at(28 * DAY));
      expect(await runBillingRecheck({ google_play: play, app_store: apple }, () => now, log)).toMatchObject({ asked: 1, repaired: 1 });
      expect(await plan()).toBe("family");
      expect([askedApple, asked]).toEqual([["100"], []]);
    });

    it("ends the plan on a refund, and remembers it for that month only", async () => {
      await bought("grace", at(-2 * HOUR));
      answer = month("100", at(-2 * HOUR), { state: "refunded" });
      expect(await runBillingRecheck({ app_store: apple }, () => now, log)).toMatchObject({ repaired: 1 });
      expect(await row()).toMatchObject({ status: "refunded", cause: "recheck" });
      expect(await prisma.refundedPurchase.count()).toBeGreaterThan(0);
      await grantEntitlement({ ...purchase("100", at(28 * DAY), { source: "app_store", periodRef: "101", periodStart: at(-2 * DAY).toISOString(), effectiveAt: at(1000).toISOString() }), state: "active" });
      expect(await plan()).toBe("family");
    });

    it.each([new AppStoreUnavailable("status_500"), new PurchaseRejected("status_404")])("changes nothing on %s", async (error) => {
      await bought("grace", at(-2 * HOUR));
      const before = await withoutClock();
      answer = error;
      expect(await runBillingRecheck({ app_store: apple }, () => now, log)).toMatchObject({ unresolved: 1 });
      expect(await withoutClock()).toEqual(before);
      expect(log).toHaveBeenCalledWith("billing.recheck.unresolved", expect.objectContaining({ source: "app_store", reason: error.reason }));
    });

    it("lets an end that arrives during the question win", async () => {
      await bought("grace", at(-2 * HOUR));
      answer = month("100", at(DAY), { state: "grace" });
      meanwhile = () => revokeEntitlement({
        ...purchase("100", at(-2 * HOUR), { source: "app_store", periodRef: "100", effectiveAt: at(-2000).toISOString() }), state: "expired",
      });
      expect(await ask()).toMatchObject({ asked: 1, repaired: 0, unchanged: 1 });
      expect(await row()).toMatchObject({ status: "expired", cause: "test" });
    });

    it.each(["during the question", "before it"])("a refund that Apple took back %s stays taken back", async (when) => {
      await bought("grace", at(-2 * HOUR));
      await paidAgain({ effectiveAt: at(-DAY).toISOString() });
      await prisma.familyPurchase.updateMany({ data: { nextCheckAt: at(-1000) } });
      const reversal = () => paidAgain({ effectiveAt: at(-2000).toISOString(), reversesRefund: true });
      if (when === "before it") {
        await reversal();
        await prisma.familyPurchase.updateMany({ data: { nextCheckAt: at(-1000) } });
      } else meanwhile = reversal;
      // Apple's answer is from before the reversal.
      answer = month("101", at(28 * DAY), { state: "refunded", refundedAt: at(-60_000).getTime() });
      expect(await ask()).toMatchObject({ asked: 1, repaired: 0, unchanged: 1, unresolved: 0 });
      expect(await plan()).toBe("family");
      expect(await prisma.refundedPurchase.findMany()).toEqual([expect.objectContaining({ reversed: true })]);
    });

    // Mutant: do not hand the claimed row to the refund.
    it("a refund without a date of its own never outranks a reversal that arrives during the question", async () => {
      await bought("grace", at(-2 * HOUR));
      await paidAgain({ effectiveAt: at(-DAY).toISOString() });
      await prisma.familyPurchase.updateMany({ data: { nextCheckAt: at(-1000) } });
      meanwhile = () => paidAgain({ effectiveAt: at(-2000).toISOString(), reversesRefund: true });
      answer = month("101", at(28 * DAY), { state: "refunded" });
      expect(await ask()).toMatchObject({ asked: 1, repaired: 0, unchanged: 1, unresolved: 0 });
      expect(await plan()).toBe("family");
    });

    it("a long queue in one store leaves room for the other", async () => {
      await bought("grace", at(-2 * HOUR));
      const mine = await row();
      await prisma.familyPurchase.update({ where: { id: mine.id }, data: { nextCheckAt: at(-1000) } });
      // Never asked before, so they come first, and none of them can be asked now.
      await prisma.familyPurchase.createMany({ data: Array.from({ length: MAX_PER_RUN + 1 }, (_, i) => ({
        ...mine, heldCoverage: undefined, id: undefined, source: "google_play", storeRefHash: hashStoreRef(`token-${i}`), storeRefEnc: encryptSecret(`token-${i}`), nextCheckAt: null,
      })) });
      for (let i = 0; i <= MAX_PER_RUN; i++) says[`token-${i}`] = new PlayUnavailable("verify_status_503");
      answer = month("101", at(28 * DAY));
      expect(await ask()).toMatchObject({ asked: 4, repaired: 1, unresolved: 3 });
      expect(askedApple).toEqual(["100"]);
    });

    it("Google refunds that wait leave room for Apple in the same hour", async () => {
      await bought("grace", at(-2 * HOUR));
      const mine = await row();
      const tokens = Array.from({ length: MAX_PER_RUN + 1 }, (_, i) => `token-${i}`);
      await prisma.familyPurchase.createMany({ data: tokens.map((token) => ({
        ...mine, heldCoverage: undefined, id: undefined, source: "google_play", expiresAt: at(200 * DAY), storeRefHash: hashStoreRef(token), storeRefEnc: encryptSecret(token),
      })) });
      await prisma.unansweredRefund.deleteMany();
      for (const token of tokens) await keepUnansweredRefund({ storeRef: token, orderHash: hashStoreRef("order-1"), refundedAt: at(0).toISOString() }, at(-2 * HOUR));
      answer = month("101", at(28 * DAY));
      await ask();
      expect([askedApple, asked.length]).toEqual([["100"], MAX_PER_RUN / 2]);

      // Google alone: the refunds may take the whole hour, and then no purchase is asked about on top.
      await prisma.unansweredRefund.updateMany({ data: { nextTryAt: at(-1000) } });
      await stored("grace", at(-2 * HOUR), {}, "due");
      for (let i = 0; i < MAX_PER_RUN; i++) {
        await keepUnansweredRefund({ storeRef: `token-${i}`, orderHash: hashStoreRef("order-2"), refundedAt: at(0).toISOString() }, at(-2 * HOUR));
      }
      asked = [];
      await run();
      expect([asked.length, asked.includes("due")]).toEqual([MAX_PER_RUN, false]);
      await prisma.unansweredRefund.deleteMany();
    });

    // Mutant: end the whole run when Google is down.
    it("is asked even when Google is down and a Google refund waits", async () => {
      await stored("grace", at(-2 * HOUR));
      await prisma.unansweredRefund.deleteMany();
      await keepUnansweredRefund({ storeRef: "token-1", orderHash: hashStoreRef("order-1"), refundedAt: at(0).toISOString() }, at(-2 * HOUR));
      says["token-1"] = new PlayUnavailable("verify_status_503");
      await bought("grace", at(-2 * HOUR));
      answer = month("101", at(28 * DAY));
      expect(await ask()).toMatchObject({ repaired: 1 });
      expect([askedApple, asked]).toEqual([["100"], ["token-1"]]);
      await prisma.unansweredRefund.deleteMany();
    });

    it("asks nothing of a store that is named but missing", async () => {
      await bought("grace", at(-2 * HOUR));
      expect(await runBillingRecheck({ google_play: play, app_store: undefined }, () => now, log)).toMatchObject({ asked: 0 });
      expect((await row()).nextCheckAt).toBeNull();
    });

    it("a store that is down does not hold up the other one", async () => {
      for (let i = 0; i < 4; i++) {
        await stored("grace", at(-2 * HOUR), {}, `token-${i}`);
        says[`token-${i}`] = new PlayUnavailable("verify_status_503");
      }
      await bought("grace", at(-2 * HOUR));
      answer = month("101", at(28 * DAY));
      expect(await runBillingRecheck({ google_play: play, app_store: apple }, () => now, log)).toMatchObject({ asked: 4, repaired: 1, unresolved: 3 });
    });

    it("is not asked by a server that has no key", async () => {
      await bought("grace", at(-2 * HOUR));
      expect(await run()).toMatchObject({ asked: 0 });
      expect((await row()).nextCheckAt).toBeNull();
    });
  });

  describe("a refund Google could not explain (osra-security#230)", () => {
    const YEAR_END = 200 * DAY;
    const hash = hashStoreRef("token-1");
    const refund = (order: string | null = "order-1") => ({ storeRef: "token-1", orderHash: order && hashStoreRef(order), refundedAt: at(0).toISOString() });
    const heard = (periodRef: string) => stored("active", at(YEAR_END), { periodRef, effectiveAt: now.toISOString() });
    const kept = () => prisma.unansweredRefund.findMany();
    const down = new PlayUnavailable("verify_status_503");
    const report = () => reportUnansweredRefunds(now, log);
    beforeEach(async () => {
      await prisma.unansweredRefund.deleteMany();
      await prisma.refundedPurchase.deleteMany();
      // A yearly plan with months left: the re-check itself would never look at it.
      await stored("active", at(YEAR_END), { periodRef: "order-1" });
    });

    it.each([
      ["an earlier order: the plan stays", "order-2", "family", "active"],
      ["the current order: the plan ends", "order-1", null, "refunded"],
    ])("%s", async (_name, current, expected, status) => {
      const start = now;
      await keepUnansweredRefund(refund(), start);
      now = new Date(start.getTime() + 600_000);
      await keepUnansweredRefund(refund(), now);
      expect(await kept()).toEqual([expect.objectContaining({ tries: 2, firstTriedAt: start })]);

      // Google repeats nothing any more. Only what the database holds carries the refund over a day of failures.
      says["token-1"] = down;
      let tries = 0;
      for (let hour = 1; hour <= 25; hour++) {
        now = new Date(start.getTime() + hour * HOUR);
        const before = asked.length;
        await run();
        tries += asked.length - before;
        if (hour === 23) { await report(); expect(log).not.toHaveBeenCalledWith("billing.refund_unanswered", expect.anything()); }
      }
      expect(tries).toBe(5);
      expect(await plan()).toBe("family");
      await report();
      expect(log).toHaveBeenCalledWith("billing.refund_unanswered", { count: 1 });
      expect(await kept()).toHaveLength(1);

      says["token-1"] = { periodRef: current, expiryTime: at(YEAR_END).toISOString() };
      now = new Date(start.getTime() + 40 * HOUR);
      await run();
      expect(await plan()).toBe(expected);
      expect(await row()).toMatchObject({ status });
      expect(await kept()).toEqual([]);
      log.mockClear();
      await report();
      expect(log).not.toHaveBeenCalled();
      expect(JSON.stringify(log.mock.calls)).not.toMatch(/token-1|order-/);
    });

    it("an order remembered as refunded never gives the plan, though only its hash was kept", async () => {
      await keepUnansweredRefund(refund(), at(-2 * HOUR));
      says["token-1"] = { periodRef: "order-2", expiryTime: at(YEAR_END).toISOString() };
      await run();
      expect(await prisma.refundedPurchase.findMany()).toEqual([expect.objectContaining({ storeRefHash: hashStoreRef("order-1") })]);
    });

    it("ends the plan when Google no longer knows the purchase, as a notice does", async () => {
      await keepUnansweredRefund(refund(), at(-2 * HOUR));
      says["token-1"] = new PurchaseRejected("verify_status_410");
      await run();
      expect(await plan()).toBeNull();
      expect(await kept()).toEqual([]);
    });

    it("is only remembered when the family is gone, without asking", async () => {
      await keepUnansweredRefund(refund(), at(-2 * HOUR));
      await prisma.family.deleteMany();
      await run();
      expect([asked, await kept()]).toEqual([[], []]);
      expect(await prisma.refundedPurchase.count()).toBe(1);
    });

    it("that named no order does not wait for ever when no family has the purchase, and holds for the first order", async () => {
      await prisma.family.deleteMany();
      await keepUnansweredRefund(refund(null), at(-25 * HOUR));
      await run();
      expect([asked, await kept()]).toEqual([[], []]);
      await report();
      expect(log).not.toHaveBeenCalledWith("billing.refund_unanswered", expect.anything());
      familyId = await newFamily();
      expect((await heard("order-1")).state).toBe("refunded");
      now = at(1000);
      expect((await heard("order-1")).state).toBe("refunded");
      expect(await plan()).toBeNull();
      now = at(1000);
      expect((await heard("order-2")).state).toBe("active");
    });

    it("that named no order is a refund of the order we know, when Google no longer knows the purchase", async () => {
      await keepUnansweredRefund(refund(null), at(-2 * HOUR));
      says["token-1"] = new PurchaseRejected("verify_status_410");
      await run();
      expect(await plan()).toBeNull();
      now = at(1000);
      expect((await heard("order-1")).state).toBe("refunded");
    });

    it("waits when the family pays while Google is being asked, and is asked about again", async () => {
      await keepUnansweredRefund(refund(), at(-2 * HOUR));
      says["token-1"] = async () => {
        await stored("active", at(YEAR_END), { periodRef: "order-2", effectiveAt: at(-2000).toISOString() });
        return { periodRef: "order-1", expiryTime: at(YEAR_END).toISOString() };
      };
      await run();
      expect(await plan()).toBe("family");
      expect(await kept()).toHaveLength(1);
      expect(log).toHaveBeenCalledWith("billing.refund.unresolved", { reason: "overtaken" });
      says["token-1"] = { periodRef: "order-2", expiryTime: at(YEAR_END).toISOString() };
      now = at(DAY);
      await run();
      expect(await plan()).toBe("family");
      expect(await kept()).toEqual([]);
    });

    it("stays and is counted when the reference cannot be opened", async () => {
      await keepUnansweredRefund(refund(), at(-25 * HOUR));
      await prisma.familyPurchase.updateMany({ data: { storeRefEnc: null } });
      await run();
      await report();
      expect(await kept()).toHaveLength(1);
      expect(await plan()).toBe("family");
      expect(log).toHaveBeenCalledWith("billing.refund_unanswered", { count: 1 });
    });

    it("two servers ask once, and Google being down also stops the re-check of that hour", async () => {
      await keepUnansweredRefund(refund(), at(-2 * HOUR));
      await stored("grace", at(-2 * HOUR), {}, "token-2");
      says["token-1"] = down;
      await run();
      expect(asked).toEqual(["token-1"]);
      const first = await kept();
      const findMany = prisma.unansweredRefund.findMany.bind(prisma.unansweredRefund);
      const stale = [{ ...first[0], nextTryAt: at(-HOUR) }];
      (prisma.unansweredRefund as { findMany: unknown }).findMany = async () => stale;
      await run();
      (prisma.unansweredRefund as { findMany: unknown }).findMany = findMany;
      expect(asked.filter((token) => token === "token-1")).toHaveLength(1);
      expect(await kept()).toEqual(first);
      expect(hash).toBe(first[0].storeRefHash);
    });
  });

  it("asks no store unless it is switched on, but still counts unanswered refunds", async () => {
    vi.useFakeTimers({ toFake: ["setInterval", "clearInterval"] });
    const spy = vi.spyOn(console, "log").mockImplementation(() => undefined);
    await prisma.unansweredRefund.deleteMany();
    await keepUnansweredRefund({ storeRef: "token-9", orderHash: null, refundedAt: at(0).toISOString() }, new Date(Date.now() - 25 * HOUR));
    startBillingRecheckScheduler({ PLAY_RECHECK_ENABLED: "1", APPLE_RECHECK_ENABLED: "yes" });
    vi.advanceTimersByTime(HOUR);
    await vi.waitFor(() => expect(spy).toHaveBeenCalledWith(JSON.stringify({ event: "billing.refund_unanswered", count: 1 })));
    expect(await prisma.unansweredRefund.findFirstOrThrow()).toMatchObject({ tries: 1 });
    stopBillingRecheckScheduler();
    spy.mockRestore();
    vi.useRealTimers();
  });

  it("does not run where jobs are off", () => {
    const interval = vi.spyOn(globalThis, "setInterval");
    startBillingRecheckScheduler({ PLAY_RECHECK_ENABLED: "true", JOBS_ENABLED: "0" });
    expect(interval).not.toHaveBeenCalled();
    interval.mockRestore();
  });
});
