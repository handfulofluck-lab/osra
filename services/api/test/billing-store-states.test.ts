import { beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/redis.js", async () => {
  const { MockRedis } = await import("./helpers.js");
  const redis = new MockRedis();
  return { getRedis: () => redis, setJsonNx: vi.fn(async () => true), publishJson: vi.fn(async () => undefined) };
});

import { entitlement, hashStoreRef, setEntitlementStore } from "../src/lib/entitlement.js";
import { hasEnforcingPlan } from "../src/lib/planGate.js";
import { normaliseSubscriptionPurchase, type PlayClient } from "../src/lib/billing/google.js";
import { createMemorySeenMessages } from "../src/lib/billing/rtdn.js";
import { billingRoutes } from "../src/routes/billing.js";

/**
 * The store-state rules end to end: the real routes and the real entitlement store over an in-memory
 * table, with only Play and the push signature faked. No account, charge or network.
 */
const PRODUCT = "family.monthly";
const FUTURE = new Date(Date.now() + 30 * 86_400_000).toISOString();
const PAST = new Date(Date.now() - 86_400_000).toISOString();
const ACCOUNT = "a".repeat(32);

type Row = Record<string, any>;
let rows: Row[];
let refunded: Row[];
let replaced: Row[];

function installTables() {
  rows = [];
  refunded = [];
  replaced = [];
  const key = (where: Row) => where.source_storeRefHash as { source: string; storeRefHash: string };
  const byKey = (table: Row[], where: Row) =>
    table.find((r) => r.source === key(where).source && r.storeRefHash === key(where).storeRefHash) ?? null;
  const purchase = prismaMock.familyPurchase;
  purchase.findUnique.mockImplementation(async ({ where }: Row) => {
    const row = byKey(rows, where);
    return row ? { ...row } : null;
  });
  purchase.findMany.mockImplementation(async ({ where }: Row) => rows.filter((r) => r.familyId === where.familyId));
  purchase.findFirst.mockImplementation(async ({ where }: Row) =>
    rows.find((r) => r.familyId === where.familyId && r.source !== where.source.not && where.status.in.includes(r.status)
      && r.expiresAt > where.expiresAt.gt && !(r.source === where.NOT.source && r.storeRefHash === where.NOT.storeRefHash)) ?? null);
  purchase.create.mockImplementation(async ({ data }: Row) => { rows.push({ ...data }); return data; });
  purchase.update.mockImplementation(async ({ where, data }: Row) => Object.assign(byKey(rows, where)!, data));
  purchase.updateMany.mockImplementation(async ({ where, data }: Row) => {
    const hit = rows.filter((r) => r.familyId === where.familyId && r.source === where.source
      && r.storeRefHash === where.storeRefHash && where.status.in.includes(r.status));
    hit.forEach((r) => Object.assign(r, data));
    return { count: hit.length };
  });
  prismaMock.refundedPurchase.findUnique.mockImplementation(async ({ where }: Row) => byKey(refunded, where));
  prismaMock.refundedPurchase.upsert.mockImplementation(async ({ where, create }: Row) => {
    if (!byKey(refunded, where)) refunded.push(create);
    return create;
  });
  const replacedRow = (where: Row) => replaced.find((r) =>
    Object.entries(where.source_storeRefHash_familyId as Row).every(([k, v]) => r[k] === v)) ?? null;
  prismaMock.replacedPurchase.findUnique.mockImplementation(async ({ where }: Row) => replacedRow(where));
  prismaMock.replacedPurchase.findFirst.mockImplementation(async ({ where }: Row) =>
    replaced.find((r) => r.source === where.source && r.storeRefHash === where.storeRefHash && r.familyId !== where.familyId.not) ?? null);
  prismaMock.replacedPurchase.upsert.mockImplementation(async ({ where, create }: Row) => {
    if (!replacedRow(where)) replaced.push(create);
    return create;
  });
  prismaMock.family.findUnique.mockImplementation(async ({ where }: Row) =>
    where.id === "fam-1" || where.storeAccountId === ACCOUNT ? { id: "fam-1", storeAccountId: ACCOUNT, timezone: "UTC" } : null);
}

