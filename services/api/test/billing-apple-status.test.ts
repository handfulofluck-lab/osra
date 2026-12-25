import { generateKeyPairSync } from "node:crypto";
import { Environment } from "@apple/app-store-server-library";
import { describe, expect, it, vi } from "vitest";
import { StatusOnlyClient, createAppStoreStatusReader, type StatusFetch } from "../src/lib/billing/apple.js";
import { authority } from "./appleAuthority.js";

/** #815: the one question we put to Apple. Apple's own client and verifier, with only the network faked. */
const BUNDLE = "com.osratech.parent";
const DAY = 86_400_000;
const apple = authority();
const privateKey = generateKeyPairSync("ec", { namedCurve: "P-256" }).privateKey.export({ type: "pkcs8", format: "pem" }) as string;
const END = Date.now() + 29 * DAY;

type Row = Record<string, unknown>;
const transaction = (over: Row = {}) => apple.sign({
  originalTransactionId: "100", transactionId: "101", bundleId: BUNDLE, productId: "family.monthly", type: "Auto-Renewable Subscription",
  purchaseDate: END - 30 * DAY, expiresDate: END, environment: "Production", signedDate: Date.now(), ...over,
});
const renewal = (over: Row = {}) => apple.sign({ originalTransactionId: "100", autoRenewStatus: 1, environment: "Production", signedDate: Date.now(), ...over });
const item = (status: number, tx: Row = {}, re: Row = {}, over: Row = {}): Row =>
  ({ originalTransactionId: "100", status, signedTransactionInfo: transaction(tx), signedRenewalInfo: renewal(re), ...over });
const answer = (...items: Row[]) => ({ environment: "Production", bundleId: BUNDLE, data: [{ subscriptionGroupIdentifier: "1", lastTransactions: items }] });

function reader(reply: () => Response | Promise<Response>, allowSandbox = false) {
  const fetchImpl = vi.fn<Parameters<StatusFetch>, ReturnType<StatusFetch>>(async () => reply());
  const read = createAppStoreStatusReader(
    { bundleId: BUNDLE, appAppleId: 1234567890, allowSandbox, rootCertificates: [apple.rootDer] },
    { privateKey, keyId: "KEY1", issuerId: "issuer-1" },
    fetchImpl,
  );
  return { read, fetchImpl };
}
const says = (body: unknown, status = 200) => () => new Response(JSON.stringify(body), { status });

