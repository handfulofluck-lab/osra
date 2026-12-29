import { generateKeyPairSync } from "node:crypto";
import { connect, type AddressInfo, type Server } from "node:net";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createSender, type SenderLogEntry, type SenderOptions } from "../src/egress/sender.js";
import { ApnsProvider, type ApnsTransport } from "../src/lib/push/apns.js";
import { FAMILY_WAIT_PUSHES, MFA_RESET_PUSHES, SUPPORTED_EMAIL_LOCALES } from "../src/lib/email/templates.js";
import * as messages from "../src/lib/push/messages.js";
import { FcmProvider } from "../src/lib/push/fcm.js";
import {
  buildDeviceRingMessage, buildDeviceWakeMessage, buildParentAlertMessage, getPushProviders, sendPush, setPushProviders,
} from "../src/lib/push/notify.js";
import { RemotePushProvider } from "../src/lib/push/remote.js";
import type { PushMessage, PushPlatform } from "../src/lib/push/types.js";

const FCM_TOKEN = "cXyZ_12-3:APA91bSynthetic";
const APNS_TOKEN = "ab".repeat(32);
const ID = "3f2b8c1e-5d4a-4e6f-8a7b-9c0d1e2f3a4b";
const sos = { category: "sos", metadata: { sosDeliveryId: ID, sosDeliverySeq: 2 } };
const grouped = (category: string) => ({ category, metadata: { pushDeliveryId: ID, pushDeliverySeq: 3 } });
const CRITICAL = { APNS_CRITICAL_ALERTS_ENABLED: "true" };

/** Every message the API builds today, and the transport it takes. */
const REAL: [string, PushPlatform, PushMessage][] = [
  ["Android parent alert", "android", buildParentAlertMessage("android", { category: "social_concern", metadata: {} })],
  ["Android parent SOS", "android", buildParentAlertMessage("android", sos)],
  ["iPhone parent alert", "android", buildParentAlertMessage("ios", { category: "usage", metadata: {} })],
  ["iPhone parent quiet alert", "android", buildParentAlertMessage("ios", undefined, {}, "quiet")],
  ["iPhone parent grouped alert", "android", buildParentAlertMessage("ios", grouped("social_concern"))],
  ["iPhone parent grouped chat, quiet", "android", buildParentAlertMessage("ios", grouped("gaming_chat"), {}, "quiet")],
  ["iPhone parent SOS", "android", buildParentAlertMessage("ios", sos, {})],
  ["iPhone parent SOS, critical", "android", buildParentAlertMessage("ios", sos, CRITICAL)],
  ["Android child wake", "android", buildDeviceWakeMessage()],
  ["iPhone child wake", "ios", buildDeviceWakeMessage()],
  ["iPhone child ring", "ios", buildDeviceRingMessage()],
  ...MFA_RESET_PUSHES.flatMap((about) => (["both", ...SUPPORTED_EMAIL_LOCALES] as const).map(
    (locale): [string, PushPlatform, PushMessage] => [`Reset of two-step verification, ${about}, ${locale}`, "android", messages.buildResetPushMessage(about, locale)])),
  ...FAMILY_WAIT_PUSHES.flatMap((about) => (["both", ...SUPPORTED_EMAIL_LOCALES] as const).map(
    (locale): [string, PushPlatform, PushMessage] => [`Deletion of a family, ${about}, ${locale}`, "android", messages.buildFamilyWaitPushMessage(about, locale)])),
];

const { privateKey: rsa } = generateKeyPairSync("rsa", { modulusLength: 2048, privateKeyEncoding: { type: "pkcs8", format: "pem" }, publicKeyEncoding: { type: "spki", format: "pem" } });
const { privateKey: ec } = generateKeyPairSync("ec", { namedCurve: "P-256", privateKeyEncoding: { type: "pkcs8", format: "pem" }, publicKeyEncoding: { type: "spki", format: "pem" } });

let sender: Server;
let url: string;
let log: SenderLogEntry[];
let wire: { url: string; body: string }[];
let googleStatus: number;

function realProviders() {
  const google = async (target: string, init?: RequestInit) => {
    if (target.endsWith("/token")) return Response.json({ access_token: "synthetic", expires_in: 3600 });
    wire.push({ url: target, body: String(init?.body) });
    return googleStatus === 200
      ? Response.json({ name: "projects/osra/messages/1" })
      : Response.json({ error: { status: "NOT_FOUND" } }, { status: googleStatus });
  };
  const apple: ApnsTransport = async (host, path, headers, body) => {
    wire.push({ url: `${host}${path} ${headers["apns-topic"]}`, body });
    return { status: 200, body: "" };
  };
  return [
    new FcmProvider({ project_id: "osra", client_email: "push@example.test", private_key: rsa }, google),
    new ApnsProvider({ keyP8: ec, keyId: "K", teamId: "T", bundleId: "parent", deviceBundleId: "child", host: "https://api.push.apple.com" }, apple),
  ];
}

