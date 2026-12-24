import type { AddressInfo, Server } from "node:net";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createSender } from "../src/egress/sender.js";
import { createStoreDesk, storesFromEnv, type StoreDeskOptions, type StoreLogEntry } from "../src/egress/stores.js";
import { AppStoreUnavailable } from "../src/lib/billing/apple.js";
import { PlayUnavailable, PurchaseRejected, createPlayClient, type VerifiedPurchase } from "../src/lib/billing/google.js";
import { appStoreThroughExit, googleKeysThroughExit, playThroughExit } from "../src/lib/billing/storeExit.js";

// The exit has no database. Loading any database code here fails the whole file.
vi.mock("../src/db.js", () => { throw new Error("the exit loads database code"); });

/** #637, #815: production's API asks the stores through the closed exit. Real HTTP between the two, only the stores are faked. */
const TOKEN = "abc.AO-J1Oz_token";
const FAMILY = "a".repeat(32);
let server: Server;
let url: string;
let log: StoreLogEntry[];
let pushLog: unknown[];
let wire: { url: string; method?: string }[];
let google: (target: string) => Response | Promise<Response>;
let apple: (ref: string) => Promise<VerifiedPurchase>;

const subscription = (over: object = {}) => ({
  subscriptionState: "SUBSCRIPTION_STATE_ACTIVE", acknowledgementState: "ACKNOWLEDGEMENT_STATE_PENDING",
  externalAccountIdentifiers: { obfuscatedExternalAccountId: FAMILY },
  lineItems: [{ productId: "family.monthly", expiryTime: "2027-02-01T00:00:00Z", latestSuccessfulOrderId: "GPA.1", autoRenewingPlan: { autoRenewEnabled: true } }],
  subscriberInfo: { emailAddress: "someone@example.test" }, ...over,
});
const transport = async (target: string, init?: RequestInit) => {
  wire.push({ url: target, method: init?.method });
  return google(target);
};
const direct = () => createPlayClient({ packageName: "com.osratech.parent", getAccessToken: async () => "synthetic", transport });

async function start(options: Partial<StoreDeskOptions> = {}) {
  server?.close();
  const stores = createStoreDesk({ play: direct(), apple: (ref) => apple(ref), transport, log: (entry) => log.push(entry), ...options });
  server = createSender({ providers: [], log: (entry) => pushLog.push(entry), stores });
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", () => done()));
  url = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
}
const post = (body: unknown) => fetch(`${url}/store`, { method: "POST", body: typeof body === "string" ? body : JSON.stringify(body) });

beforeEach(async () => {
  [log, pushLog, wire] = [[], [], []];
  google = () => Response.json(subscription());
  apple = async () => { throw new AppStoreUnavailable("status_500"); };
  await start();
});
afterEach(() => { server.close(); });

