import type { AddressInfo, Server } from "node:net";
import Fastify from "fastify";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createSender, type SenderLogEntry, type SenderOptions } from "../src/egress/sender.js";
import { PlayUnavailable, PurchaseRejected, createPlayClient } from "../src/lib/billing/google.js";
import { createFederatedTokenProvider } from "../src/lib/billing/googleFederation.js";
import { createRemotePlayClient, remoteGoogleKeys } from "../src/lib/billing/remote.js";
import { buildDeviceWakeMessage } from "../src/lib/push/messages.js";
import { billingRoutes } from "../src/routes/billing.js";

const TOKEN = "made-up.purchase_1";
const PRODUCT = "com.osratech.family.monthly";
const APP = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.osratech.osraparent/purchases";
const PURCHASE = {
  subscriptionState: "SUBSCRIPTION_STATE_ACTIVE",
  acknowledgementState: "ACKNOWLEDGEMENT_STATE_PENDING",
  externalAccountIdentifiers: { obfuscatedExternalAccountId: "family-1" },
  lineItems: [{ productId: PRODUCT, expiryTime: "2027-02-01T00:00:00Z", autoRenewingPlan: { autoRenewEnabled: true } }],
};

let exit: Server;
let url: string;
let log: SenderLogEntry[];
let calls: string[];
/** What Google's purchase service answers. The two sign-in calls always work. */
let google: () => Response | Promise<Response>;

const transport = async (target: string, init: RequestInit) => {
  calls.push(`${init.method} ${target}`);
  if (target.startsWith("https://sts.")) return Response.json({ access_token: "FEDERATED" });
  if (target.startsWith("https://iamcredentials.")) return Response.json({ accessToken: "GOOGLE-ACCESS", expireTime: "2099-01-01T00:00:00Z" });
  return google();
};
const realPlay = () =>
  createPlayClient({
    packageName: "com.osratech.osraparent",
    transport,
    getAccessToken: createFederatedTokenProvider({
      provider: "projects/1/locations/global/workloadIdentityPools/osra-production/providers/aws",
      serviceAccountEmail: "play-billing@osra-test.iam.gserviceaccount.com",
      credentials: async () => ({ accessKeyId: "AKIDEXAMPLE", secretAccessKey: "synthetic" }),
      transport,
    }),
  });

async function start(options: Partial<SenderOptions> = {}) {
  exit?.close();
  exit = createSender({ providers: [], play: realPlay(), log: (entry) => log.push(entry), ...options }) as Server;
  await new Promise<void>((done) => exit.listen(0, "127.0.0.1", done));
  url = `http://127.0.0.1:${(exit.address() as AddressInfo).port}`;
}
const post = (path: string, body: unknown) => fetch(`${url}${path}`, { method: "POST", body: JSON.stringify(body) });
const SENT = { event: "billing", provider: "google", decision: "sent" };
const failed = (reason: string) => ({ event: "billing", provider: "google", decision: "failed", reason });

beforeEach(async () => {
  [log, calls, google] = [[], [], () => Response.json(PURCHASE)];
  await start();
});
afterEach(() => {
  exit.close();
  vi.unstubAllEnvs();
});