async function start(options: Partial<SenderOptions> = {}) {
  sender?.close();
  sender = createSender({ providers: realProviders(), log: (entry) => log.push(entry), ...options }) as Server;
  await new Promise<void>((done) => sender.listen(0, "127.0.0.1", done));
  url = `http://127.0.0.1:${(sender.address() as AddressInfo).port}`;
}
const post = (body: unknown) =>
  fetch(`${url}/push`, { method: "POST", body: typeof body === "string" ? body : JSON.stringify(body) }).then((res) => res.status);
const tokenFor = (platform: PushPlatform) => (platform === "ios" ? APNS_TOKEN : FCM_TOKEN);

beforeEach(async () => {
  [log, wire, googleStatus] = [[], [], 200];
  await start();
});
afterEach(() => {
  sender.close();
  setPushProviders(null);
  vi.unstubAllEnvs();
});

describe("the push sender sends OSRA's own messages", () => {
  it.each(REAL)("%s arrives exactly as a direct send would", async (_name, platform, message) => {
    const direct = realProviders().find((p) => p.platform === platform)!;
    expect((await direct.send(tokenFor(platform), message)).ok).toBe(true);
    expect((await new RemotePushProvider(platform, url).send(tokenFor(platform), message)).ok).toBe(true);
    expect(wire).toHaveLength(2);
    expect(wire[1]).toEqual(wire[0]);
    expect(log).toEqual([{ event: "push", provider: platform === "ios" ? "apple" : "google", decision: "sent" }]);
  });

  it("returns the provider's answer, so a dead token is still cleared and the message id still logged", async () => {
    const remote = new RemotePushProvider("android", url);
    expect(await remote.send(FCM_TOKEN, buildDeviceWakeMessage())).toEqual({ ok: true, messageId: "projects/osra/messages/1" });
    googleStatus = 404;
    expect(await remote.send(FCM_TOKEN, buildDeviceWakeMessage())).toMatchObject({ ok: false, invalidToken: true });
    expect(log.at(-1)).toEqual({ event: "push", provider: "google", decision: "failed", reason: "dead_token" });
  });
});

describe("a new push message cannot be forgotten", () => {
  it("has every builder in the table above", () => {
    const builders = Object.entries(messages).filter(([name]) => name.startsWith("build")).map(([name]) => name).sort();
    expect(builders, "add the new builder to REAL, and to knownMessage in lib/push/messages.ts").toEqual(
      ["buildDeviceRingMessage", "buildDeviceWakeMessage", "buildFamilyWaitPushMessage", "buildParentAlertMessage", "buildResetPushMessage"],
    );
  });

  it("is not sent in any environment without an entry in the list", async () => {
    const send = vi.fn(async () => ({ ok: true as const }));
    const complain = vi.spyOn(console, "error").mockImplementation(() => {});
    const forgotten: PushMessage = { data: { w: "2" }, dataOnly: true, priority: "high" };
    expect(await sendPush({ platform: "android", send }, FCM_TOKEN, forgotten)).toMatchObject({ ok: false, invalidToken: false });
    expect(send).not.toHaveBeenCalled();
    expect(complain).toHaveBeenCalledOnce();
    complain.mockRestore();
    for (const [, platform, message] of REAL) expect((await sendPush({ platform, send }, "t", message)).ok).toBe(true);
  });
});

