import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { FastifyInstance } from "fastify";
import { authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

const store = new Map<string, string>();
let redisDown = false;
const fakeRedis = {
  get: vi.fn(async (key: string) => store.get(key) ?? null),
  set: vi.fn(async (key: string, value: string, ...args: unknown[]) => {
    if (args.includes("NX") && store.has(key)) return null;
    store.set(key, value);
    return "OK";
  }),
  incr: vi.fn(async (key: string) => {
    if (redisDown) throw new Error("redis down");
    const next = Number(store.get(key) ?? "0") + 1;
    store.set(key, String(next));
    return next;
  }),
  expire: vi.fn(async () => 1),
  del: vi.fn(async () => 1),
};
vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/redis.js", () => ({ getRedis: () => fakeRedis, publishJson: vi.fn(), getJson: vi.fn(async () => null), setJson: vi.fn(), setJsonNx: vi.fn() }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

import { setEmailSender, type EmailMessage } from "../src/lib/email/index.js";
import { helpRequestEmail, SUPPORTED_EMAIL_LOCALES } from "../src/lib/email/templates.js";
import {
  cleanHelpMessage,
  hasReadableHelpRequests,
  helpRequestCutoff,
  messageLength,
  purgeExpiredHelpRequests,
  recipientsKey,
} from "../src/lib/helpRequests.js";
import { signV2 } from "../src/lib/internalAuth.js";
import { setPushProviders } from "../src/lib/push/notify.js";
import type { PushMessage } from "../src/lib/push/types.js";
import { publishFamilyEvent } from "../src/realtime/gateway.js";
import { decryptSnippet, encryptSnippet } from "../src/lib/snippetVault.js";
import { helpRequestRoutes } from "../src/routes/helpRequests.js";

const SECRET = "device-secret-1";
const DEVICE = { id: "dev-1", childId: "child-1", internalSecret: SECRET, child: { familyId: "fam-1" } };
const RECIPIENTS = [
  { id: "parent-1", displayName: "Sara", email: "sara@example.com" },
  { id: "parent-2", displayName: "Omar", email: "omar@example.com" },
];
const MESSAGE = "please talk to me tonight";
const uuid = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;

let app: FastifyInstance;
let pushes: Array<{ token: string; message: PushMessage }>;
let emails: EmailMessage[];

const sendBody = (over: Record<string, unknown> = {}) => ({
  childId: "child-1", deviceId: "dev-1", clientRequestId: uuid(1), recipientsKey: recipientsKey(RECIPIENTS), message: MESSAGE, ...over,
});
function signed(url: string, body: unknown, secret = SECRET, caller?: string) {
  const payload = JSON.stringify(body);
  return app.inject({ method: "POST", url, payload, headers: { "content-type": "application/json", ...signV2(secret, payload, { caller }) } });
}
const send = (over = {}, secret = SECRET) => signed("/v1/help-requests/internal", sendBody(over), secret);

beforeEach(async () => {
  resetPrismaMock();
  store.clear();
  redisDown = false;
  pushes = [];
  emails = [];
  vi.stubEnv("HELP_REQUESTS_ENABLED", "1");
  setPushProviders([{ platform: "android", send: async (token, message) => { pushes.push({ token, message }); return { ok: true }; } }]);
  setEmailSender({ name: "capture", send: async (m) => { emails.push(m); return { ok: true as const, id: "e" }; } });
  prismaMock.device.findUnique.mockResolvedValue(DEVICE);
  prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", displayName: "Sam" });
  prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "c-1" });
  prismaMock.parent.findMany.mockResolvedValue(RECIPIENTS);
  prismaMock.parentPushToken.findMany.mockResolvedValue([
    { id: "t-1", parentId: "parent-1", token: "tok-1", platform: "android", sessionVersion: 0 },
  ]);
  prismaMock.helpRequest.findUnique.mockResolvedValue(null);
  prismaMock.helpRequest.create.mockResolvedValue({ id: "hr-1", createdAt: new Date("2027-01-02T10:00:00Z") });
  prismaMock.helpRequest.deleteMany.mockResolvedValue({ count: 1 });
  app = await buildApp(helpRequestRoutes, "/v1/help-requests");
});
afterEach(async () => {
  await app.close();
  setPushProviders(null);
  setEmailSender(null);
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
});

