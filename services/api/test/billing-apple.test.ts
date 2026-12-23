import { createHash, generateKeyPairSync, randomUUID, sign, type KeyObject } from "node:crypto";
import { beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/redis.js", async () => {
  const { MockRedis } = await import("./helpers.js");
  const redis = new MockRedis();
  return { getRedis: () => redis, setJsonNx: vi.fn(async () => true), publishJson: vi.fn(async () => undefined) };
});
// @ts-expect-error jsrsasign ships no types to this package.
import rs from "jsrsasign";

import { entitlement, hashStoreRef, setEntitlementStore } from "../src/lib/entitlement.js";
import { accountIdFromAppToken, createAppStoreClient } from "../src/lib/billing/apple.js";
import { APPLE_ROOT_CA_G3 } from "../src/lib/billing/appleRoot.js";
import { createMemorySeenMessages } from "../src/lib/billing/rtdn.js";
import { appleBillingRoutes } from "../src/routes/billingApple.js";
import { installPurchaseTables, type PurchaseTables, type Row } from "./purchaseTables.js";

/**
 * The whole Apple path with a self-made certificate chain: Apple's own verifier, our routes and the real
 * entitlement store. No Apple account, charge or network.
 */
const BUNDLE = "com.osratech.parent";
const APP_ID = 1234567890;
const PRODUCT = "family.monthly";
const ACCOUNT = "0123456789abcdef0123456789abcdef";
const APP_ACCOUNT_UUID = "01234567-89ab-cdef-0123-456789abcdef";
const DAY = 86_400_000;

interface Party { name: string; key: KeyObject; pub: KeyObject }
const party = (name: string): Party => {
  const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
  return { name, key: privateKey, pub: publicKey };
};
const pem = (key: KeyObject, type: "pkcs8" | "spki") => key.export({ type, format: "pem" } as never) as string;

let serial = 1;
function certificate(subject: Party, issuer: Party, options: { ca: boolean; marker?: string }): Buffer {
  const cert = new rs.KJUR.asn1.x509.Certificate({
    version: 3,
    serial: { int: serial++ },
    issuer: { str: `/CN=${issuer.name}` },
    subject: { str: `/CN=${subject.name}` },
    notbefore: "20200101000000Z",
    notafter: "20400101000000Z",
    sbjpubkey: pem(subject.pub, "spki"),
    ext: [
      { extname: "basicConstraints", cA: options.ca, critical: true },
      ...(options.marker ? [{ extname: options.marker, extn: "0500" }] : []),
    ],
    sigalg: "SHA256withECDSA",
    cakey: pem(issuer.key, "pkcs8"),
  });
  return Buffer.from(cert.getEncodedHex(), "hex");
}

/** Apple's shape: root, an intermediate and a leaf carrying Apple's marker extensions, and a signer. */
function authority() {
  const root = party("Test Root");
  const middle = party("Test Intermediate");
  const leaf = party("Test Leaf");
  const rootDer = certificate(root, root, { ca: true });
  const x5c = [
    certificate(leaf, middle, { ca: false, marker: "1.2.840.113635.100.6.11.1" }),
    certificate(middle, root, { ca: true, marker: "1.2.840.113635.100.6.2.1" }),
    rootDer,
  ].map((der) => der.toString("base64"));
  const encode = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
  return {
    rootDer,
    sign(payload: Row): string {
      const unsigned = `${encode({ alg: "ES256", x5c })}.${encode(payload)}`;
      return `${unsigned}.${sign("sha256", Buffer.from(unsigned), { key: leaf.key, dsaEncoding: "ieee-p1363" }).toString("base64url")}`;
    },
  };
}

const apple = authority();
let clock = 0;
/** Each signed message is one second newer than the last, all in the recent past. */
const tick = () => Date.now() - DAY + clock++ * 1000;

const transaction = (over: Row = {}): Row => ({
  originalTransactionId: "100", transactionId: "100", bundleId: BUNDLE, productId: PRODUCT, type: "Auto-Renewable Subscription",
  // As Apple dates them: a month's period begins 30 days before its paid end.
  purchaseDate: ((over.expiresDate as number | undefined) ?? Date.now() + 29 * DAY) - 30 * DAY,
  expiresDate: Date.now() + 29 * DAY, appAccountToken: APP_ACCOUNT_UUID, environment: "Production", signedDate: tick(), ...over,
});
function notice(type: string, status: number | undefined, tx: Row = {}, renewal: Row = {}, over: Row = {}): string {
  const environment = tx.environment ?? "Production";
  return apple.sign({
    notificationType: type, notificationUUID: randomUUID(), version: "2.0", signedDate: tick(),
    data: {
      bundleId: BUNDLE, environment, status, ...(environment === "Production" ? { appAppleId: APP_ID } : {}),
      signedTransactionInfo: apple.sign(transaction(tx)),
      signedRenewalInfo: apple.sign({ originalTransactionId: "100", autoRenewStatus: 1, environment, signedDate: tick(), ...renewal }),
    },
    ...over,
  });
}

