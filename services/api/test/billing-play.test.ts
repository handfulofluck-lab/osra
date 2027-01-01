import { describe, expect, it, vi } from "vitest";
import { createSign, generateKeyPairSync } from "node:crypto";

import {
  PlayUnavailable,
  PurchaseAlreadyOwned,
  PurchaseRejected,
  assertPurchaseBelongsToFamily,
  createPlayClient,
  normaliseSubscriptionPurchase,
} from "../src/lib/billing/google.js";
import { createFederatedTokenProvider } from "../src/lib/billing/googleFederation.js";
import {
  MalformedNotification,
  OidcRejected,
  createGoogleOidcVerifier,
  decodeNotification,
} from "../src/lib/billing/rtdn.js";

const PRODUCT = "com.osratech.family.monthly";
const PACKAGE = "com.osratech.osraparent";
const BASE = "https://androidpublisher.googleapis.com";

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
}

function subscriptionBody(overrides: Record<string, unknown> = {}) {
  return {
    kind: "androidpublisher#subscriptionPurchaseV2",
    subscriptionState: "SUBSCRIPTION_STATE_ACTIVE",
    acknowledgementState: "ACKNOWLEDGEMENT_STATE_PENDING",
    externalAccountIdentifiers: { obfuscatedExternalAccountId: "abc123" },
    lineItems: [{ productId: PRODUCT, expiryTime: "2026-12-13T00:00:00.000Z", autoRenewingPlan: { autoRenewEnabled: true } }],
    ...overrides,
  };
}

describe("the Play Developer API client", () => {
  it("verifies a purchase through the injected transport and normalises it", async () => {
    const calls: Array<{ url: string; init: RequestInit }> = [];
    const client = createPlayClient({
      packageName: PACKAGE,
      getAccessToken: async () => "access-token",
      transport: async (url, init) => {
        calls.push({ url, init });
        return jsonResponse(subscriptionBody());
      },
    });

    const purchase = await client.verifySubscription("tok+1");

    expect(calls).toHaveLength(1);
    expect(calls[0].url).toBe(`${BASE}/androidpublisher/v3/applications/${PACKAGE}/purchases/subscriptionsv2/tokens/tok%2B1`);
    expect(calls[0].init.method).toBe("GET");
    expect((calls[0].init.headers as Record<string, string>).authorization).toBe("Bearer access-token");
    expect(purchase).toEqual({
      familyIdFromObfuscatedAccountId: "abc123",
      state: "active",
      storeRef: "tok+1",
      expiryTime: "2026-12-13T00:00:00.000Z",
      productId: PRODUCT,
      linkedStoreRef: null,
      autoRenews: true,
      acknowledgementState: "pending",
    });
  });

  it("acknowledges through the product's own endpoint", async () => {
    const calls: Array<{ url: string; init: RequestInit }> = [];
    const client = createPlayClient({
      packageName: PACKAGE,
      getAccessToken: async () => "access-token",
      transport: async (url, init) => {
        calls.push({ url, init });
        return jsonResponse({});
      },
    });

    await client.acknowledgeSubscription("tok-1", PRODUCT);

    expect(calls[0].url).toBe(`${BASE}/androidpublisher/v3/applications/${PACKAGE}/purchases/subscriptions/${PRODUCT}/tokens/tok-1:acknowledge`);
    expect(calls[0].init.method).toBe("POST");
  });

  it("treats a second acknowledgement as success", async () => {
    const client = createPlayClient({
      packageName: PACKAGE,
      getAccessToken: async () => "access-token",
      transport: async () => new Response("The purchase has already been acknowledged.", { status: 400 }),
    });
    await expect(client.acknowledgeSubscription("tok-1", PRODUCT)).resolves.toBeUndefined();
  });

  it("maps Play's statuses onto the three typed refusals", async () => {
    const at = (status: number) =>
      createPlayClient({ packageName: PACKAGE, getAccessToken: async () => "t", transport: async () => jsonResponse({}, status) });

    await expect(at(404).verifySubscription("t")).rejects.toBeInstanceOf(PurchaseRejected);
    await expect(at(410).verifySubscription("t")).rejects.toBeInstanceOf(PurchaseRejected);
    await expect(at(500).verifySubscription("t")).rejects.toBeInstanceOf(PlayUnavailable);
    // Our own credential being refused is not the caller's forged purchase.
    await expect(at(403).verifySubscription("t")).rejects.toBeInstanceOf(PlayUnavailable);

    const offline = createPlayClient({
      packageName: PACKAGE,
      getAccessToken: async () => "t",
      transport: async () => {
        throw new Error("ECONNRESET at /tokens/secret-token");
      },
    });
    await expect(offline.verifySubscription("secret-token")).rejects.toBeInstanceOf(PlayUnavailable);
    // The reason is logged, and the address asked carries the purchase token.
    await expect(offline.verifySubscription("secret-token")).rejects.toMatchObject({ reason: "transport" });
  });
});