describe("the switch and its limits", () => {
  it("switched off: the phone is told so, and a send stores nothing", async () => {
    vi.stubEnv("HELP_REQUESTS_ENABLED", "0");
    const screen = await app.inject({ url: "/v1/help-requests/recipients", headers: deviceHeader(app) });
    expect(screen.json()).toEqual({ enabled: false });
    expect((await send()).statusCode).toBe(404);
    expect(prismaMock.helpRequest.create).not.toHaveBeenCalled();
  });

  it("is off unless the switch is exactly 1", async () => {
    for (const value of ["", "true", "yes", " 1"]) {
      vi.stubEnv("HELP_REQUESTS_ENABLED", value);
      expect((await send()).statusCode, `"${value}"`).toBe(404);
    }
  });

  it("expires a message two hours before 30 days, so one failed hourly run keeps none longer", () => {
    expect(helpRequestCutoff(new Date("2027-01-31T00:00:00Z")).toISOString()).toBe("2027-01-01T02:00:00.000Z");
  });

  it("the hourly job deletes expired messages, also when the feature is off", async () => {
    vi.stubEnv("HELP_REQUESTS_ENABLED", "0");
    expect(await purgeExpiredHelpRequests(new Date("2027-01-31T00:00:00Z"))).toBe(1);
    expect(prismaMock.helpRequest.deleteMany).toHaveBeenCalledWith({ where: { createdAt: { lte: new Date("2027-01-01T02:00:00Z") } } });
  });
});

describe("the word in the alerts list that a woken phone reads", () => {
  it("is only there for a named owner or co-parent, and costs no query while the feature is off", async () => {
    prismaMock.helpRequest.findFirst.mockResolvedValue({ id: "hr-1" });
    prismaMock.parent.findUnique.mockResolvedValue({ role: "co-parent" });
    expect(await hasReadableHelpRequests("parent-1", "fam-1")).toBe(true);
    expect(prismaMock.helpRequest.findFirst.mock.calls[0][0].where).toMatchObject({ familyId: "fam-1", recipientIds: { has: "parent-1" } });
    prismaMock.parent.findUnique.mockResolvedValue({ role: "guardian" });
    expect(await hasReadableHelpRequests("parent-1", "fam-1")).toBe(false);
    prismaMock.helpRequest.findFirst.mockRejectedValue(new Error("db down"));
    expect(await hasReadableHelpRequests("parent-1", "fam-1")).toBe(false);
    prismaMock.helpRequest.findFirst.mockClear();
    vi.stubEnv("HELP_REQUESTS_ENABLED", "0");
    expect(await hasReadableHelpRequests("parent-1", "fam-1")).toBe(false);
    expect(prismaMock.helpRequest.findFirst).not.toHaveBeenCalled();
  });
});

describe("GET /recipients", () => {
  it("names the owner and co-parents and asks the database for no other role", async () => {
    const res = await app.inject({ url: "/v1/help-requests/recipients", headers: deviceHeader(app) });
    expect(res.json()).toEqual({
      enabled: true, recipients: [{ displayName: "Sara" }, { displayName: "Omar" }], recipientsKey: recipientsKey(RECIPIENTS), maxMessageLength: 500,
    });
    expect(res.body).not.toContain("@example.com");
    expect(prismaMock.parent.findMany.mock.calls[0][0].where).toEqual({ familyId: "fam-1", role: { in: ["owner", "co-parent"] } });
  });

  it("refuses a parent's token and no token", async () => {
    expect((await app.inject({ url: "/v1/help-requests/recipients", headers: authHeader(app) })).statusCode).toBe(403);
    expect((await app.inject({ url: "/v1/help-requests/recipients" })).statusCode).toBe(401);
  });
});