let tables: PurchaseTables;
let log: ReturnType<typeof vi.fn>;
async function start(allowSandbox = false) {
  const app = await buildApp((a) => appleBillingRoutes(a, {
    appStore: createAppStoreClient({ bundleId: BUNDLE, appAppleId: APP_ID, allowSandbox, rootCertificates: [apple.rootDer] }),
    seen: createMemorySeenMessages(),
    log,
  }), "/v1/billing");
  return {
    app,
    verify: (signedTransaction: string) => app.inject({
      method: "POST", url: "/v1/billing/apple/verify", headers: authHeader(app), payload: { signedTransaction },
    }),
    push: async (signedPayload: string) =>
      (await app.inject({ method: "POST", url: "/v1/billing/apple/notifications", payload: { signedPayload } })).statusCode,
  };
}
const plan = () => entitlement("fam-1");
const row = (ref = "100") => tables.rows.find((r) => r.storeRefHash === hashStoreRef(ref));

beforeAll(() => { process.env.JWT_SECRET = "test-only-secret"; });
beforeEach(() => {
  resetPrismaMock();
  setEntitlementStore(null);
  tables = installPurchaseTables(ACCOUNT);
  log = vi.fn();
});

describe("only Apple's signature opens a plan (ADR-0041 claim 3)", () => {
  it("pins Apple's published root certificate", () => {
    expect(createHash("sha256").update(APPLE_ROOT_CA_G3).digest("hex")).toBe(
      "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179",
    );
  });

  it("grants for a transaction signed under the pinned root", async () => {
    const { verify } = await start();
    const res = await verify(apple.sign(transaction()));
    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({ state: "active", source: "app_store", productId: PRODUCT });
    expect(await plan()).toMatchObject({ plan: "family", status: "active", manage_on: "app_store", auto_renews: true });
  });

  it("refuses another root, a changed payload, another app and another environment, and writes nothing", async () => {
    const { verify, push } = await start();
    const good = apple.sign(transaction());
    const [header, , signature] = good.split(".");
    const forged = `${header}.${Buffer.from(JSON.stringify(transaction({ expiresDate: Date.now() + 999 * DAY }))).toString("base64url")}.${signature}`;
    const bad = [
      authority().sign(transaction()),
      forged,
      apple.sign(transaction({ bundleId: "com.example.other" })),
      apple.sign(transaction({ environment: "Sandbox" })),
      apple.sign(transaction({ environment: "Xcode" })),
      apple.sign(transaction({ type: "Non-Consumable" })),
      "not-a-jws",
    ];
    for (const signed of bad) expect((await verify(signed)).statusCode).toBe(400);
    expect(await push(authority().sign({ notificationType: "TEST", notificationUUID: "x", signedDate: tick(), data: { bundleId: BUNDLE, appAppleId: APP_ID, environment: "Production" } }))).toBe(401);
    expect(await push(notice("SUBSCRIBED", 1, {}, {}, { data: { bundleId: BUNDLE, appAppleId: 1, environment: "Production" } }))).toBe(401);
    expect(tables.rows).toEqual([]);
  });

  it("refuses the production client the test root", async () => {
    const client = createAppStoreClient({ bundleId: BUNDLE, appAppleId: APP_ID, allowSandbox: true });
    await expect(client.verifyTransaction(apple.sign(transaction()))).rejects.toThrow("app_store_signature");
  });

  it("refuses a purchase made for another family, or for none", async () => {
    const { verify } = await start();
    for (const appAccountToken of [randomUUID(), undefined]) {
      expect((await verify(apple.sign(transaction({ appAccountToken })))).statusCode).toBe(403);
    }
    expect(tables.rows).toEqual([]);
  });

  it("refuses a restore into a second family", async () => {
    const { verify } = await start();
    await verify(apple.sign(transaction()));
    row()!.familyId = "fam-2";
    for (const over of [{}, { expiresDate: Date.now() - 1000 }, { revocationDate: Date.now() }]) {
      expect((await verify(apple.sign(transaction(over)))).statusCode).toBe(403);
    }
    expect(row()).toMatchObject({ familyId: "fam-2", status: "active" });
  });

  it("is for the owner only", async () => {
    const { app } = await start();
    const res = await app.inject({ method: "POST", url: "/v1/billing/apple/verify", payload: { signedTransaction: "x" } });
    expect(res.statusCode).toBe(401);
  });

  it("answers 503 on both routes when the App Store settings are absent", async () => {
    const app = await buildApp((a) => appleBillingRoutes(a, { appStore: null, log }), "/v1/billing");
    expect((await app.inject({ method: "POST", url: "/v1/billing/apple/verify", headers: authHeader(app), payload: { signedTransaction: "x" } })).statusCode).toBe(503);
    expect((await app.inject({ method: "POST", url: "/v1/billing/apple/notifications", payload: { signedPayload: "x" } })).statusCode).toBe(503);
  });

  it("takes sandbox purchases only when allowed, and keeps them apart from real ones", async () => {
    const { verify, push } = await start(true);
    expect((await verify(apple.sign(transaction({ environment: "Sandbox" })))).statusCode).toBe(200);
    expect(row("sandbox:100")).toBeDefined();
    expect(row("100")).toBeUndefined();
    expect(await push(notice("DID_RENEW", 1, { environment: "Sandbox" }))).toBe(204);
  });
});

