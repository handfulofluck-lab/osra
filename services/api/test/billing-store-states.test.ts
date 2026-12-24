import { beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { Prisma } from "@prisma/client";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/redis.js", async () => {
  const { MockRedis } = await import("./helpers.js");
  const redis = new MockRedis();
  return { getRedis: () => redis, setJsonNx: vi.fn(async () => true), publishJson: vi.fn(async () => undefined) };
});

import { entitlement, hashStoreRef, setEntitlementStore } from "../src/lib/entitlement.js";
import { hasEnforcingPlan } from "../src/lib/planGate.js";
import { PlayUnavailable, PurchaseRejected, normaliseSubscriptionPurchase, type PlayClient } from "../src/lib/billing/google.js";
import { createMemorySeenMessages } from "../src/lib/billing/rtdn.js";
import { billingRoutes } from "../src/routes/billing.js";
import { installPurchaseTables, type PurchaseTables, type Row } from "./purchaseTables.js";

/**
 * The store-state rules end to end: the real routes and the real entitlement store over an in-memory
 * table, with only Play and the push signature faked. No account, charge or network.
 */
const PRODUCT = "family.monthly";
const FUTURE = new Date(Date.now() + 30 * 86_400_000).toISOString();
const PAST = new Date(Date.now() - 86_400_000).toISOString();
const ACCOUNT = "a".repeat(32);

/** What Play answers per token; a row changes it between calls. */
let play: Record<string, Row | Error>;
/** Happens once, after Play has made up its answer and before we have it. */
let meanwhile: (() => Promise<unknown>) | undefined;
let acknowledged: string[];
let tables: PurchaseTables;
let log: ReturnType<typeof vi.fn>;

const items = (latestSuccessfulOrderId?: string, expiryTime = FUTURE) =>
  [{ productId: PRODUCT, expiryTime, latestSuccessfulOrderId, autoRenewingPlan: { autoRenewEnabled: true } }];

function playSays(token: string, state: string, extra: Row = {}) {
  play[token] = {
    subscriptionState: `SUBSCRIPTION_STATE_${state}`,
    acknowledgementState: "ACKNOWLEDGEMENT_STATE_PENDING",
    externalAccountIdentifiers: { obfuscatedExternalAccountId: ACCOUNT },
    lineItems: items(`GPA.${token}`),
    ...extra,
  };
}

