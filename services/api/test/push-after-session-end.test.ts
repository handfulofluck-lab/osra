import { randomUUID } from "node:crypto";
import type { FastifyInstance } from "fastify";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authRoutes } from "../src/routes/auth.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { meRoutes } from "../src/routes/me.js";
import { getRedis } from "../src/redis.js";
import { setEmailSender } from "../src/lib/email/index.js";
import { notifyParentsOfAlert, setPushProviders } from "../src/lib/push/notify.js";
import { revokeTokenOnce } from "../src/lib/sessions.js";
import { MockRedis, buildApp, evalSessionVersionScript, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("argon2", () => ({
  default: { verify: vi.fn(async (_h: string, p: string) => p === "CorrectHorseBatteryStaple!"), hash: vi.fn(async () => "argon2$stub") },
}));

/**
 * osra#2088: the Parent app shows a notice for every push it cannot read, with the SOS words for an SOS. That is
 * only right if a phone whose session was ended on purpose gets no push at all. One row per way a session ends:
 * an SOS is raised afterwards, and only the phones that are still signed in are sent to.
 *
 * Mutant: call `invalidateSessionsBefore` without `retirePushTokens` AND drop the `rowVersion < minVersion` filter
 * in `notifyParentsOfAlert` -> the ended phone is still sent the SOS.
 */
const PASSWORD = "CorrectHorseBatteryStaple!";
type Row = { id: string; parentId: string; token: string; platform: string; sessionVersion: number; createdAt: Date };
type Session = { token: string; refreshToken: string };
const A = "a".repeat(32);
const B = "b".repeat(32);

describe("after a session is ended, that phone gets no more alerts, an SOS included", () => {
  let app: FastifyInstance;
  let rows: Map<string, Row>;
  let version: number;
  let revoked: Map<string, { jti: string; parentId: string; expiresAt: Date }>;
  let mails: string[];
  let sentTo: string[];

  const parent = () => ({
    id: "p1", familyId: "fam-1", email: "a@osratech.com", displayName: "A", role: "co-parent", permissions: [],
    passwordHash: "h", mfaEnabled: false, mfaSecret: null, emailVerifiedAt: new Date(0), sessionVersion: version,
  });

  beforeEach(async () => {
    resetPrismaMock();
    rows = new Map();
    revoked = new Map();
    version = 0;
    mails = [];
    sentTo = [];
    const store = new Map<string, string>();
    const redis = getRedis() as unknown as MockRedis;
    redis.get.mockImplementation(async (k: string) => store.get(k) ?? null);
    redis.set.mockImplementation(async (...args: unknown[]) => {
      if (args.includes("NX") && store.has(String(args[0]))) return null;
      store.set(String(args[0]), String(args[1]));
      return "OK";
    });
    redis.del.mockImplementation(async (...ks: string[]) => ks.reduce((n, k) => n + (store.delete(k) ? 1 : 0), 0));
    redis.incrby.mockImplementation(async (k: string, n: number) => {
      store.set(k, String(Number(store.get(k) ?? 0) + n));
      return Number(store.get(k));
    });
    redis.smembers.mockResolvedValue([]);
    redis.eval.mockImplementation(async (...args: unknown[]) => {
      const known = await evalSessionVersionScript(redis, args[0], args[2], args[3], args[4]);
      if (known !== undefined) return known;
      const value = store.get(String(args[2])) ?? null; // the reset link's read-and-delete
      store.delete(String(args[2]));
      return value;
    });

    prismaMock.parent.findUnique.mockImplementation(async () => parent());
    prismaMock.parent.findMany.mockImplementation(async () => [{ ...parent(), notificationLevels: null }]);
    prismaMock.parent.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      if (data.sessionVersion) version += 1;
      return parent();
    });
    prismaMock.digestPrefs.findUnique.mockResolvedValue(null);
    prismaMock.phoneVerificationChallenge.updateMany.mockResolvedValue({ count: 0 });
    prismaMock.revokedToken.upsert.mockImplementation(async ({ create }: { create: { jti: string; parentId: string; expiresAt: Date } }) => {
      revoked.set(create.jti, create);
      return create;
    });
    prismaMock.revokedToken.findUnique.mockImplementation(async ({ where }: { where: { jti: string } }) => revoked.get(where.jti) ?? null);
    prismaMock.alert.findMany.mockResolvedValue([]);
    prismaMock.alert.count.mockResolvedValue(0);
    prismaMock.parentPushToken.upsert.mockImplementation(async ({ create }: { create: Omit<Row, "id" | "createdAt"> }) => {
      const row = { ...create, id: randomUUID(), createdAt: new Date() };
      rows.set(create.token, row);
      return row;
    });
    prismaMock.parentPushToken.findMany.mockImplementation(async () => [...rows.values()]);
    prismaMock.parentPushToken.deleteMany.mockImplementation(async ({ where }: { where: { token?: string; parentId?: string; sessionVersion?: { lt: number } } }) => {
      let count = 0;
      for (const row of [...rows.values()]) {
        if (where.token !== undefined && row.token !== where.token) continue;
        if (where.sessionVersion !== undefined && row.sessionVersion >= where.sessionVersion.lt) continue;
        rows.delete(row.token);
        count += 1;
      }
      return { count };
    });
    setPushProviders([{ platform: "android", send: async (token) => { sentTo.push(token); return { ok: true }; } }]);
    setEmailSender({ send: async (message: { text: string }) => { mails.push(message.text); return { ok: true }; } } as never);
    app = await buildApp(async (a) => {
      await a.register(authRoutes, { prefix: "/v1/auth" });
      await a.register(meRoutes, { prefix: "/v1/me" });
      await a.register(alertsRoutes, { prefix: "/v1/alerts" });
    });
  });
  afterEach(async () => {
    setPushProviders(null);
    setEmailSender(null);
    await app.close();
  });

  const call = (method: "GET" | "POST" | "DELETE", url: string, session?: Session, payload?: object) =>
    app.inject({ method, url, ...(session ? { headers: { authorization: `Bearer ${session.token}` } } : {}), ...(payload ? { payload } : {}) });

  async function signIn(pushToken: string): Promise<Session> {
    const login = await call("POST", "/v1/auth/login", undefined, { email: "a@osratech.com", password: PASSWORD });
    expect(login.statusCode).toBe(200);
    const session = login.json() as Session;
    expect((await call("POST", "/v1/me/push-token", session, { token: pushToken, platform: "android" })).statusCode).toBe(201);
    return session;
  }

  async function sosReaches(): Promise<string[]> {
    sentTo = [];
    await notifyParentsOfAlert("fam-1", {
      id: randomUUID(), childId: "c1", severity: "critical", category: "sos", title: "SOS", body: "SOS",
      metadata: { sosDeliveryId: randomUUID(), sosDeliverySeq: 1 },
    });
    return sentTo.sort();
  }

  it("before anything ends, both phones get the SOS", async () => {
    await signIn(A);
    await signIn(B);
    expect(await sosReaches()).toEqual([A, B]);
  });

  it("signing out on one phone (the app removes its push address first) leaves only the other", async () => {
    const a = await signIn(A);
    await signIn(B);
    expect((await call("DELETE", "/v1/me/push-token", a, { token: A })).json()).toEqual({ removed: 1 });
    expect((await call("POST", "/v1/auth/logout", undefined, { refreshToken: a.refreshToken })).statusCode).toBe(200);
    expect(await sosReaches()).toEqual([B]);
  });

  it("a password change reaches only the phone that made it and registered again", async () => {
    const a = await signIn(A);
    await signIn(B);
    const changed = await call("POST", "/v1/auth/password", a, { currentPassword: PASSWORD, newPassword: "AnotherHorseBattery1!" });
    expect(changed.statusCode).toBe(200);
    expect(await sosReaches()).toEqual([]);
    expect((await call("POST", "/v1/me/push-token", changed.json() as Session, { token: A, platform: "android" })).statusCode).toBe(201);
    expect(await sosReaches()).toEqual([A]);
  });

  it("a password reset by e-mail reaches no phone", async () => {
    await signIn(A);
    await signIn(B);
    await call("POST", "/v1/auth/reset/request", undefined, { email: "a@osratech.com" });
    const token = decodeURIComponent(mails.at(-1)!.match(/reset\?token=([^\s"'<]+)/)![1]);
    expect((await call("POST", "/v1/auth/reset/confirm", undefined, { token, password: "AnotherHorseBattery1!" })).statusCode).toBe(200);
    expect(await sosReaches()).toEqual([]);
  });

  it("signing out everywhere reaches no phone, and an ended session cannot register again", async () => {
    const a = await signIn(A);
    const b = await signIn(B);
    expect((await call("POST", "/v1/auth/logout-all", a)).statusCode).toBe(200);
    expect((await call("POST", "/v1/me/push-token", b, { token: B, platform: "android" })).statusCode).toBe(401);
    expect(await sosReaches()).toEqual([]);
  });

  it("the theft protection reaches no phone", async () => {
    const a = await signIn(A);
    await signIn(B);
    expect((await call("POST", "/v1/auth/token/refresh", undefined, { refreshToken: a.refreshToken })).statusCode).toBe(200);
    expect((await call("POST", "/v1/auth/token/refresh", undefined, { refreshToken: a.refreshToken })).json().error).toBe("refresh_token_reused");
    expect(await sosReaches()).toEqual([]);
  });

  it("a parent who is no longer in the family is not sent to, even while a push row is left", async () => {
    await signIn(A);
    prismaMock.parent.findMany.mockResolvedValue([]);
    expect(rows.size).toBe(1);
    expect(await sosReaches()).toEqual([]);
  });

  it("one access token on the ended list behaves like an expired one: refused, still sent to, renewed without theft", async () => {
    const a = await signIn(A);
    const { jti } = app.jwt.decode(a.token) as { jti: string };
    await revokeTokenOnce(jti, "p1");
    expect((await call("GET", "/v1/alerts?ack=false", a)).statusCode).toBe(401);
    expect(await sosReaches()).toEqual([A]);
    const renewed = await call("POST", "/v1/auth/token/refresh", undefined, { refreshToken: a.refreshToken });
    expect(renewed.statusCode).toBe(200);
    expect((await call("GET", "/v1/alerts?ack=false", renewed.json() as Session)).statusCode).toBe(200);
    expect(version).toBe(0);
    expect(await sosReaches()).toEqual([A]);
  });
});