describe("normalising a subscriptionsv2 purchase", () => {
  it("maps every state Play can send", () => {
    const cases: Array<[string, string]> = [
      ["SUBSCRIPTION_STATE_ACTIVE", "active"],
      ["SUBSCRIPTION_STATE_IN_GRACE_PERIOD", "grace"],
      ["SUBSCRIPTION_STATE_ON_HOLD", "on_hold"],
      ["SUBSCRIPTION_STATE_PAUSED", "paused"],
      ["SUBSCRIPTION_STATE_PENDING", "pending"],
      ["SUBSCRIPTION_STATE_PENDING_PURCHASE_CANCELED", "abandoned"],
      // A family who turns off auto-renew: Play reports CANCELED, not ACTIVE, and the paid period still
      // runs. "Canceled but not expired yet" is Google's own definition — mapping it to `revoked` would cut
      // them off at the moment they cancelled (#684 review).
      ["SUBSCRIPTION_STATE_CANCELED", "active"],
      ["SUBSCRIPTION_STATE_EXPIRED", "expired"],
    ];
    for (const [apiState, state] of cases) {
      expect(normaliseSubscriptionPurchase(subscriptionBody({ subscriptionState: apiState }), "t").state, apiState).toBe(state);
    }
  });

  it("refuses a state or shape it does not recognise instead of guessing", () => {
    expect(() => normaliseSubscriptionPurchase(subscriptionBody({ subscriptionState: "SUBSCRIPTION_STATE_UNSPECIFIED" }), "t")).toThrow(PurchaseRejected);
    expect(() => normaliseSubscriptionPurchase(subscriptionBody({ subscriptionState: undefined }), "t")).toThrow(PurchaseRejected);
    expect(() => normaliseSubscriptionPurchase(subscriptionBody({ lineItems: [] }), "t")).toThrow(PurchaseRejected);
    expect(() => normaliseSubscriptionPurchase("not an object", "t")).toThrow(PurchaseRejected);
  });

  it("keeps the last expiring line item and tolerates a missing obfuscated id", () => {
    const purchase = normaliseSubscriptionPurchase(
      subscriptionBody({
        externalAccountIdentifiers: {},
        lineItems: [
          { productId: PRODUCT, expiryTime: "2026-12-13T00:00:00.000Z", autoRenewingPlan: { autoRenewEnabled: false } },
          { productId: PRODUCT, expiryTime: "2027-01-13T00:00:00.000Z", autoRenewingPlan: { autoRenewEnabled: true } },
        ],
      }),
      "t",
    );
    expect(purchase.expiryTime).toBe("2027-01-13T00:00:00.000Z");
    expect(purchase.familyIdFromObfuscatedAccountId).toBeNull();
    // One line item still renewing is enough for the purchase to renew.
    expect(purchase.autoRenews).toBe(true);
    expect(() => assertPurchaseBelongsToFamily("acct-fam-1", purchase)).toThrow(PurchaseAlreadyOwned);
  });

  it("reports a cancelled-but-paid purchase as active without renewal, never as revoked", () => {
    // What Play actually returns after a user turns off auto-renew: CANCELED, still entitled to the
    // period's end. `ACTIVE` is defined as at least one line item renewing, so it is not what arrives here
    // — using it as the fixture was the mistake this row exists to catch (#684 review).
    const purchase = normaliseSubscriptionPurchase(
      subscriptionBody({
        subscriptionState: "SUBSCRIPTION_STATE_CANCELED",
        lineItems: [{ productId: PRODUCT, expiryTime: "2026-12-13T00:00:00.000Z", autoRenewingPlan: { autoRenewEnabled: false } }],
      }),
      "t",
    );
    expect(purchase.state).toBe("active");
    expect(purchase.state).not.toBe("revoked");
    expect(purchase.autoRenews).toBe(false);
    expect(purchase.expiryTime).toBe("2026-12-13T00:00:00.000Z");
  });
});