describe("the push sender refuses everything else", () => {
  const wake = buildDeviceWakeMessage();
  const alert = buildParentAlertMessage("ios");
  it.each<[string, SenderLogEntry["reason"], unknown]>([
    ["words in the title", "message", { platform: "android", token: FCM_TOKEN, message: { ...alert, title: "a child's words" } }],
    ["words in the data", "message", { platform: "android", token: FCM_TOKEN, message: { ...wake, data: { w: "a child's words" } } }],
    ["an extra data field", "message", { platform: "android", token: FCM_TOKEN, message: { ...wake, data: { w: "1", x: "1" } } }],
    ["words as the delivery id", "message", { platform: "android", token: FCM_TOKEN, message: { ...alert, data: { w: "1", g: "1" }, apnsCollapseId: "a child's words" } }],
    ["words as the thread", "message", { platform: "ios", token: APNS_TOKEN, message: { ...wake, threadId: "a child's words" } }],
    ["the ring through Google", "message", { platform: "android", token: FCM_TOKEN, message: buildDeviceRingMessage() }],
    ["a parent alert through Apple", "message", { platform: "ios", token: APNS_TOKEN, message: alert }],
    ["another word in a reset message", "message", { platform: "android", token: FCM_TOKEN, message: { ...messages.buildResetPushMessage("own", "en"), body: "a child's words" } }],
    ["a reset message through Apple", "message", { platform: "ios", token: APNS_TOKEN, message: messages.buildResetPushMessage("own", "en") }],
    ["no message", "message", { platform: "android", token: FCM_TOKEN }],
    ["a null message", "message", { platform: "android", token: FCM_TOKEN, message: null }],
    ["a path as an Apple token", "token", { platform: "ios", token: `../${APNS_TOKEN}`, message: wake }],
    ["text as a Google token", "token", { platform: "android", token: "a child's words", message: wake }],
    ["another platform", "malformed", { platform: "web", token: FCM_TOKEN, message: wake }],
    ["text that is not JSON", "malformed", "a child's words"],
    ["null", "malformed", "null"],
  ])("%s", async (_name, reason, body) => {
    expect(await post(body)).toBe(400);
    expect(wire).toEqual([]);
    expect(log).toEqual([{ event: "push", provider: expect.any(String), decision: "refused", reason }]);
  });

  it("ignores an address, project or header the caller adds", async () => {
    expect(await post({ platform: "android", token: FCM_TOKEN, message: wake, url: "https://example.com", project: "other" })).toBe(200);
    expect(wire[0].url).toBe("https://fcm.googleapis.com/v1/projects/osra/messages:send");
  });

  it("a body over the limit, other paths and other methods", async () => {
    await post("x".repeat(20_000)).catch(() => {});
    expect((await fetch(`${url}/health`)).status).toBe(200);
    expect((await fetch(`${url}/push`)).status).toBe(404);
    expect((await fetch(`${url}/other`, { method: "POST" })).status).toBe(404);
    expect(wire).toEqual([]);
    expect(log.map((entry) => entry.reason)).toEqual(["malformed", "not_push", "not_push"]);
  });

  it.each<[string, string, SenderLogEntry["reason"]]>([
    ["a TLS greeting", "\x16\x03\x01\x02\x00\x01", "not_http"],
    ["words", "a child's words\r\n\r\n", "not_http"],
    ["a tunnel", "CONNECT example.com:443 HTTP/1.1\r\nhost: example.com:443\r\n\r\n", "not_push"],
    ["headers that are too long", `GET /health HTTP/1.1\r\nx: ${"x".repeat(40_000)}\r\n\r\n`, "not_http"],
  ])("counts %s as refused, although it is not a valid request", async (_name, bytes, reason) => {
    const socket = connect(Number(new URL(url).port), "127.0.0.1");
    socket.on("error", () => {});
    const closed = new Promise((done) => socket.on("close", done));
    socket.resume();
    socket.write(bytes, "latin1");
    await closed;
    expect(log).toEqual([{ event: "push", provider: "unknown", decision: "refused", reason }]);
    expect(wire).toEqual([]);
  });

  it("does not count a caller that only hangs up", async () => {
    const socket = connect(Number(new URL(url).port), "127.0.0.1");
    await new Promise((done) => socket.on("connect", done));
    socket.destroy();
    await new Promise((done) => setTimeout(done, 50));
    expect(log).toEqual([]);
  });

  it("a push over the limit, and takes the next one when a place is free", async () => {
    let finish = () => {};
    const slow = { platform: "android" as const, send: () => new Promise<{ ok: true }>((done) => (finish = () => done({ ok: true }))) };
    await start({ providers: [slow], maxInFlight: 1 });
    const body = { platform: "android", token: FCM_TOKEN, message: wake };
    const first = post(body);
    await vi.waitFor(async () => expect(await post(body)).toBe(503));
    finish();
    expect(await first).toBe(200);
    const next = post(body);
    await new Promise((done) => setTimeout(done, 50));
    finish();
    expect(await next).toBe(200);
  });

  it("prints the time and nothing the caller chose", async () => {
    const lines: string[] = [];
    const print = vi.spyOn(console, "log").mockImplementation((line: string) => void lines.push(line));
    try {
      await start({ log: undefined });
      await post({ platform: "android", token: "a child's words", message: wake });
      await post({ platform: "android", token: FCM_TOKEN, message: wake });
    } finally {
      print.mockRestore();
    }
    expect(lines.map((line) => Object.keys(JSON.parse(line)))).toEqual([["time", "event", "provider", "decision", "reason"], ["time", "event", "provider", "decision"]]);
    expect(lines.join()).not.toMatch(/words|APA91b/);
  });
});

describe("the API behind the closed exit", () => {
  it("uses the sender for both platforms, also when a push key is present", () => {
    vi.stubEnv("OSRA_PUSH_SENDER_URL", url);
    vi.stubEnv("APNS_DEVICE_BUNDLE_ID", "child");
    vi.stubEnv("FCM_SERVICE_ACCOUNT_JSON", "{}");
    setPushProviders(null);
    const providers = [...getPushProviders().values()];
    expect(providers.map((p) => p.platform)).toEqual(["android", "ios"]);
    expect(providers.every((p) => p instanceof RemotePushProvider)).toBe(true);
    expect(getPushProviders().get("ios")?.canWakeDevices).toBe(true);
  });

  it("reports a failed push when no sender runs, and keeps the token", async () => {
    await new Promise((done) => sender.close(done));
    const result = await new RemotePushProvider("android", url).send(FCM_TOKEN, buildDeviceWakeMessage());
    expect(result).toMatchObject({ ok: false, invalidToken: false, reason: expect.stringContaining("push sender") });
    expect(wire).toEqual([]);
  });

  it("reports a refusal as a failed push, and keeps the token", async () => {
    const result = await new RemotePushProvider("android", url).send(FCM_TOKEN, { ...buildDeviceWakeMessage(), title: "x" });
    expect(result).toEqual({ ok: false, invalidToken: false, reason: "push sender: HTTP 400" });
  });
});