describe("Apple's notices keep the plan current", () => {
  it("binds a purchase the app never reported, by its family token", async () => {
    const { push } = await start();
    expect(await push(notice("SUBSCRIBED", 1))).toBe(204);
    expect(await plan()).toMatchObject({ plan: "family", status: "active" });
  });

  it("writes nothing for a purchase that belongs to no family here", async () => {
    const { push } = await start();
    expect(await push(notice("SUBSCRIBED", 1, { appAccountToken: randomUUID() }))).toBe(204);
    expect(tables.rows).toEqual([]);
  });

  it("follows renewal off, grace, failed payment, recovery and the end", async () => {
    const { push } = await start();
    await push(notice("SUBSCRIBED", 1));
    await push(notice("DID_CHANGE_RENEWAL_STATUS", 1, {}, { autoRenewStatus: 0 }));
    expect(await plan()).toMatchObject({ plan: "family", status: "active", auto_renews: false });

    const lapsed = { expiresDate: Date.now() - 1000 };
    const graceEnd = Date.now() + 10 * DAY;
    await push(notice("DID_FAIL_TO_RENEW", 4, lapsed, { gracePeriodExpiresDate: graceEnd }));
    expect(await plan()).toMatchObject({ plan: "family", status: "grace", until: new Date(graceEnd).toISOString() });

    await push(notice("GRACE_PERIOD_EXPIRED", 3, lapsed));
    expect(await plan()).toMatchObject({ plan: null, status: "on_hold", manage_on: "app_store" });

    await push(notice("DID_RENEW", 1, { transactionId: "101" }));
    expect(await plan()).toMatchObject({ plan: "family", status: "active" });

    await push(notice("EXPIRED", 2, { ...lapsed, transactionId: "101" }));
    expect(await plan()).toMatchObject({ plan: null, status: "ended" });
    expect(tables.rows).toHaveLength(1);
  });

  it("never lets the app end a plan Apple still keeps in grace", async () => {
    const { push, verify } = await start();
    const lapsed = { expiresDate: Date.now() - 1000 };
    await push(notice("SUBSCRIBED", 1));
    await push(notice("DID_FAIL_TO_RENEW", 4, lapsed, { gracePeriodExpiresDate: Date.now() + DAY }));
    expect((await verify(apple.sign(transaction(lapsed)))).json()).toMatchObject({ state: "expired" });
    expect(await plan()).toMatchObject({ plan: "family", status: "grace" });
  });

  it("ignores an older message that arrives late, and a repeated one", async () => {
    const { push, verify } = await start();
    const early = apple.sign(transaction());
    const renew = notice("DID_RENEW", 1, { transactionId: "101", expiresDate: Date.now() + 59 * DAY });
    await push(renew);
    const until = (await plan()).until;
    await verify(early);
    await push(renew);
    expect((await plan()).until).toBe(until);
    expect(log).toHaveBeenCalledWith("billing.apple.notice_duplicate", expect.anything());
  });

  it("accepts Apple's test notice without touching a plan", async () => {
    const { push } = await start();
    const signed = apple.sign({ notificationType: "TEST", notificationUUID: randomUUID(), signedDate: tick(), data: { bundleId: BUNDLE, appAppleId: APP_ID, environment: "Production" } });
    expect(await push(signed)).toBe(204);
    expect(tables.rows).toEqual([]);
  });

  it("asks Apple to send it again when the database fails", async () => {
    const { push } = await start();
    const signed = notice("SUBSCRIBED", 1);
    prismaMock.$transaction.mockRejectedValueOnce(new Error("down"));
    expect(await push(signed)).toBe(503);
    expect(await push(signed)).toBe(204);
    expect(await plan()).toMatchObject({ plan: "family" });
  });
});