describe("Play access without a Google key (#685)", () => {
  const PROVIDER = "projects/123456789/locations/global/workloadIdentityPools/osra-test/providers/aws";
  const ACCOUNT_EMAIL = "play-billing@osra-test.iam.gserviceaccount.com";
  const aws = { accessKeyId: "TESTKEYID", secretAccessKey: "test-only-value", sessionToken: "test-session" };
  const START = 1_700_000_000_000;

  function federation(answers: { exchange?: () => Response; impersonate?: () => Response } = {}) {
    const calls: Array<{ url: string; init: RequestInit }> = [];
    const clock = { now: START };
    const provider = createFederatedTokenProvider({
      provider: PROVIDER,
      serviceAccountEmail: ACCOUNT_EMAIL,
      credentials: async () => aws,
      now: () => clock.now,
      transport: async (url, init) => {
        calls.push({ url, init });
        return url.startsWith("https://sts.googleapis.com/")
          ? (answers.exchange?.() ?? jsonResponse({ access_token: "federated" }))
          : (answers.impersonate?.() ??
              jsonResponse({ accessToken: `play-${calls.length}`, expireTime: new Date(clock.now + 3_600_000).toISOString() }));
      },
    });
    return { provider, calls, clock };
  }

  it("proves the AWS role to Google, acts as the one service account, and reuses the token", async () => {
    const { provider, calls, clock } = federation();
    expect(await Promise.all([provider(), provider()])).toEqual(["play-2", "play-2"]);
    expect(await provider()).toBe("play-2");
    expect(calls.map((c) => c.url)).toEqual([
      "https://sts.googleapis.com/v1/token",
      `https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/${encodeURIComponent(ACCOUNT_EMAIL)}:generateAccessToken`,
    ]);

    const exchange = JSON.parse(String(calls[0].init.body));
    expect(exchange).toMatchObject({
      audience: `//iam.googleapis.com/${PROVIDER}`,
      subjectTokenType: "urn:ietf:params:aws:token-type:aws4_request",
    });
    const proof = JSON.parse(decodeURIComponent(exchange.subjectToken));
    expect(proof).toMatchObject({ url: "https://sts.amazonaws.com/?Action=GetCallerIdentity&Version=2011-06-15", method: "POST" });
    const headers = Object.fromEntries(proof.headers.map((h: { key: string; value: string }) => [h.key.toLowerCase(), h.value]));
    expect(headers).toMatchObject({ host: "sts.amazonaws.com", "x-goog-cloud-target-resource": exchange.audience, "x-amz-security-token": "test-session" });
    // Bound to our provider by the signature, so the proof is useless to any other one.
    expect(headers.authorization).toMatch(/\/us-east-1\/sts\/aws4_request, SignedHeaders=host;x-amz-date;x-amz-security-token;x-goog-cloud-target-resource, /);

    expect((calls[1].init.headers as Record<string, string>).authorization).toBe("Bearer federated");
    expect(JSON.parse(String(calls[1].init.body))).toEqual({ scope: ["https://www.googleapis.com/auth/androidpublisher"] });
    expect(JSON.stringify(calls)).not.toContain(aws.secretAccessKey);

    clock.now += 3_600_000 - 30_000;
    expect(await provider()).toBe("play-4");
  });

  it("fails closed, says only which step failed, and tries again next time", async () => {
    const echo = () => jsonResponse({ error_description: "echoed proof" }, 403);
    for (const [answers, reason] of [
      [{ exchange: echo }, "federation_status_403"],
      [{ exchange: () => jsonResponse({}) }, "federation_no_token"],
      [{ impersonate: echo }, "impersonation_status_403"],
      [{ impersonate: () => jsonResponse({ accessToken: "x" }) }, "impersonation_no_token"],
    ] as const) {
      const { provider, calls } = federation(answers);
      await expect(provider()).rejects.toBeInstanceOf(PlayUnavailable);
      const before = calls.length;
      const error = (await provider().catch((e: unknown) => e)) as Error;
      expect(calls.length).toBeGreaterThan(before);
      expect(JSON.stringify([error.message, error])).toContain(reason);
      expect(JSON.stringify([error.message, error])).not.toContain("echoed");
    }
  });

  it("refuses a reply without a usable token, and recovers on the next good one", async () => {
    const lives = (ms: number, accessToken: unknown = "x") => () => jsonResponse({ accessToken, expireTime: new Date(START + ms).toISOString() });
    const bad: Array<[Parameters<typeof federation>[0] & object, string, number]> = [
      ...["", "  ", null, 7].map((access_token) =>
        [{ exchange: () => jsonResponse({ access_token }) }, "federation_no_token", 1] as [object, string, number]),
      ...[lives(3_600_000, ""), lives(3_600_000, " \n"), lives(3_600_000, null), lives(-1), lives(0), lives(59_999), lives(60_000),
        () => jsonResponse({ accessToken: "x", expireTime: "soon" })].map((impersonate) =>
        [{ impersonate }, "impersonation_no_token", 2] as [object, string, number]),
    ];
    for (const [answers, reason, requests] of bad) {
      const { provider, calls } = federation(answers);
      const error = (await provider().catch((e: unknown) => e)) as Error;
      expect(error).toBeInstanceOf(PlayUnavailable);
      expect(JSON.stringify([error.message, error])).toContain(reason);
      expect(calls).toHaveLength(requests);
      delete answers.exchange;
      delete answers.impersonate;
      expect(await provider()).toBe(`play-${requests + 2}`);
    }
    expect(await federation({ impersonate: lives(60_001) }).provider()).toBe("x");
  });

  it("refuses when the task has no AWS role", async () => {
    const transport = vi.fn();
    const provider = createFederatedTokenProvider({
      provider: PROVIDER, serviceAccountEmail: ACCOUNT_EMAIL, transport,
      credentials: async () => { throw new Error("no role"); },
    });
    await expect(provider()).rejects.toBeInstanceOf(PlayUnavailable);
    expect(transport).not.toHaveBeenCalled();
  });

  it("refuses a setting that names anything else", () => {
    const base = { provider: PROVIDER, serviceAccountEmail: ACCOUNT_EMAIL, credentials: async () => aws };
    for (const provider of ["", "aws", `${PROVIDER}/../other`, `https://evil.example/${PROVIDER}`]) {
      expect(() => createFederatedTokenProvider({ ...base, provider })).toThrow("PLAY_WIF_PROVIDER");
    }
    for (const serviceAccountEmail of ["", "someone@example.com", `a/b${ACCOUNT_EMAIL}`]) {
      expect(() => createFederatedTokenProvider({ ...base, serviceAccountEmail })).toThrow("PLAY_SERVICE_ACCOUNT_EMAIL");
    }
  });
});