describe("the API gets the same answers through the exit as directly", () => {
  it("about a Google purchase", async () => {
    const { verifySubscription } = playThroughExit(url);
    expect(await verifySubscription(TOKEN)).toEqual(await direct().verifySubscription(TOKEN));
    expect(wire[0]).toEqual(wire[1]);
    expect(wire[0].url).toBe(`https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.osratech.parent/purchases/subscriptionsv2/tokens/${TOKEN}`);
    expect(log).toEqual([{ event: "store", store: "google", ask: "google_check", decision: "answered" }]);
  });

  it.each([
    [404, PurchaseRejected, "verify_status_404"], [503, PlayUnavailable, "verify_status_503"], [403, PlayUnavailable, "verify_credentials_refused_403"],
  ])("when Google answers %i", async (status, type, reason) => {
    google = () => new Response("{}", { status });
    const error = await playThroughExit(url).verifySubscription(TOKEN).catch((e: unknown) => e);
    expect(error).toBeInstanceOf(type);
    expect(error).toMatchObject({ reason });
    expect(await direct().verifySubscription(TOKEN).catch((e: unknown) => e)).toMatchObject({ reason });
  });

  it("about an App Store purchase, and without a field nobody listed", async () => {
    const purchase: VerifiedPurchase = {
      familyIdFromObfuscatedAccountId: FAMILY, state: "refunded", refundedAt: 1_800_000_000_000, storeRef: "sandbox:100", periodRef: "101", periodStart: "2027-01-01T00:00:00.000Z",
      expiryTime: null, productId: "family.monthly", linkedStoreRef: null, autoRenews: false, acknowledgementState: "acknowledged",
    };
    apple = async (ref) => ({ ...purchase, storeRef: ref, email: "someone@example.test" }) as VerifiedPurchase;
    expect(await appStoreThroughExit(url)("sandbox:100")).toEqual(purchase);
    // On the wire too: the exit drops the field itself, and does not leave that to the API.
    expect(await (await post({ ask: "apple_check", purchase: "sandbox:100" })).text()).not.toMatch(/email|storeRef|example/);
    apple = async () => { throw new AppStoreUnavailable("status_429"); };
    await expect(appStoreThroughExit(url)("100")).rejects.toMatchObject({ name: "AppStoreUnavailable", reason: "status_429" });
    apple = async () => { throw new PurchaseRejected("status_404"); };
    await expect(appStoreThroughExit(url)("100")).rejects.toMatchObject({ name: "PurchaseRejected", reason: "status_404" });
  });

  it("about Google's public keys, asking Google once in five minutes and passing on key fields only", async () => {
    let time = 0;
    await start({ now: () => time });
    google = () => Response.json({ keys: [{ kid: "k", kty: "RSA", n: "n", e: "AQAB", note: "x" }, { kid: 5 }] });
    const keys = async () => (await googleKeysThroughExit(url)("ignored", {})).json();
    expect(await keys()).toEqual({ keys: [{ kid: "k", kty: "RSA", n: "n", e: "AQAB" }] });
    await keys();
    expect([wire.map((call) => call.url), log.length]).toEqual([["https://www.googleapis.com/oauth2/v3/certs"], 1]);
    time = 5 * 60_000;
    await keys();
    expect(wire).toHaveLength(2);
  });
});

describe("what Google charged for a purchase (#1477)", () => {
  const ORDER = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.osratech.parent/orders/GPA.1";
  const paid = (over: object = {}) => ({
    orderId: "GPA.1", purchaseToken: TOKEN, state: "PROCESSED", createTime: "2027-01-01T10:00:00.123456Z",
    total: { currencyCode: "USD", units: "5", nanos: 490_000_000 }, buyerAddress: { buyerPostcode: "10001" }, ...over,
  });
  const answers = (order: () => Response, sub: object = {}) => {
    google = (target) => (target.includes("/orders/") ? order() : Response.json(subscription(sub)));
  };
  const line = (over: object) => ({ lineItems: [{ productId: "family.monthly", expiryTime: "2027-02-01T00:00:00Z", latestSuccessfulOrderId: "GPA.1", ...over }] });

  it("reads the latest order, and passes on the amount, not the buyer", async () => {
    answers(() => Response.json(paid()));
    const charge = await playThroughExit(url).readCharge(TOKEN);
    expect(charge).toEqual({ ref: "GPA.1", amount: "5.49", currency: "USD", chargedAt: "2027-01-01T10:00:00.123Z", state: "paid", trial: false, test: false });
    expect(await direct().readCharge(TOKEN)).toEqual(charge);
    expect(wire[1]).toEqual({ url: ORDER, method: "GET" });
    expect(await (await post({ ask: "google_charge", purchase: TOKEN })).text()).not.toMatch(/buyer|10001/);
    expect(log.at(-1)).toEqual({ event: "store", store: "google", ask: "google_charge", decision: "answered" });
  });

  // Mutants: each mapping. Money we don't have, a test and a trial must never look like a payment.
  it.each([
    ["a pending order", { state: "PENDING" }, {}, { state: "waiting" }],
    ["a cancelled order", { state: "CANCELED" }, {}, { state: "refunded" }],
    ["a refund on its way", { state: "PENDING_REFUND" }, {}, { state: "refunded" }],
    ["a partly refunded order", { state: "PARTIALLY_REFUNDED" }, {}, { state: "refunded" }],
    ["a refunded order", { state: "REFUNDED" }, {}, { state: "refunded" }],
    ["nothing charged", { total: { currencyCode: "USD" } }, {}, { amount: "0" }],
    ["a free trial", {}, line({ offerPhase: { freeTrial: {} } }), { trial: true }],
    ["a licence tester's purchase", {}, { testPurchase: {} }, { test: true }],
  ])("%s", async (_name, order, sub, expected) => {
    answers(() => Response.json(paid(order)), sub);
    expect(await playThroughExit(url).readCharge(TOKEN)).toMatchObject(expected);
  });

  it.each([
    ["an order of another purchase", () => Response.json(paid({ purchaseToken: "other" })), "order_of_another_purchase"],
    ["another order", () => Response.json(paid({ orderId: "GPA.2" })), "order_of_another_purchase"],
    ["a state we don't know", () => Response.json(paid({ state: "SOMETHING_NEW" })), "unknown_order_state"],
    ["no currency", () => Response.json(paid({ total: { units: "5" } })), "unreadable_order"],
    ["no time", () => Response.json(paid({ createTime: undefined })), "unreadable_order"],
    ["no order at Google", () => new Response("{}", { status: 404 }), "order_status_404"],
    ["Google being down", () => new Response("{}", { status: 503 }), "order_status_503"],
  ])("does not guess with %s", async (_name, order, reason) => {
    answers(order);
    await expect(playThroughExit(url).readCharge(TOKEN)).rejects.toMatchObject({ reason });
  });

  it("does not ask for an order the purchase doesn't have", async () => {
    answers(() => Response.json(paid()), line({ latestSuccessfulOrderId: undefined }));
    await expect(playThroughExit(url).readCharge(TOKEN)).rejects.toMatchObject({ reason: "no_order" });
    expect(wire).toHaveLength(1);
  });
});