describe("asking Apple for one subscription's status (#815)", () => {
  it("makes one signed read for that purchase, with a time limit, and believes the signed answer", async () => {
    const { read, fetchImpl } = reader(says(answer(item(1))));
    expect(await read("100")).toMatchObject({ state: "active", storeRef: "100", periodRef: "101", expiryTime: new Date(END).toISOString(), autoRenews: true });
    expect(fetchImpl).toHaveBeenCalledTimes(1);
    const [url, init] = fetchImpl.mock.calls[0];
    expect(url).toBe("https://api.storekit.apple.com/inApps/v1/subscriptions/100");
    expect(init.signal).toBeInstanceOf(AbortSignal);
    expect(init.redirect).toBe("error");
    const [header, payload] = init.headers.Authorization.replace("Bearer ", "").split(".").map((part) => Buffer.from(part, "base64url").toString());
    expect(JSON.parse(header)).toMatchObject({ alg: "ES256", kid: "KEY1" });
    expect(JSON.parse(payload)).toMatchObject({ iss: "issuer-1", aud: "appstoreconnect-v1", bid: BUNDLE });
  });

  it.each([["POST", "/inApps/v1/subscriptions/100"], ["GET", "/inApps/v1/history/100"], ["PUT", "/inApps/v1/subscriptions/extend/100"]])(
    "sends nothing for %s %s", async (method, path) => {
      const fetchImpl = vi.fn();
      class Any extends StatusOnlyClient {
        call = () => this.makeFetchRequest(path, new URLSearchParams(), method, undefined, {});
      }
      const client = new Any({ privateKey, keyId: "KEY1", issuerId: "issuer-1" }, BUNDLE, Environment.PRODUCTION, fetchImpl);
      await expect(client.call()).rejects.toThrow("only the subscription status may be read");
      expect(fetchImpl).not.toHaveBeenCalled();
    });

  it("dates a refund by the refund itself", async () => {
    const revocationDate = Date.now() - DAY;
    expect(await reader(says(answer(item(5, { revocationDate })))).read("100")).toMatchObject({ state: "refunded", refundedAt: revocationDate });
  });

  it.each([[2, {}, "expired"], [3, {}, "on_hold"], [4, {}, "grace"], [5, {}, "revoked"], [5, { revocationDate: Date.now() }, "refunded"]])(
    "reads status %i %o as %s", async (status, tx, state) => {
      expect(await reader(says(answer(item(status, tx)))).read("100")).toMatchObject({ state });
    });

  it("keeps the end of grace that Apple names", async () => {
    const gracePeriodExpiresDate = END + 16 * DAY;
    expect(await reader(says(answer(item(4, {}, { gracePeriodExpiresDate })))).read("100")).toMatchObject({ expiryTime: new Date(gracePeriodExpiresDate).toISOString() });
  });

  // #1477: a parent is told this amount, so it comes from the signed transaction or not at all.
  it("reads what was charged from the signed transaction", async () => {
    const charge = async (tx: Row) => (await reader(says(answer(item(1, tx)))).read("100")).charge;
    const paid = { price: 4990, currency: "USD" };
    expect(await charge(paid)).toEqual({
      ref: "101", amount: "4.99", currency: "USD", chargedAt: new Date(END - 30 * DAY).toISOString(), state: "paid", trial: false, test: false,
    });
    expect(await charge({ ...paid, price: 5000 })).toMatchObject({ amount: "5" });
    expect(await charge({ ...paid, price: 0, offerDiscountType: "FREE_TRIAL" })).toMatchObject({ amount: "0", trial: true });
    expect(await charge({ ...paid, revocationDate: Date.now() })).toMatchObject({ state: "refunded" });
    for (const missing of [{}, { price: 4990 }, { ...paid, price: -1 }, { ...paid, currency: "dollars" }]) expect(await charge(missing)).toBeUndefined();
    const sandbox = { environment: "Sandbox" };
    expect((await reader(says(answer(item(1, { ...paid, ...sandbox }, sandbox))), true).read("sandbox:100")).charge).toMatchObject({ test: true });
  });

  it("picks the purchase it asked for among the customer's others", async () => {
    const other = item(2, { originalTransactionId: "900" }, { originalTransactionId: "900" }, { originalTransactionId: "900" });
    expect(await reader(says(answer(other, item(1)))).read("100")).toMatchObject({ storeRef: "100", state: "active" });
  });

  it("asks the sandbox only for a sandbox purchase, and only when allowed", async () => {
    const sandbox = { environment: "Sandbox" };
    const { read, fetchImpl } = reader(says(answer(item(1, sandbox, sandbox))), true);
    expect(await read("sandbox:100")).toMatchObject({ storeRef: "sandbox:100" });
    expect(fetchImpl.mock.calls[0][0]).toBe("https://api.storekit-sandbox.apple.com/inApps/v1/subscriptions/100");
    const closed = reader(says(answer(item(1, sandbox, sandbox))));
    await expect(closed.read("sandbox:100")).rejects.toMatchObject({ name: "PurchaseRejected", reason: "sandbox_not_allowed" });
    expect(closed.fetchImpl).not.toHaveBeenCalled();
  });

  it.each([
    ["another purchase's transaction under our id", answer(item(1, { originalTransactionId: "900" }, { originalTransactionId: "900" })), "status_of_another_purchase"],
    ["another purchase's renewal", answer(item(1, {}, { originalTransactionId: "900" })), "renewal_of_another_purchase"],
    ["a sandbox transaction for a live purchase", answer(item(1, { environment: "Sandbox" }, { environment: "Sandbox" })), "status_of_another_purchase"],
    ["a transaction nobody signed", answer({ ...item(1), signedTransactionInfo: "a.b.c" }), "app_store_signature"],
    ["a transaction signed under another root", answer({ ...item(1), signedTransactionInfo: authority().sign({ originalTransactionId: "100" }) }), "app_store_signature"],
    ["a status we do not know", answer(item(9)), "unknown_subscription_status"],
    ["no such purchase in it", answer(), "status_without_purchase"],
  ])("refuses an answer with %s", async (_name, body, reason) => {
    await expect(reader(says(body), true).read("100")).rejects.toMatchObject({ name: "PurchaseRejected", reason: expect.stringContaining(reason) });
  });

  it("tells not found from not answered, and never repeats what was sent", async () => {
    await expect(reader(says({ errorCode: 4040010 }, 404)).read("100")).rejects.toMatchObject({ name: "PurchaseRejected", reason: "status_404" });
    for (const status of [401, 429, 500]) {
      await expect(reader(says({}, status)).read("100")).rejects.toMatchObject({ name: "AppStoreUnavailable", reason: `status_${status}` });
    }
    const failed = reader(() => Promise.reject(new Error("connect failed for /subscriptions/100"))).read("100");
    await expect(failed).rejects.toMatchObject({ name: "AppStoreUnavailable", message: "app store unavailable: status_transport" });
  });

  it("asks nothing for a reference that is not Apple's", async () => {
    for (const ref of ["", "../100", "100?x=1", "token-1"]) {
      const { read, fetchImpl } = reader(says(answer(item(1))));
      await expect(read(ref)).rejects.toMatchObject({ reason: "not_an_app_store_reference" });
      expect(fetchImpl).not.toHaveBeenCalled();
    }
  });
});