describe("refunds follow the paid period, because Apple reuses one purchase id for life", () => {
  const refunded = { revocationDate: Date.now(), revocationReason: 0 };

  it("ends the plan, and neither the app nor a late notice brings that period back", async () => {
    const { push, verify } = await start();
    await push(notice("SUBSCRIBED", 1));
    await push(notice("REFUND", 5, refunded));
    expect(await plan()).toMatchObject({ plan: null, status: "ended" });
    expect((await verify(apple.sign(transaction()))).json()).toMatchObject({ state: "refunded" });
    await push(notice("DID_CHANGE_RENEWAL_STATUS", 1));
    expect(await plan()).toMatchObject({ plan: null });
  });

  it("remembers a refund that arrives before any family is known", async () => {
    const { push, verify } = await start();
    await push(notice("REFUND", 5, { ...refunded, appAccountToken: undefined }));
    expect((await verify(apple.sign(transaction()))).json()).toMatchObject({ state: "refunded" });
    expect(await plan()).toMatchObject({ plan: null });
  });

  it("lets a refunded family buy again under the same purchase id", async () => {
    const { push } = await start();
    await push(notice("SUBSCRIBED", 1));
    await push(notice("REFUND", 5, refunded));
    await push(notice("SUBSCRIBED", 1, { transactionId: "200", expiresDate: Date.now() + 60 * DAY }));
    expect(await plan()).toMatchObject({ plan: "family", status: "active" });
  });

  it("keeps a paid month when only an earlier month is refunded", async () => {
    const { push } = await start();
    await push(notice("DID_RENEW", 1, { transactionId: "101" }));
    await push(notice("REFUND", 1, { ...refunded, transactionId: "100", expiresDate: Date.now() - DAY }));
    expect(await plan()).toMatchObject({ plan: "family", status: "active" });
  });

  it("ends the plan when the period that is in grace is refunded, and keeps it for an earlier one (osra-security#224)", async () => {
    const lapsed = { expiresDate: Date.now() - 60_000 };
    for (const [refundedPeriod, expected] of [[lapsed, null], [{ transactionId: "99", expiresDate: Date.now() - 30 * DAY }, "family"]] as const) {
      tables = installPurchaseTables(ACCOUNT);
      const { push } = await start();
      await push(notice("DID_FAIL_TO_RENEW", 4, lapsed, { gracePeriodExpiresDate: Date.now() + 2 * DAY }));
      expect(await plan()).toMatchObject({ plan: "family", status: "grace" });
      expect(await push(notice("REFUND", 5, { ...refunded, ...refundedPeriod }))).toBe(204);
      expect((await plan()).plan).toBe(expected);
    }
  });

  it("leaves the paid month alone when an earlier month's refund is reversed (osra-security#225)", async () => {
    const { push } = await start();
    const earlier = { transactionId: "100", expiresDate: Date.now() - DAY };
    await push(notice("DID_RENEW", 1, { transactionId: "101" }));
    const before = await plan();
    await push(notice("REFUND", 1, { ...refunded, ...earlier }));
    await push(notice("REFUND_REVERSED", 1, earlier));
    expect(await plan()).toEqual(before);
    expect(before).toMatchObject({ plan: "family", status: "active" });
  });

  it.each([[0, 2, 1], [1, 0, 2], [0, 1, 2], [2, 0, 1], [2, 1, 0], [1, 2, 0]])(
    "gives the plan back whatever the order of a refund, its reversal and a later notice: %i %i %i (osra-security#233)", async (...order) => {
      const { push } = await start();
      const signed = [notice("REFUND", 5, refunded), notice("REFUND_REVERSED", 1), notice("DID_CHANGE_RENEWAL_STATUS", 1, {}, { autoRenewStatus: 0 })];
      for (const i of order) expect(await push(signed[i])).toBe(204);
      expect(await plan()).toMatchObject({ plan: "family", status: "active", auto_renews: false });
    });

  it("refuses a transaction without the date its period began", async () => {
    const { verify } = await start();
    expect((await verify(apple.sign(transaction({ purchaseDate: undefined })))).statusCode).toBe(400);
    expect(tables.rows).toEqual([]);
  });

  it("gives the plan back when Apple reverses the refund", async () => {
    const { push } = await start();
    await push(notice("SUBSCRIBED", 1));
    await push(notice("REFUND", 5, refunded));
    await push(notice("REFUND_REVERSED", 1));
    expect(await plan()).toMatchObject({ plan: "family", status: "active" });
  });
});

it("reads the family token in the form StoreKit sends it", () => {
  expect(accountIdFromAppToken(APP_ACCOUNT_UUID.toUpperCase())).toBe(ACCOUNT);
  expect(accountIdFromAppToken("not-a-uuid")).toBeNull();
  expect(accountIdFromAppToken(undefined)).toBeNull();
});