describe("POST /internal: the child taps Send", () => {
  it("stores the message encrypted, for exactly the people named", async () => {
    const res = await send();
    expect(res.statusCode).toBe(201);
    expect(res.json().id).toBe("hr-1");
    const { data } = prismaMock.helpRequest.create.mock.calls[0][0];
    expect(data.recipientIds).toEqual(["parent-1", "parent-2"]);
    expect(JSON.stringify(data)).not.toContain(MESSAGE);
    expect(decryptSnippet(data.messageEncrypted)).toBe(MESSAGE);
  });

  it("puts the message in no push, email, log line, alert or live event", async () => {
    const lines: string[] = [];
    for (const m of ["log", "info", "warn", "error"] as const) vi.spyOn(console, m).mockImplementation((...a) => void lines.push(a.map(String).join(" ")));
    await send();
    expect(pushes).toHaveLength(1);
    expect(pushes[0].message.data).toEqual({ w: "1" });
    expect(emails.map((e) => e.to)).toEqual(["sara@example.com", "omar@example.com"]);
    const seen = JSON.stringify([pushes, emails, lines]);
    expect(seen).not.toContain(MESSAGE);
    expect(emails[0].subject).toContain("Sam");
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    expect(publishFamilyEvent).not.toHaveBeenCalled();
  });

  it("asks for push tokens of the named owner and co-parents only", async () => {
    await send();
    const where = prismaMock.parent.findMany.mock.calls.at(-1)![0].where;
    expect(where).toMatchObject({ familyId: "fam-1", role: { in: ["owner", "co-parent"] }, AND: [{ id: { in: ["parent-1", "parent-2"] } }] });
    expect(where.OR).toBeUndefined();
  });

  it("a mail or push failure doesn't undo the send", async () => {
    vi.spyOn(console, "warn").mockImplementation(() => undefined);
    setEmailSender({ name: "broken", send: async () => { throw new Error("smtp"); } });
    prismaMock.parentPushToken.findMany.mockRejectedValue(new Error("db"));
    expect((await send()).statusCode).toBe(201);
  });

  it("refuses when the people changed after the child saw the names", async () => {
    prismaMock.parent.findMany.mockResolvedValue([...RECIPIENTS, { id: "parent-3", displayName: "Lina", email: "l@example.com" }]);
    const res = await send();
    expect([res.statusCode, res.json().error]).toEqual([409, "recipients_changed"]);
    expect(prismaMock.helpRequest.create).not.toHaveBeenCalled();
  });

  it("the same tap sent twice is one message, and the second one notifies nobody", async () => {
    prismaMock.helpRequest.findUnique.mockResolvedValue({ id: "hr-1", createdAt: new Date() });
    expect((await send()).statusCode).toBe(200);
    expect(prismaMock.helpRequest.create).not.toHaveBeenCalled();
    expect(pushes).toHaveLength(0);
    expect(emails).toHaveLength(0);
  });

  it("refuses another child, a wrong key, the service key and a replay", async () => {
    expect((await send({ childId: "child-2" })).statusCode).toBe(403);
    expect((await send({}, "wrong")).statusCode).toBe(401);
    vi.stubEnv("INTERNAL_HMAC_SECRET", "service");
    expect((await signed("/v1/help-requests/internal", sendBody(), "service", "ai-engine")).statusCode).toBe(403);
    const payload = JSON.stringify(sendBody());
    const headers = { "content-type": "application/json", ...signV2(SECRET, payload) };
    const once = () => app.inject({ method: "POST", url: "/v1/help-requests/internal", payload, headers });
    expect((await once()).statusCode).toBe(201);
    expect((await once()).statusCode).toBe(401);
  });

  it("refuses without consent, an empty message and one that is too long, counted in characters", async () => {
    expect((await send({ message: " \n\t " })).json().error).toBe("message_empty");
    expect((await send({ message: "x".repeat(501) })).json()).toEqual({ error: "message_too_long", maxMessageLength: 500 });
    expect((await send({ message: "😀".repeat(500) })).statusCode).toBe(201);
    prismaMock.consentRecord.findFirst.mockResolvedValue(null);
    expect((await send({ clientRequestId: uuid(2) })).statusCode).toBe(428);
  });

  it("allows 5 an hour and 20 a day, says when to try again, and refuses when it can't count", async () => {
    vi.useFakeTimers({ toFake: ["Date"], now: new Date("2027-01-02T00:00:30Z") });
    let n = 0;
    const next = () => send({ clientRequestId: uuid(++n) });
    for (let hour = 0; hour < 4; hour++) {
      vi.setSystemTime(new Date(Date.UTC(2027, 0, 2, hour, 0, 30)));
      for (let i = 0; i < 5; i++) expect((await next()).statusCode, `hour ${hour} request ${i + 1}`).toBe(201);
      if (hour === 0) {
        const sixth = await next();
        expect([sixth.statusCode, sixth.headers["retry-after"]]).toEqual([429, "3570"]);
      }
    }
    vi.setSystemTime(new Date(Date.UTC(2027, 0, 2, 4, 0, 30)));
    const overDay = await next();
    expect([overDay.statusCode, overDay.headers["retry-after"]]).toEqual([429, String(20 * 3600 - 30)]);
    redisDown = true;
    expect((await next()).statusCode).toBe(503);
    expect(prismaMock.helpRequest.create).toHaveBeenCalledTimes(20);
    vi.useRealTimers();
  });

  it("cleans control characters and keeps line breaks and scripts", () => {
    expect(cleanHelpMessage("  a\u0000b\r\nc\u0085 ")).toBe("a b\nc");
    expect(cleanHelpMessage("ساعدني\nمن فضلك")).toBe("ساعدني\nمن فضلك");
    expect(messageLength("👋🏽")).toBe(2);
  });
});