/** What Play answers per token; a row changes it between calls. */
let play: Record<string, Row>;
let acknowledged: string[];
let log: ReturnType<typeof vi.fn>;

function playSays(token: string, state: string, extra: Row = {}) {
  play[token] = {
    subscriptionState: `SUBSCRIPTION_STATE_${state}`,
    acknowledgementState: "ACKNOWLEDGEMENT_STATE_PENDING",
    externalAccountIdentifiers: { obfuscatedExternalAccountId: ACCOUNT },
    lineItems: [{ productId: PRODUCT, expiryTime: FUTURE, autoRenewingPlan: { autoRenewEnabled: true } }],
    ...extra,
  };
}

async function start() {
  const client: PlayClient = {
    verifySubscription: async (token) => normaliseSubscriptionPurchase(play[token], token),
    acknowledgeSubscription: async (token) => { acknowledged.push(token); },
  };
  const app = await buildApp((a) => billingRoutes(a, {
    play: client,
    verifyPushToken: async () => ({ email: "push@synthetic.invalid", subject: "1", issuer: "https://accounts.google.com" }),
    seen: createMemorySeenMessages(),
    log,
  }), "/v1/billing");
  let n = 0;
  return {
    verify: (token: string) => app.inject({
      method: "POST", url: "/v1/billing/google/verify", headers: authHeader(app), payload: { purchaseToken: token, productId: PRODUCT },
    }),
    push: (body: Row, at = Date.now()) => app.inject({
      method: "POST", url: "/v1/billing/google/rtdn", headers: { authorization: "Bearer push" },
      payload: { message: { messageId: `m-${n++}`, data: Buffer.from(JSON.stringify({ eventTimeMillis: String(at), ...body })).toString("base64") } },
    }),
  };
}
const event = (purchaseToken: string, notificationType = 4) => ({ subscriptionNotification: { purchaseToken, notificationType } });
const refund = (purchaseToken: string) => ({ voidedPurchaseNotification: { purchaseToken, productType: 1, refundType: 1 } });
const row = (token: string) => rows.find((r) => r.storeRefHash === hashStoreRef(token));

beforeAll(() => { process.env.JWT_SECRET = "test-only-secret"; });
beforeEach(() => {
  resetPrismaMock();
  setEntitlementStore(null);
  installTables();
  play = {};
  acknowledged = [];
  log = vi.fn();
});

describe("a payment that has not arrived gives no plan", () => {
  it("records a pending first payment without a plan or an acknowledgement, then grants when it clears", async () => {
    const app = await start();
    playSays("t1", "PENDING");
    expect((await app.verify("t1")).json()).toMatchObject({ state: "pending" });
    expect(await entitlement("fam-1")).toMatchObject({ plan: null, status: "pending", manage_on: "google_play" });
    expect(await hasEnforcingPlan("fam-1")).toBe(false);
    expect(acknowledged).toEqual([]);

    playSays("t1", "ACTIVE");
    expect((await app.push(event("t1"), Date.now() + 60_000)).statusCode).toBe(204);
    await app.verify("t1");
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active", auto_renews: true });
    expect(acknowledged).toContain("t1");
  });

  it("treats a first payment that never clears as no plan at all, not as an ended one", async () => {
    const app = await start();
    playSays("t1", "PENDING_PURCHASE_CANCELED");
    await app.verify("t1");
    expect(await entitlement("fam-1")).toMatchObject({ plan: null, status: "none" });
    expect(await hasEnforcingPlan("fam-1")).toBe(false);
    expect(acknowledged).toEqual([]);
  });

  it.each([["ON_HOLD", "on_hold"], ["PAUSED", "paused"]])("pauses the plan on %s and brings it back on recovery", async (state, status) => {
    const app = await start();
    playSays("t1", "ACTIVE");
    await app.verify("t1");
    playSays("t1", state, { lineItems: [{ productId: PRODUCT, expiryTime: PAST, autoRenewingPlan: { autoRenewEnabled: true } }] });
    await new Promise((r) => setTimeout(r, 5));
    await app.push(event("t1", 5));
    expect(await entitlement("fam-1")).toMatchObject({ plan: null, status, manage_on: "google_play" });
    expect(row("t1")!.familyId).toBe("fam-1");

    playSays("t1", "ACTIVE");
    await new Promise((r) => setTimeout(r, 5));
    await app.push(event("t1", 1));
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active" });
    expect(row("t1")!.endedAt).toBeNull();
  });

  it("keeps the plan through the store's grace period", async () => {
    const app = await start();
    playSays("t1", "IN_GRACE_PERIOD");
    await app.verify("t1");
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "grace" });
  });

  it.each(["PENDING", "ON_HOLD", "PAUSED", "EXPIRED"])("never acknowledges a purchase in %s, on either path", async (state) => {
    const app = await start();
    playSays("t1", state);
    await app.verify("t1");
    await app.push(event("t1"));
    expect(acknowledged).toEqual([]);
  });
});