describe("a Play purchase through the exit", () => {
  it("is the same answer as a direct check, from the same address", async () => {
    const direct = await realPlay().verifySubscription(TOKEN);
    const directCalls = calls.splice(0);
    expect(await createRemotePlayClient(url).verifySubscription(TOKEN)).toEqual(direct);
    expect(calls).toEqual(directCalls);
    expect(calls.at(-1)).toBe(`GET ${APP}/subscriptionsv2/tokens/${TOKEN}`);
    expect(log).toEqual([SENT]);
  });

  it("is confirmed to Google, and a second confirmation is fine", async () => {
    google = () => Response.json({});
    await createRemotePlayClient(url).acknowledgeSubscription(TOKEN, PRODUCT);
    google = () => new Response("already acknowledged", { status: 400 });
    await createRemotePlayClient(url).acknowledgeSubscription(TOKEN, PRODUCT);
    expect(calls.at(-1)).toBe(`POST ${APP}/subscriptions/${PRODUCT}/tokens/${TOKEN}:acknowledge`);
    expect(log).toEqual([SENT, SENT]);
  });

  it("that Google does not know is rejected, and does not count as a failure of the service", async () => {
    google = () => new Response("", { status: 404 });
    await expect(createRemotePlayClient(url).verifySubscription(TOKEN)).rejects.toEqual(new PurchaseRejected("verify_status_404"));
    expect(log).toEqual([failed("rejected")]);
  });

  it.each([401, 403, 429, 500])("is unavailable, never rejected, when Google answers %s", async (status) => {
    google = () => new Response("", { status });
    await expect(createRemotePlayClient(url).verifySubscription(TOKEN)).rejects.toBeInstanceOf(PlayUnavailable);
    expect(log).toEqual([failed("provider")]);
  });

  it("whose confirmation fails always rings, because Google refunds it after three days", async () => {
    google = () => new Response("", { status: 404 });
    await expect(createRemotePlayClient(url).acknowledgeSubscription(TOKEN, PRODUCT)).rejects.toBeInstanceOf(PurchaseRejected);
    expect(log).toEqual([failed("provider")]);
  });

  it("is unavailable when no exit runs, or when the exit refuses or answers nonsense", async () => {
    for (const answer of [new Response("", { status: 400 }), new Response("", { status: 503 }), new Response("<html>")]) {
      await expect(createRemotePlayClient(url, async () => answer).verifySubscription(TOKEN)).rejects.toBeInstanceOf(PlayUnavailable);
    }
    await new Promise((done) => exit.close(done));
    await expect(createRemotePlayClient(url).verifySubscription(TOKEN)).rejects.toBeInstanceOf(PlayUnavailable);
    expect(calls).toEqual([]);
  });

  it("is tried again when the connection breaks", async () => {
    let tries = 0;
    const flaky = async (target: string, init: RequestInit) => {
      tries += 1;
      if (tries === 1) throw new TypeError("fetch failed");
      return fetch(target, init);
    };
    expect((await createRemotePlayClient(url, flaky).verifySubscription(TOKEN)).state).toBe("active");
    expect(tries).toBe(2);
  });

  it("never shows Google's tokens to the API or the log", async () => {
    const lines: string[] = [];
    const print = vi.spyOn(console, "log").mockImplementation((line: string) => void lines.push(line));
    let answers = "";
    try {
      await start({ log: undefined });
      answers += await (await post("/play/verify", { purchaseToken: TOKEN })).text();
      google = () => new Response("GOOGLE-ACCESS", { status: 500 });
      answers += await (await post("/play/verify", { purchaseToken: TOKEN })).text();
    } finally {
      print.mockRestore();
    }
    expect(answers).not.toMatch(/GOOGLE-ACCESS|FEDERATED/);
    expect(lines).toHaveLength(2);
    expect(lines.join()).not.toMatch(/GOOGLE-ACCESS|FEDERATED|made-up|family-1/);
  });
});