describe("the Pub/Sub notification payload", () => {
  it("decodes base64 into a developer notification", () => {
    const data = Buffer.from(JSON.stringify({ packageName: PACKAGE, subscriptionNotification: { notificationType: 2, purchaseToken: "t" } })).toString("base64");
    expect(decodeNotification(data)).toMatchObject({ packageName: PACKAGE, subscriptionNotification: { notificationType: 2, purchaseToken: "t" } });
  });

  it("refuses data that is not a notification", () => {
    expect(() => decodeNotification(Buffer.from("hello").toString("base64"))).toThrow(MalformedNotification);
    expect(() => decodeNotification(Buffer.from(JSON.stringify({ subscriptionNotification: {} })).toString("base64"))).toThrow(MalformedNotification);
  });
});

describe("the Pub/Sub OIDC verifier", () => {
  const NOW = Date.parse("2026-11-13T10:00:00.000Z");
  const audience = "https://api.osratech.invalid/v1/billing/google/rtdn";
  const email = "push@synthetic.invalid";
  const { privateKey, publicKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const other = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const jwk = publicKey.export({ format: "jwk" }) as { kty: string; n: string; e: string };

  function signToken(payload: Record<string, unknown>, options: { kid?: string; key?: typeof privateKey; header?: Record<string, unknown> } = {}): string {
    const encode = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
    const unsigned = `${encode({ alg: "RS256", typ: "JWT", kid: options.kid ?? "kid-1", ...options.header })}.${encode(payload)}`;
    const signer = createSign("RSA-SHA256");
    signer.update(unsigned);
    signer.end();
    return `${unsigned}.${signer.sign(options.key ?? privateKey).toString("base64url")}`;
  }

  const payload = (overrides: Record<string, unknown> = {}) => ({
    iss: "https://accounts.google.com",
    aud: audience,
    email,
    email_verified: true,
    sub: "100000000000000000001",
    iat: Math.floor(NOW / 1000) - 30,
    exp: Math.floor(NOW / 1000) + 3600,
    ...overrides,
  });

  function verifier(overrides: { certs?: unknown; transport?: (url: string, init: RequestInit) => Promise<Response> } = {}) {
    const transport = vi.fn(overrides.transport ?? (async () => jsonResponse(overrides.certs ?? { keys: [{ ...jwk, kid: "kid-1", alg: "RS256", use: "sig" }] })));
    return {
      verify: createGoogleOidcVerifier({ audience, serviceAccountEmail: email, transport, now: () => NOW }),
      transport,
    };
  }

  it("accepts a token Google signed for this audience and signer", async () => {
    const { verify, transport } = verifier();
    const identity = await verify(signToken(payload()));
    expect(identity).toMatchObject({ email, issuer: "https://accounts.google.com" });
    // The certificate set is cached: a second push does not refetch it.
    await verify(signToken(payload()));
    expect(transport).toHaveBeenCalledTimes(1);
  });

  it("refuses a token signed by anyone else", async () => {
    const { verify } = verifier();
    await expect(verify(signToken(payload(), { key: other.privateKey }))).rejects.toBeInstanceOf(OidcRejected);
  });

  it("refuses the wrong audience, signer and issuer", async () => {
    const { verify } = verifier();
    await expect(verify(signToken(payload({ aud: "https://other.invalid" })))).rejects.toBeInstanceOf(OidcRejected);
    await expect(verify(signToken(payload({ email: "someone@synthetic.invalid" })))).rejects.toBeInstanceOf(OidcRejected);
    await expect(verify(signToken(payload({ iss: "https://evil.invalid" })))).rejects.toBeInstanceOf(OidcRejected);
  });

  it("refuses an expired token, an unsigned one, and an unknown key id", async () => {
    const { verify } = verifier();
    await expect(verify(signToken(payload({ exp: Math.floor(NOW / 1000) - 600 })))).rejects.toBeInstanceOf(OidcRejected);
    await expect(verify(signToken(payload(), { header: { alg: "none" } }))).rejects.toBeInstanceOf(OidcRejected);
    await expect(verify(signToken(payload(), { kid: "kid-unknown" }))).rejects.toBeInstanceOf(OidcRejected);
    await expect(verify("not-a-jwt")).rejects.toBeInstanceOf(OidcRejected);
  });

  it("refuses when the certificate set cannot be fetched", async () => {
    const { verify } = verifier({ transport: async () => jsonResponse({}, 500) });
    await expect(verify(signToken(payload()))).rejects.toBeInstanceOf(OidcRejected);
  });
});