describe("a refund is final for its purchase", () => {
  it("refuses a purchase refunded before any family was bound, though Play still says active", async () => {
    const app = await start();
    playSays("t1", "ACTIVE");
    await app.push(refund("t1"));
    expect((await app.verify("t1")).json()).toMatchObject({ state: "refunded" });
    expect(await entitlement("fam-1")).toMatchObject({ plan: null });
    expect(acknowledged).toEqual([]);
  });

  it("stays refunded after a restore and after a push that both read active", async () => {
    const app = await start();
    playSays("t1", "ACTIVE");
    await app.verify("t1");
    await app.push(refund("t1"));
    await new Promise((r) => setTimeout(r, 5));
    await app.verify("t1");
    await app.push(event("t1", 1));
    expect(row("t1")!.status).toBe("refunded");
    expect(await entitlement("fam-1")).toMatchObject({ plan: null, status: "ended" });
  });

  it("applies a refund whose event time is older than the last verification", async () => {
    const app = await start();
    playSays("t1", "ACTIVE");
    await app.verify("t1");
    await app.push(refund("t1"), Date.now() - 3_600_000);
    expect(row("t1")!.status).toBe("refunded");
  });

  it("does not hold the refund against a new purchase", async () => {
    const app = await start();
    playSays("t1", "ACTIVE");
    await app.push(refund("t1"));
    playSays("t2", "ACTIVE");
    await app.verify("t2");
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family" });
  });
});

describe("the store is told the plan was delivered only when it was", () => {
  const dated = (expiryTime?: string) => ({ lineItems: [{ productId: PRODUCT, expiryTime, autoRenewingPlan: { autoRenewEnabled: true } }] });
  const later = () => new Promise((r) => setTimeout(r, 5));

  it("a replaced purchase, after its replacement was refunded", async () => {
    const app = await start();
    playSays("t1", "ACTIVE", { acknowledgementState: "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED" });
    await app.verify("t1");
    playSays("t2", "ACTIVE", { linkedPurchaseToken: "t1", acknowledgementState: "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED" });
    await app.verify("t2");
    await app.push(refund("t2"));
    playSays("t1", "ACTIVE");
    await later();
    expect((await app.verify("t1")).json()).toMatchObject({ state: "superseded" });
    expect((await app.push(event("t1"))).statusCode).toBe(204);
    expect(acknowledged).toEqual([]);
    expect(await entitlement("fam-1")).toMatchObject({ plan: null });
  });

  it("an older active notice against a newer hold", async () => {
    const app = await start();
    playSays("t1", "ON_HOLD");
    await app.verify("t1");
    playSays("t1", "ACTIVE");
    await app.push(event("t1"), Date.now() - 60_000);
    expect(acknowledged).toEqual([]);
    expect(await entitlement("fam-1")).toMatchObject({ plan: null, status: "on_hold" });
  });

  it.each([["missing", undefined], ["past", PAST]])("an active purchase with a %s expiry", async (_name, expiry) => {
    const app = await start();
    playSays("t1", "ACTIVE", dated(expiry));
    expect((await app.verify("t1")).json()).toMatchObject({ state: "expired" });
    await app.push(event("t1"));
    expect(acknowledged).toEqual([]);
    expect(await entitlement("fam-1")).toMatchObject({ plan: null });
  });

  it("a purchase that does not qualify, though another one covers the family", async () => {
    const app = await start();
    playSays("t0", "ACTIVE", { acknowledgementState: "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED" });
    await app.verify("t0");
    playSays("t1", "ACTIVE", dated(PAST));
    expect((await app.verify("t1")).json()).toMatchObject({ state: "expired" });
    expect(acknowledged).toEqual([]);
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family" });
  });

  it("a purchase the store itself now reports as ended, though our newer row still reads active", async () => {
    const app = await start();
    playSays("t1", "ACTIVE", { acknowledgementState: "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED" });
    await app.verify("t1");
    playSays("t1", "EXPIRED");
    await app.push(event("t1"), Date.now() - 60_000);
    expect(acknowledged).toEqual([]);
  });

  it("but a purchase that is on is acknowledged, also by a later notice that changes nothing", async () => {
    const app = await start();
    playSays("t1", "ACTIVE", { acknowledgementState: "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED" });
    expect((await app.verify("t1")).json()).toMatchObject({ state: "active" });
    playSays("t1", "ACTIVE");
    await app.push(event("t1"), Date.now() - 60_000);
    expect(acknowledged).toEqual(["t1"]);
  });
});