describe("confirming a purchase to Google", () => {
  const ACK = `https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.osratech.parent/purchases/subscriptions/family.monthly/tokens/${TOKEN}:acknowledge`;

  it("names the product Google knows, never one the caller sent", async () => {
    await playThroughExit(url).acknowledgeSubscription(TOKEN, "another.product");
    expect(wire).toEqual([{ url: expect.stringContaining("subscriptionsv2"), method: "GET" }, { url: ACK, method: "POST" }]);
  });

  it("does nothing when it is confirmed already, and refuses what is not paid", async () => {
    google = () => Response.json(subscription({ acknowledgementState: "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED" }));
    await playThroughExit(url).acknowledgeSubscription(TOKEN, "x");
    google = () => Response.json(subscription({ subscriptionState: "SUBSCRIPTION_STATE_ON_HOLD" }));
    await expect(playThroughExit(url).acknowledgeSubscription(TOKEN, "x")).rejects.toMatchObject({ reason: "confirm_not_paid" });
    expect(wire.map((call) => call.method)).toEqual(["GET", "GET"]);
  });
});

describe("the exit answers five fixed questions and nothing else", () => {
  it.each([
    ["an unknown question", { ask: "google_refund", purchase: TOKEN }, "malformed"],
    ["no question", { purchase: TOKEN }, "malformed"],
    ["not JSON", "x", "malformed"],
    ["an address", { ask: "google_check", purchase: TOKEN, url: "https://evil.example" }, "malformed"],
    ["a product", { ask: "google_confirm", purchase: TOKEN, productId: "x" }, "malformed"],
    ["text with the key question", { ask: "google_keys", purchase: "child text" }, "malformed"],
    ["a path in the purchase", { ask: "google_check", purchase: "GPA.1/../orders:refund" }, "purchase"],
    ["a sentence as the purchase", { ask: "google_check", purchase: "a child's words" }, "purchase"],
    ["no purchase", { ask: "google_check" }, "purchase"],
    ["an order instead of a purchase", { ask: "google_charge", purchase: TOKEN, order: "GPA.1" }, "malformed"],
    ["a path in the purchase of a charge", { ask: "google_charge", purchase: "GPA.1/../orders:refund" }, "purchase"],
    ["a purchase that is too long", { ask: "google_check", purchase: "a".repeat(4097) }, "purchase"],
    ["words for Apple", { ask: "apple_check", purchase: "hello" }, "purchase"],
  ])("refuses %s, asks no store and logs nothing of it", async (_name, body, reason) => {
    const res = await post(body);
    expect([res.status, await res.text(), wire]).toEqual([400, "", []]);
    expect(log).toEqual([expect.objectContaining({ decision: "refused", reason })]);
    expect(JSON.stringify(log)).not.toMatch(/evil|child|orders|hello|AO-J/);
  });

  it("refuses a store it has no access to", async () => {
    await start({ play: undefined, apple: undefined });
    for (const body of [{ ask: "google_check", purchase: TOKEN }, { ask: "google_confirm", purchase: TOKEN }, { ask: "apple_check", purchase: "1" }]) expect((await post(body)).status).toBe(503);
    expect(log.map((entry) => entry.reason)).toEqual(Array(3).fill("not_configured"));
    expect(storesFromEnv({ PLAY_PACKAGE_NAME: "x", APPLE_IAP_BUNDLE_ID: "x", APPLE_IAP_APP_ID: "1234567890" })).toEqual({});
  });

  it("does not know the path at all when it was given no stores", async () => {
    server.close();
    server = createSender({ providers: [], log: (entry) => pushLog.push(entry) });
    await new Promise<void>((done) => server.listen(0, "127.0.0.1", () => done()));
    url = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
    expect((await post({ ask: "google_check", purchase: TOKEN })).status).toBe(404);
  });

  it("never repeats an error's own text, to the log or to the API", async () => {
    google = () => Promise.reject(new Error(`connect failed ${TOKEN}`));
    await expect(playThroughExit(url).verifySubscription(TOKEN)).rejects.toMatchObject({ reason: "transport" });
    apple = async () => { throw new Error(`broken ${TOKEN}`); };
    await expect(appStoreThroughExit(url)("100")).rejects.toMatchObject({ reason: "error" });
    expect(log.map((entry) => [entry.decision, entry.reason])).toEqual([["failed", "transport"], ["failed", "error"]]);
  });

  it("answers 503 above its own number in flight, while pushes keep their place", async () => {
    await start({ maxInFlight: 1 });
    let finish = (_: Response) => {};
    google = () => new Promise<Response>((done) => { finish = done; });
    const first = playThroughExit(url).verifySubscription(TOKEN);
    await vi.waitFor(() => expect(wire).toHaveLength(1));
    await expect(playThroughExit(url).verifySubscription(TOKEN)).rejects.toMatchObject({ name: "PlayUnavailable", reason: "exit_status_503" });
    // Refused for its content, so it was read and judged, not turned away for lack of room.
    expect((await fetch(`${url}/push`, { method: "POST", body: "{}" })).status).toBe(400);
    finish(Response.json(subscription()));
    expect(await first).toMatchObject({ state: "active" });
  });
});

describe("the API's half", () => {
  it("sends nothing a purchase cannot look like, so a parent cannot ring the exit's alarm", async () => {
    await expect(playThroughExit(url).verifySubscription("not a token")).rejects.toMatchObject({ name: "PurchaseRejected", reason: "reference_shape" });
    await expect(appStoreThroughExit(url)("token-1")).rejects.toMatchObject({ name: "PurchaseRejected" });
    expect(log).toEqual([]);
  });

  it("takes no exit, or an answer it does not know, as no answer from the store", async () => {
    for (const reply of [() => Response.json({ purchase: { state: "free_forever" } }), () => new Response("x"), () => Response.json({ confirmed: true }), () => Promise.reject(new Error("refused"))]) {
      await expect(playThroughExit("http://exit", async () => reply()).verifySubscription(TOKEN)).rejects.toMatchObject({ name: "PlayUnavailable" });
      await expect(appStoreThroughExit("http://exit", async () => reply())("100")).rejects.toMatchObject({ name: "AppStoreUnavailable" });
    }
  });
});