describe("the exit refuses", () => {
  it.each<[string, string, unknown, SenderLogEntry["reason"]]>([
    ["words as a purchase token", "/play/verify", { purchaseToken: "a child's words" }, "token"],
    ["a step up in the address", "/play/verify", { purchaseToken: ".." }, "token"],
    ["a token over 4096 characters", "/play/verify", { purchaseToken: "a".repeat(4097) }, "token"],
    ["no token", "/play/acknowledge", { productId: PRODUCT }, "token"],
    ["a path as a product", "/play/acknowledge", { purchaseToken: TOKEN, productId: "../x" }, "malformed"],
    ["no product", "/play/acknowledge", { purchaseToken: TOKEN }, "malformed"],
  ])("%s", async (_name, path, body, reason) => {
    expect((await post(path, body)).status).toBe(400);
    expect(calls).toEqual([]);
    expect(log).toEqual([{ event: "billing", provider: "google", decision: "refused", reason }]);
  });

  it("another Play operation, and a name every object has", async () => {
    for (const path of ["/play/refund", "/play/verify/x", "/constructor"]) {
      expect((await post(path, { purchaseToken: TOKEN })).status).toBe(404);
    }
    expect(calls).toEqual([]);
  });

  it("every payment question while Play is off", async () => {
    const googleKeys = vi.fn();
    await start({ play: undefined, googleKeys });
    for (const path of ["/play/verify", "/play/acknowledge", "/google/keys"]) {
      expect((await post(path, { purchaseToken: TOKEN, productId: PRODUCT })).status).toBe(503);
    }
    expect(googleKeys).not.toHaveBeenCalled();
  });

  it("payments when half of its places are taken, and still sends a push", async () => {
    let finish = () => {};
    google = () => new Promise((done) => (finish = () => done(Response.json(PURCHASE))));
    const android = { platform: "android" as const, send: async () => ({ ok: true as const }) };
    await start({ providers: [android], maxInFlight: 2 });
    const first = post("/play/verify", { purchaseToken: TOKEN });
    await vi.waitFor(() => expect(calls.at(-1)).toContain("subscriptionsv2"));
    expect((await post("/play/verify", { purchaseToken: TOKEN })).status).toBe(503);
    const wake = { platform: "android", token: "cXyZ_12-3:APA91bSynthetic", message: buildDeviceWakeMessage() };
    expect((await post("/push", wake)).status).toBe(200);
    finish();
    expect((await first).status).toBe(200);
  });
});

describe("the API behind the closed exit", () => {
  it.each(["a child's words", "..", ""])("does not pass on a purchase token that cannot be one (%j)", async (token) => {
    await expect(createRemotePlayClient(url).verifySubscription(token)).rejects.toBeInstanceOf(PurchaseRejected);
    await expect(createRemotePlayClient(url).acknowledgeSubscription(token, PRODUCT)).rejects.toBeInstanceOf(PurchaseRejected);
    expect(log).toEqual([]);
  });

  it("gets Google's public keys from the exit, whatever address is asked for", async () => {
    const googleKeys = vi.fn(async () => Response.json({ keys: [{ kid: "k" }] }));
    await start({ googleKeys });
    expect(await (await remoteGoogleKeys(url)("https://example.com", {})).json()).toEqual({ keys: [{ kid: "k" }] });
    googleKeys.mockImplementation(async () => new Response("", { status: 500 }));
    await expect(remoteGoogleKeys(url)("https://example.com", {})).rejects.toBeInstanceOf(PlayUnavailable);
    expect(log).toEqual([SENT, failed("provider")]);
  });

  it("asks the exit, not Google, for the keys that check a Play notice", async () => {
    const googleKeys = vi.fn(async () => Response.json({ keys: [] }));
    await start({ googleKeys });
    vi.stubEnv("OSRA_PUSH_SENDER_URL", url);
    vi.stubEnv("PLAY_RTDN_AUDIENCE", "https://api.example.com/rtdn");
    vi.stubEnv("PLAY_RTDN_SERVICE_ACCOUNT_EMAIL", "play-push@osra-test.iam.gserviceaccount.com");
    const part = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
    const now = Math.floor(Date.now() / 1000);
    const claims = { iss: "https://accounts.google.com", aud: "https://api.example.com/rtdn", email: "play-push@osra-test.iam.gserviceaccount.com", email_verified: true, sub: "1", iat: now, exp: now + 600 };
    const app = Fastify();
    await app.register(billingRoutes);
    const res = await app.inject({
      method: "POST",
      url: "/google/rtdn",
      headers: { authorization: `Bearer ${part({ alg: "RS256", kid: "k" })}.${part(claims)}.c2ln` },
      payload: {},
    });
    expect(res.statusCode).toBe(401);
    expect(googleKeys).toHaveBeenCalled();
    await app.close();
  });
});