describe("POST /internal/take-back", () => {
  const takeBack = (over = {}, secret = SECRET) =>
    signed("/v1/help-requests/internal/take-back", { childId: "child-1", deviceId: "dev-1", requestId: "hr-1", ...over }, secret);

  it("deletes the row, for this child only", async () => {
    expect((await takeBack()).json()).toEqual({ deleted: true });
    expect(prismaMock.helpRequest.deleteMany).toHaveBeenCalledWith({ where: { id: "hr-1", childId: "child-1" } });
    expect((await takeBack({ childId: "child-2" })).statusCode).toBe(403);
    expect((await takeBack({}, "wrong")).statusCode).toBe(401);
    expect(prismaMock.helpRequest.deleteMany).toHaveBeenCalledTimes(1);
  });

  it("works when the feature is off and consent is withdrawn", async () => {
    vi.stubEnv("HELP_REQUESTS_ENABLED", "0");
    prismaMock.consentRecord.findFirst.mockResolvedValue(null);
    expect((await takeBack()).statusCode).toBe(200);
  });
});

describe("the parent reads and deletes", () => {
  const row = { id: "hr-1", childId: "child-1", createdAt: new Date(), child: { displayName: "Sam" } };

  it("the list carries no message, and every read is limited to family, named people and 30 days", async () => {
    prismaMock.helpRequest.findMany.mockResolvedValue([row]);
    prismaMock.helpRequest.findFirst.mockResolvedValue({ ...row, messageEncrypted: encryptSnippet(MESSAGE) });
    const list = await app.inject({ url: "/v1/help-requests", headers: authHeader(app) });
    expect(list.json().items[0]).toMatchObject({ id: "hr-1", childName: "Sam" });
    expect(prismaMock.helpRequest.findMany.mock.calls[0][0].select).not.toHaveProperty("messageEncrypted");
    const one = await app.inject({ url: "/v1/help-requests/hr-1", headers: authHeader(app) });
    expect(one.json().message).toBe(MESSAGE);
    expect(one.headers["cache-control"]).toBe("no-store");
    for (const where of [prismaMock.helpRequest.findMany.mock.calls[0][0].where, prismaMock.helpRequest.findFirst.mock.calls[0][0].where]) {
      expect(where).toMatchObject({ familyId: "fam-1", recipientIds: { has: "parent-1" } });
      expect(Date.now() - where.createdAt.gt.getTime()).toBeGreaterThanOrEqual(30 * 86_400_000 - 2 * 3_600_000);
      expect(Date.now() - where.createdAt.gt.getTime()).toBeLessThan(30 * 86_400_000);
    }
  });

  it("another family, an unnamed parent, a deleted or an expired message all answer the same 404", async () => {
    prismaMock.helpRequest.findFirst.mockResolvedValue(null);
    prismaMock.helpRequest.deleteMany.mockResolvedValue({ count: 0 });
    expect((await app.inject({ url: "/v1/help-requests/hr-1", headers: authHeader(app) })).statusCode).toBe(404);
    expect((await app.inject({ method: "DELETE", url: "/v1/help-requests/hr-1", headers: authHeader(app) })).statusCode).toBe(404);
  });

  it.each([
    ["a guardian, whatever its permissions", { familyId: "fam-1", role: "guardian", permissions: ["alerts"] }],
    ["a co-parent removed a moment ago", null],
    ["a co-parent who moved to another family", { familyId: "fam-2", role: "co-parent" }],
  ])("%s is refused on every route", async (_name, parent) => {
    // The session itself is still live: only the parent's place in the family changed.
    prismaMock.parent.findUnique.mockImplementation(async (args: { select?: { role?: boolean } }) =>
      args.select?.role ? parent : { id: "parent-1", familyId: "fam-1", role: "co-parent", sessionVersion: 0 });
    for (const [method, url] of [["GET", ""], ["GET", "/hr-1"], ["DELETE", "/hr-1"]] as const) {
      const res = await app.inject({ method, url: `/v1/help-requests${url}`, headers: authHeader(app) });
      expect(res.statusCode, `${method} ${url}`).toBe(403);
    }
    expect(prismaMock.helpRequest.findMany).not.toHaveBeenCalled();
    expect(prismaMock.helpRequest.findFirst).not.toHaveBeenCalled();
    expect(prismaMock.helpRequest.deleteMany).not.toHaveBeenCalled();
  });

  it("the child's phone can't read or delete with its own token", async () => {
    expect((await app.inject({ url: "/v1/help-requests", headers: deviceHeader(app) })).statusCode).toBe(403);
    expect((await app.inject({ method: "DELETE", url: "/v1/help-requests/hr-1", headers: deviceHeader(app) })).statusCode).toBe(403);
  });

  it("delete removes the row", async () => {
    const res = await app.inject({ method: "DELETE", url: "/v1/help-requests/hr-1", headers: authHeader(app) });
    expect(res.json()).toEqual({ deleted: true });
    expect(prismaMock.helpRequest.deleteMany).toHaveBeenCalledWith({ where: { id: "hr-1", familyId: "fam-1", recipientIds: { has: "parent-1" } } });
  });
});

describe("the email", () => {
  it("has a subject and body in all seven languages, and says it isn't an SOS", () => {
    const subjects = SUPPORTED_EMAIL_LOCALES.map((l) => helpRequestEmail("a@example.com", { childName: "Sam", link: "https://example.com/d" }, l));
    expect(new Set(subjects.map((m) => m.subject)).size).toBeGreaterThanOrEqual(6); // Indonesian and Malay read the same
    for (const m of subjects) {
      expect(m.subject).toContain("Sam");
      expect(m.text).toContain("https://example.com/d");
    }
    expect(subjects[0].text).toContain("This is not an SOS.");
  });
});