async function start() {
  const client: PlayClient = {
    verifySubscription: async (token) => {
      const answer = play[token];
      if (answer instanceof Error) throw answer;
      const happens = meanwhile;
      meanwhile = undefined;
      await happens?.();
      return normaliseSubscriptionPurchase(answer, token);
    },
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
const refund = (purchaseToken: string, orderId?: string) => ({ voidedPurchaseNotification: { purchaseToken, orderId, productType: 1, refundType: 1 } });
const row = (token: string) => tables.rows.find((r) => r.storeRefHash === hashStoreRef(token));

beforeAll(() => { process.env.JWT_SECRET = "test-only-secret"; });
beforeEach(() => {
  resetPrismaMock();
  setEntitlementStore(null);
  tables = installPurchaseTables(ACCOUNT);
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

describe("a Google refund touches only the order it names (osra-security#230)", () => {
  const later = () => new Promise((r) => setTimeout(r, 5));
  const FIRST = "GPA.1";
  const SECOND = "GPA.1..0";
  const THIRD = "GPA.1..1";
  const paid = async (order?: string) => {
    const app = await start();
    playSays("t1", "ACTIVE", { lineItems: items(order) });
    await app.verify("t1");
    await later();
    return app;
  };
  const renewed = async (app: Awaited<ReturnType<typeof start>>, order: string) => {
    playSays("t1", "ACTIVE", { lineItems: items(order) });
    await later();
    return app.push(event("t1", 2));
  };

  it("an earlier month: the running month and the next renewal keep the plan", async () => {
    const app = await paid(SECOND);
    expect((await app.push(refund("t1", FIRST))).statusCode).toBe(204);
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active" });
    await renewed(app, THIRD);
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active" });
  });

  it("the running month: the plan ends and stays off, until a later month is paid", async () => {
    const app = await paid(SECOND);
    await app.push(refund("t1", SECOND));
    await later();
    await app.push(event("t1", 1));
    expect((await app.verify("t1")).json()).toMatchObject({ state: "refunded" });
    expect(await entitlement("fam-1")).toMatchObject({ plan: null, status: "ended" });
    await renewed(app, THIRD);
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active" });
  });

  it("the month the row knows, when the notice of the next payment was lost", async () => {
    const app = await paid(FIRST);
    playSays("t1", "ACTIVE", { lineItems: items(SECOND) });
    await app.push(refund("t1", FIRST));
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active" });
    await later();
    await app.push(refund("t1", SECOND));
    expect(await entitlement("fam-1")).toMatchObject({ plan: null, status: "ended" });
  });

  it("the newest month, when the notice of its payment was lost", async () => {
    const app = await paid(FIRST);
    playSays("t1", "ACTIVE", { lineItems: items(SECOND) });
    await app.push(refund("t1", SECOND));
    expect(await entitlement("fam-1")).toMatchObject({ plan: null, status: "ended" });
  });

  it("an earlier month of a subscription that has ended by now: Play's state counts", async () => {
    const app = await paid(SECOND);
    playSays("t1", "EXPIRED", { lineItems: items(SECOND, PAST) });
    await app.push(refund("t1", FIRST));
    expect(row("t1")!.status).toBe("expired");
    expect(await entitlement("fam-1")).toMatchObject({ plan: null });
  });

  it("an order refunded as an earlier one never gives the plan, even if Play names it later", async () => {
    const app = await paid(FIRST);
    await app.push(refund("t1", SECOND));
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family" });
    await renewed(app, SECOND);
    expect(await entitlement("fam-1")).toMatchObject({ plan: null, status: "ended" });
  });

  it("changes nothing while Play cannot be asked, and is not lost", async () => {
    const app = await paid(SECOND);
    play.t1 = new PlayUnavailable("verify_status_500");
    expect((await app.push(refund("t1", SECOND))).statusCode).toBe(503);
    const [kept] = tables.unanswered;
    expect((await app.push(refund("t1", SECOND))).statusCode).toBe(503);
    expect(tables.unanswered).toEqual([{ ...kept, tries: 2 }]);
    expect(JSON.stringify(kept)).not.toContain(SECOND);
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family" });
    playSays("t1", "ACTIVE", { lineItems: items(SECOND) });
    expect((await app.push(refund("t1", SECOND))).statusCode).toBe(204);
    expect(await entitlement("fam-1")).toMatchObject({ plan: null });
    expect(tables.unanswered).toEqual([]);
  });

  it("an old message about an earlier month never undoes the refund of a later one", async () => {
    const app = await paid(FIRST);
    // The notice of the second payment got lost, then that payment is refunded.
    playSays("t1", "ACTIVE", { lineItems: items(SECOND) });
    await app.push(refund("t1", SECOND));
    expect(row("t1")).toMatchObject({ status: "refunded", periodRefHash: hashStoreRef(SECOND), heldCoverage: Prisma.DbNull });
    playSays("t1", "ACTIVE", { lineItems: items(FIRST) });
    await app.push(event("t1", 2), Date.now() - 3_600_000);
    expect(await entitlement("fam-1")).toMatchObject({ plan: null, status: "ended" });
    await renewed(app, THIRD);
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active" });
  });

  it("a month paid while Play was being asked stays, and Play is asked again", async () => {
    const app = await paid(FIRST);
    meanwhile = () => renewed(app, SECOND);
    expect((await app.push(refund("t1", FIRST))).statusCode).toBe(503);
    expect(log).toHaveBeenCalledWith("billing.rtdn.play_unavailable", expect.objectContaining({ reason: "overtaken" }));
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active" });
    expect((await app.push(refund("t1", FIRST))).statusCode).toBe(204);
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active" });
    expect(tables.unanswered).toEqual([]);
  });

  it("a purchase that a family binds at the same moment is not ended unasked", async () => {
    const app = await paid(SECOND);
    // Both reads before the refund ran just before the family was bound.
    prismaMock.familyPurchase.findUnique.mockResolvedValueOnce(null).mockResolvedValueOnce(null);
    expect((await app.push(refund("t1", FIRST))).statusCode).toBe(503);
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active" });
    expect((await app.push(refund("t1", FIRST))).statusCode).toBe(204);
    expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active" });
  });

  it("logs neither the purchase nor the order", async () => {
    const app = await paid(SECOND);
    play.t1 = new PlayUnavailable("transport:GET /tokens/t1");
    await app.push(refund("t1", SECOND));
    expect(log).toHaveBeenCalledWith("billing.rtdn.play_unavailable", expect.objectContaining({ reason: "transport" }));
    playSays("t1", "ACTIVE", { lineItems: items(SECOND) });
    await app.push(refund("t1", SECOND));
    expect(log).toHaveBeenCalledWith("billing.rtdn.refunded", expect.anything());
    expect(JSON.stringify(log.mock.calls)).not.toMatch(/tokens|GPA/);
  });

  it.each([
    ["the notice names no order", SECOND, undefined, undefined],
    ["Play names no current order", undefined, SECOND, undefined],
    ["neither names one", undefined, undefined, undefined],
    ["Play no longer knows the purchase", SECOND, SECOND, new PurchaseRejected("verify_status_410")],
  ])("ends the plan when %s", async (_name, current, named, error) => {
    const app = await paid(current);
    if (error) play.t1 = error;
    expect((await app.push(refund("t1", named))).statusCode).toBe(204);
    expect(await entitlement("fam-1")).toMatchObject({ plan: null, status: "ended" });
  });

  it("a later answer with an earlier end still counts, because Play always answers about now", async () => {
    const app = await paid(FIRST);
    playSays("t1", "EXPIRED", { lineItems: items(SECOND, PAST) });
    await app.push(event("t1", 12));
    expect(await entitlement("fam-1")).toMatchObject({ plan: null });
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
      expect(tables.replaced).toEqual([]);
      expect(await entitlement("fam-1")).toMatchObject({ plan: "family", status: "active" });
    });
  });

  it("records a double payment across stores once, keeps both, and leaves a free grant out of it", async () => {
    const app = await start();
    const other = { familyId: "fam-1", productId: PRODUCT, status: "active", expiresAt: new Date(FUTURE), autoRenews: true, lastVerifiedAt: new Date(0) };
    tables.rows.push({ ...other, source: "grant", storeRefHash: "g" });
    playSays("t0", "ACTIVE");
    await app.verify("t0");
    expect(log).not.toHaveBeenCalledWith("billing.duplicate_family_plan", expect.anything());

    tables.rows = tables.rows.filter((r) => r.storeRefHash === "g");
    tables.rows.push({ ...other, source: "app_store", storeRefHash: "x" });
    playSays("t1", "ACTIVE");
    await app.verify("t1");
    await new Promise((r) => setTimeout(r, 5));
    await app.verify("t1");
    const events = log.mock.calls.filter(([name]) => name === "billing.duplicate_family_plan");
    expect(events).toEqual([["billing.duplicate_family_plan", { familyId: "fam-1", source: "google_play", other: "app_store" }]]);
    expect(tables.rows.filter((r) => r.status === "active")).toHaveLength(3);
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