describe("two store notices that collide in the database", () => {
  const real = () => prismaMock.$transaction.getMockImplementation()!;
  function collide(times: number, code = "P2034") {
    const run = real();
    let left = times;
    prismaMock.$transaction.mockImplementation(async (work: unknown) => {
      if (left-- > 0) throw Object.assign(new Error("conflict"), { code });
      return run(work);
    });
  }

  it.each(["P2034", "P2002"])("are tried again after two conflicts (%s) and then count once", async (code) => {
    const app = await start();
    playSays("t1", "ACTIVE");
    collide(2, code);
    expect((await app.verify("t1")).json()).toMatchObject({ state: "active" });
    expect(prismaMock.$transaction).toHaveBeenCalledTimes(3);
    expect(acknowledged).toEqual(["t1"]);
  });

  it("give up after a few attempts, without a plan or an acknowledgement, and ask the store to send it again", async () => {
    const app = await start();
    playSays("t1", "ACTIVE");
    collide(Infinity);
    expect((await app.verify("t1")).statusCode).toBe(503);
    expect(prismaMock.$transaction).toHaveBeenCalledTimes(6);
    expect((await app.push(event("t1"))).statusCode).toBe(503);
    expect(acknowledged).toEqual([]);
    expect(await entitlement("fam-1")).toMatchObject({ plan: null });
  });

  it("are the only thing tried again", async () => {
    const app = await start();
    playSays("t1", "ACTIVE");
    collide(1, "P1001");
    expect((await app.verify("t1")).statusCode).toBe(503);
    expect(prismaMock.$transaction).toHaveBeenCalledTimes(1);
  });
});

describe("one family, more than one purchase", () => {
  it("binds a plan change that only Play told us about, and retires the purchase it replaces", async () => {
    const app = await start();
    playSays("t1", "ACTIVE");
    await app.verify("t1");
    playSays("t2", "ACTIVE", { linkedPurchaseToken: "t1" });
    await app.push(event("t2"));
    expect(row("t2")).toMatchObject({ familyId: "fam-1", status: "active" });
    expect(row("t1")).toMatchObject({ status: "superseded" });
    expect(log).not.toHaveBeenCalledWith("billing.duplicate_family_plan", expect.anything());

    // A late event about the replaced purchase does not bring it back.
    await new Promise((r) => setTimeout(r, 5));
    await app.push(event("t1", 2));
    expect(row("t1")!.status).toBe("superseded");
  });

  it("does not retire the old purchase while the new one is unpaid", async () => {
    const app = await start();
    playSays("t1", "ACTIVE");
    await app.verify("t1");
    playSays("t2", "PENDING", { linkedPurchaseToken: "t1" });
    await app.verify("t2");
    expect(row("t1")!.status).toBe("active");
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active" });
  });

  describe.each(["verify", "push"])("a replacement first heard of by %s", (path) => {
    const hear = async (app: Awaited<ReturnType<typeof start>>, token: string) =>
      path === "verify" ? app.verify(token) : app.push(event(token, 13));
    const ended = { linkedPurchaseToken: "t1", acknowledgementState: "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED",
      lineItems: [{ productId: PRODUCT, expiryTime: PAST, autoRenewingPlan: { autoRenewEnabled: false } }] };

    it("after it had already expired still retires the old purchase, which is not acknowledged later", async () => {
      const app = await start();
      playSays("t1", "ACTIVE", { acknowledgementState: "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED" });
      await app.verify("t1");
      playSays("t2", "EXPIRED", ended);
      await hear(app, "t2");
      expect(row("t1")!.status).toBe("superseded");
      expect(await entitlement("fam-1")).toMatchObject({ plan: null, status: "ended" });

      playSays("t1", "ACTIVE");
      await new Promise((r) => setTimeout(r, 5));
      await app.push(event("t1"));
      expect(acknowledged).toEqual([]);
      expect(await entitlement("fam-1")).toMatchObject({ plan: null });
    });

    it("after it had already expired keeps an old purchase out that is seen later", async () => {
      const app = await start();
      playSays("t2", "EXPIRED", ended);
      await hear(app, "t2");
      playSays("t1", "ACTIVE");
      expect((await app.verify("t1")).json()).toMatchObject({ state: "superseded" });
      expect(acknowledged).toEqual([]);
      expect(await entitlement("fam-1")).toMatchObject({ plan: null });
    });

    it.each(["PENDING", "PENDING_PURCHASE_CANCELED"])("as %s leaves the old purchase alone", async (state) => {
      const app = await start();
      playSays("t1", "ACTIVE");
      await app.verify("t1");
      playSays("t2", state, { linkedPurchaseToken: "t1" });
      await hear(app, "t2");
      expect(row("t1")!.status).toBe("active");
      expect(replaced).toEqual([]);
      expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active" });
    });
  });

  it("records a double payment across stores once, keeps both, and leaves a free grant out of it", async () => {
    const app = await start();
    const other = { familyId: "fam-1", productId: PRODUCT, status: "active", expiresAt: new Date(FUTURE), autoRenews: true, lastVerifiedAt: new Date(0) };
    rows.push({ ...other, source: "grant", storeRefHash: "g" });
    playSays("t0", "ACTIVE");
    await app.verify("t0");
    expect(log).not.toHaveBeenCalledWith("billing.duplicate_family_plan", expect.anything());

    rows = rows.filter((r) => r.storeRefHash === "g");
    rows.push({ ...other, source: "app_store", storeRefHash: "x" });
    playSays("t1", "ACTIVE");
    await app.verify("t1");
    await new Promise((r) => setTimeout(r, 5));
    await app.verify("t1");
    const events = log.mock.calls.filter(([name]) => name === "billing.duplicate_family_plan");
    expect(events).toEqual([["billing.duplicate_family_plan", { familyId: "fam-1", source: "google_play", other: "app_store" }]]);
    expect(rows.filter((r) => r.status === "active")).toHaveLength(3);
  });

  it("logs a replacement across two families without saying whose", async () => {
    const app = await start();
    playSays("t1", "ACTIVE");
    await app.verify("t1");
    row("t1")!.familyId = "fam-2";
    playSays("t2", "ACTIVE", { linkedPurchaseToken: "t1" });
    await app.verify("t2");
    expect(log).toHaveBeenCalledWith("billing.replaced_across_families", { source: "google_play" });
    expect(row("t1")).toMatchObject({ familyId: "fam-2", status: "active" });
  });

  it("answers 403, not a retryable error, for a purchase bound to another family", async () => {
    const app = await start();
    playSays("t1", "ACTIVE");
    await app.verify("t1");
    row("t1")!.familyId = "fam-2";
    const res = await app.verify("t1");
    expect(res.statusCode).toBe(403);
    expect(res.json()).toEqual({ error: "purchase_owned_by_another_family" });
    expect(row("t1")!.familyId).toBe("fam-2");
  });
});
