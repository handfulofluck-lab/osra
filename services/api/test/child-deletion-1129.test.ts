import Fastify from "fastify";
import fastifyJwt from "@fastify/jwt";
import argon2 from "argon2";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { familyRoutes } from "../src/routes/family.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { AUTH_RATE_LIMIT } from "../src/lib/rateLimits.js";
import { verifyTotpFresh } from "../src/lib/mfaVerify.js";
import { CHILD_SCOPED_DELETE_ORDER } from "../src/lib/usageModel.js";
import { setEmailSender, type EmailMessage } from "../src/lib/email/index.js";
import { childDeletedEmail } from "../src/lib/email/templates.js";
import {
  notifyRevokedDeviceWake,
  setPushProviders,
  setRevokedDeviceWakeSender,
  type RevokedDeviceWakeTarget,
} from "../src/lib/push/notify.js";
import type { PushProvider } from "../src/lib/push/types.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("argon2", () => ({
  default: { verify: vi.fn(async () => true), hash: vi.fn(async () => "argon2$stub") },
}));
vi.mock("../src/lib/mfaVerify.js", () => ({ verifyTotpFresh: vi.fn(async () => false) }));

/**
 * #1129: Remove child (re-auth, AUTH_RATE_LIMIT, co-parent family-level alert & email,
 * and post-revocation wake on both `DELETE /v1/family/children/:id` and `DELETE /v1/devices/:id`).
 */

const OWNER = {
  id: "parent-owner",
  familyId: "fam-1",
  email: "owner@example.com",
  displayName: "Nadia",
  role: "owner",
  permissions: [] as string[],
  passwordHash: "hash",
  mfaEnabled: false,
  mfaSecret: null as string | null,
  sessionVersion: 1,
};

const CO_PARENT = {
  id: "parent-co",
  familyId: "fam-1",
  email: "coparent@example.com",
  displayName: "Tariq",
  role: "co-parent",
  permissions: ["alerts", "rules", "devices"],
  passwordHash: "hash",
  mfaEnabled: false,
  mfaSecret: null as string | null,
  sessionVersion: 1,
};

const CHILD = {
  id: "child-1",
  familyId: "fam-1",
  displayName: "Layla",
  birthYear: 2015,
};

const DEVICE_1 = {
  id: "dev-1",
  childId: "child-1",
  platform: "android",
  pushToken: "fcm-token-1",
  child: { familyId: "fam-1" },
};

const authHeader = (
  app: { jwt: { sign: (c: object) => string } },
  claims: { sub: string; familyId: string; role?: string },
) => ({
  authorization: `Bearer ${app.jwt.sign({ role: "parent", ...claims })}`,
});

function seedChildDeleteMocks(opts: {
  caller?: typeof OWNER;
  otherParents?: Array<{ id: string; email: string }>;
  devices?: Array<{ id: string; pushToken: string | null; platform: string }>;
} = {}) {
  const caller = opts.caller ?? OWNER;
  prismaMock.parent.findUnique.mockResolvedValue(caller);
  prismaMock.parent.findMany.mockResolvedValue(opts.otherParents ?? [{ id: CO_PARENT.id, email: CO_PARENT.email }]);
  prismaMock.child.findUnique.mockResolvedValue(CHILD);
  prismaMock.device.findMany.mockResolvedValue(
    opts.devices ?? [{ id: DEVICE_1.id, pushToken: DEVICE_1.pushToken, platform: DEVICE_1.platform }],
  );
  prismaMock.child.delete.mockResolvedValue(CHILD);
  prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
    id: "alert-family-1",
    createdAt: new Date("2026-12-01T06:00:00Z"),
    acknowledged: false,
    ...data,
  }));
  for (const model of CHILD_SCOPED_DELETE_ORDER) {
    if (model !== "child") {
      (prismaMock as unknown as Record<string, Record<string, ReturnType<typeof vi.fn>>>)[model].deleteMany.mockResolvedValue({
        count: 1,
      });
    }
  }
}

beforeEach(() => {
  resetPrismaMock();
  vi.mocked(argon2.verify).mockResolvedValue(true);
  vi.mocked(verifyTotpFresh).mockResolvedValue(false);
  setEmailSender(null);
  setPushProviders(null);
  setRevokedDeviceWakeSender(null);
});

afterEach(() => {
  setEmailSender(null);
  setPushProviders(null);
  setRevokedDeviceWakeSender(null);
});

describe("DELETE /v1/family/children/:id (#1129)", () => {
  it("carries AUTH_RATE_LIMIT (mutant: drop config.rateLimit on DELETE /children/:id)", async () => {
    const seen = new Map<string, unknown>();
    const app = Fastify({ logger: false });
    await app.register(fastifyJwt, { secret: "test-secret" });
    app.addHook("onRoute", (route) => {
      if (route.method === "DELETE") {
        seen.set(route.url, (route.config as { rateLimit?: unknown } | undefined)?.rateLimit);
      }
    });
    await app.register(familyRoutes, { prefix: "/v1/family" });
    await app.ready();
    expect(seen.get("/v1/family/children/:id")).toBe(AUTH_RATE_LIMIT);
    await app.close();
  });

  it("refuses wrong password with 401 reauth_failed and deletes nothing (mutant: skip checkReauth)", async () => {
    seedChildDeleteMocks();
    vi.mocked(argon2.verify).mockResolvedValue(false);
    const app = await buildApp(familyRoutes, "/v1/family");
    const res = await app.inject({
      method: "DELETE",
      url: "/v1/family/children/child-1",
      headers: authHeader(app, { sub: OWNER.id, familyId: OWNER.familyId }),
      payload: { password: "WrongPassword!" },
    });
    expect(res.statusCode).toBe(401);
    expect(res.json()).toEqual({ error: "reauth_failed" });
    expect(prismaMock.child.delete).not.toHaveBeenCalled();
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("refuses MFA-enabled owner without a valid TOTP code with 401 reauth_failed and deletes nothing", async () => {
    seedChildDeleteMocks({ caller: { ...OWNER, mfaEnabled: true, mfaSecret: "JBSWY3DPEHPK3PXP" } });
    vi.mocked(verifyTotpFresh).mockResolvedValue(false);
    const app = await buildApp(familyRoutes, "/v1/family");
    const res = await app.inject({
      method: "DELETE",
      url: "/v1/family/children/child-1",
      headers: authHeader(app, { sub: OWNER.id, familyId: OWNER.familyId }),
      payload: { password: "CorrectPassword!", mfaCode: "123456" },
    });
    expect(res.statusCode).toBe(401);
    expect(res.json()).toEqual({ error: "reauth_failed" });
    expect(prismaMock.child.delete).not.toHaveBeenCalled();
    await app.close();
  });

  it("refuses missing password body with 400 and deletes nothing", async () => {
    seedChildDeleteMocks();
    const app = await buildApp(familyRoutes, "/v1/family");
    const res = await app.inject({
      method: "DELETE",
      url: "/v1/family/children/child-1",
      headers: authHeader(app, { sub: OWNER.id, familyId: OWNER.familyId }),
      payload: {},
    });
    expect(res.statusCode).toBe(400);
    expect(prismaMock.child.delete).not.toHaveBeenCalled();
    await app.close();
  });

  it("refuses non-owner with 403 owner_role_required and device token with 403", async () => {
    seedChildDeleteMocks({ caller: CO_PARENT });
    const app = await buildApp(familyRoutes, "/v1/family");
    const coRes = await app.inject({
      method: "DELETE",
      url: "/v1/family/children/child-1",
      headers: authHeader(app, { sub: CO_PARENT.id, familyId: CO_PARENT.familyId }),
      payload: { password: "CorrectPassword!" },
    });
    expect(coRes.statusCode).toBe(403);
    expect(coRes.json().error).toBe("owner_role_required");

    const devRes = await app.inject({
      method: "DELETE",
      url: "/v1/family/children/child-1",
      headers: authHeader(app, { sub: DEVICE_1.id, familyId: OWNER.familyId, role: "device" }),
      payload: { password: "CorrectPassword!" },
    });
    expect(devRes.statusCode).toBe(403);
    expect(prismaMock.child.delete).not.toHaveBeenCalled();
    await app.close();
  });

  it("erases child, wakes revoked devices AFTER markDeviceRevoked, raises family-level alert, and emails co-parents", async () => {
    seedChildDeleteMocks();
    const events: string[] = [];
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockImplementation(async (key: string) => {
      if (key.startsWith("revoked:device:")) events.push(`revoke:${key}`);
      return "OK";
    });
    redis.publish.mockImplementation(async (channel: string) => {
      if (channel.startsWith("device:")) events.push(`redis-wake:${channel}`);
      return 1;
    });
    const wokenTargets: RevokedDeviceWakeTarget[] = [];
    setRevokedDeviceWakeSender(async (target) => {
      events.push(`push-wake:${target.id}`);
      wokenTargets.push(target);
      return { delivered: 1, clearedToken: false, skipped: null };
    });

    const sentEmails: EmailMessage[] = [];
    setEmailSender({
      name: "test",
      async send(msg) {
        sentEmails.push(msg);
        return { ok: true, id: "msg-1" };
      },
    });

    const app = await buildApp(familyRoutes, "/v1/family");
    const res = await app.inject({
      method: "DELETE",
      url: "/v1/family/children/child-1",
      headers: authHeader(app, { sub: OWNER.id, familyId: OWNER.familyId }),
      payload: { password: "CorrectPassword!" },
    });

    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({ erased: true, childId: "child-1", deletedDevices: ["dev-1"] });

    // Ordering invariant: revocation MUST precede device wake so the woken phone receives 401 device_revoked.
    expect(events.indexOf("revoke:revoked:device:dev-1")).toBeGreaterThanOrEqual(0);
    expect(events.indexOf("redis-wake:device:dev-1:commands")).toBeGreaterThan(
      events.indexOf("revoke:revoked:device:dev-1"),
    );
    expect(events.indexOf("push-wake:dev-1")).toBeGreaterThan(events.indexOf("revoke:revoked:device:dev-1"));
    expect(wokenTargets).toEqual([{ id: "dev-1", pushToken: "fcm-token-1", platform: "android" }]);

    // Family-level alert outlives the deleted child row (`childId: null`, `familyId: fam-1`).
    expect(prismaMock.alert.create).toHaveBeenCalledWith({
      data: expect.objectContaining({
        childId: null,
        familyId: "fam-1",
        severity: "warning",
        category: "child_deleted",
        title: "Layla was removed",
        metadata: expect.objectContaining({
          bodyKey: "alertBodyChildDeleted",
          bodyParams: { who: "Nadia", child: "Layla" },
        }),
      }),
    });

    // Co-parent email: no FSI/PDI in subject (Arabic Bureau 7168426678), body carries isolates and no extra child data.
    expect(sentEmails).toHaveLength(1);
    expect(sentEmails[0].to).toBe(CO_PARENT.email);
    expect(sentEmails[0].subject).toContain("Layla was removed from your OSRA family");
    expect(sentEmails[0].subject).toContain("تمت إزالة Layla من عائلتك في خدمة أسرة");
    expect(sentEmails[0].subject).not.toMatch(/[\u2066-\u2069]/);
    expect(sentEmails[0].text).toContain("Nadia");
    expect(sentEmails[0].text).toContain("Layla");
    await app.close();
  });

  it("asks for the other parents the push may reach, so the mail goes no further", async () => {
    // Mutant: drop the rule; a guardian without `alerts` gets the mail and no push.
    seedChildDeleteMocks({});
    const app = await buildApp(familyRoutes, "/v1/family");
    const res = await app.inject({
      method: "DELETE",
      url: "/v1/family/children/child-1",
      headers: authHeader(app, { sub: OWNER.id, familyId: OWNER.familyId }),
      payload: { password: "CorrectPassword!" },
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.parent.findMany).toHaveBeenCalledWith(expect.objectContaining({
      where: { familyId: OWNER.familyId, id: { not: OWNER.id }, OR: [{ role: { not: "guardian" } }, { role: "guardian", permissions: { has: "alerts" } }] },
    }));
    await app.close();
  });

  it("skips co-parent alert and email when the owner is the only parent in the family", async () => {
    seedChildDeleteMocks({ otherParents: [] });
    const sentEmails: EmailMessage[] = [];
    setEmailSender({
      name: "test",
      async send(msg) {
        sentEmails.push(msg);
        return { ok: true };
      },
    });
    const app = await buildApp(familyRoutes, "/v1/family");
    const res = await app.inject({
      method: "DELETE",
      url: "/v1/family/children/child-1",
      headers: authHeader(app, { sub: OWNER.id, familyId: OWNER.familyId }),
      payload: { password: "CorrectPassword!" },
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    expect(sentEmails).toHaveLength(0);
    await app.close();
  });
});

describe("DELETE /v1/devices/:id wake after revocation (#1129 / #539)", () => {
  it("wakes the revoked device via Redis + push AFTER markDeviceRevoked commits", async () => {
    const events: string[] = [];
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockImplementation(async (key: string) => {
      if (key.startsWith("revoked:device:")) events.push(`revoke:${key}`);
      return "OK";
    });
    redis.publish.mockImplementation(async (channel: string) => {
      if (channel.startsWith("device:")) events.push(`redis-wake:${channel}`);
      return 1;
    });
    const wokenTargets: RevokedDeviceWakeTarget[] = [];
    setRevokedDeviceWakeSender(async (target) => {
      events.push(`push-wake:${target.id}`);
      wokenTargets.push(target);
      return { delivered: 1, clearedToken: false, skipped: null };
    });

    prismaMock.parent.findUnique.mockResolvedValue(OWNER);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE_1);
    prismaMock.device.delete.mockResolvedValue(DEVICE_1);

    const app = await buildApp(deviceRoutes, "/v1/devices");
    const res = await app.inject({
      method: "DELETE",
      url: "/v1/devices/dev-1",
      headers: authHeader(app, { sub: OWNER.id, familyId: OWNER.familyId }),
      payload: { password: "CorrectHorseBatteryStaple!" },
    });

    expect(res.statusCode).toBe(200);
    expect(events.indexOf("revoke:revoked:device:dev-1")).toBeGreaterThanOrEqual(0);
    expect(events.indexOf("redis-wake:device:dev-1:commands")).toBeGreaterThan(
      events.indexOf("revoke:revoked:device:dev-1"),
    );
    expect(events.indexOf("push-wake:dev-1")).toBeGreaterThan(events.indexOf("revoke:revoked:device:dev-1"));
    expect(wokenTargets).toEqual([{ id: "dev-1", pushToken: "fcm-token-1", platform: "android" }]);
    await app.close();
  });

  it("notifyRevokedDeviceWake sends content-free { w: '1' } wake without querying or updating prisma.device", async () => {
    const send = vi.fn(async () => ({ ok: true as const, messageId: "m-revoked" }));
    const provider: PushProvider = { platform: "android", send };
    setPushProviders([provider]);
    const outcome = await notifyRevokedDeviceWake({ id: "dev-9", pushToken: "tok-9", platform: "android" });
    expect(outcome).toEqual({ delivered: 1, clearedToken: false, skipped: null });
    expect(send).toHaveBeenCalledWith("tok-9", expect.objectContaining({ data: { w: "1" }, dataOnly: true }));
    expect(prismaMock.device.findUnique).not.toHaveBeenCalled();
    expect(prismaMock.device.updateMany).not.toHaveBeenCalled();
  });
});

describe("GET /v1/alerts family-level alerts (#1129)", () => {
  it("queries both child-scoped and family-level alerts when childId filter is omitted", async () => {
    prismaMock.parent.findUnique.mockResolvedValue(CO_PARENT);
    prismaMock.alert.count.mockResolvedValue(1);
    prismaMock.alert.findMany.mockResolvedValue([
      {
        id: "al-fam-1",
        childId: null,
        familyId: "fam-1",
        severity: "warning",
        category: "child_deleted",
        title: "Layla was removed",
        body: "Nadia removed Layla from your family on OSRA.",
        metadata: { bodyKey: "alertBodyChildDeleted", bodyParams: { who: "Nadia", child: "Layla" } },
      },
    ]);
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const res = await app.inject({
      method: "GET",
      url: "/v1/alerts",
      headers: authHeader(app, { sub: CO_PARENT.id, familyId: CO_PARENT.familyId }),
    });
    expect(res.statusCode).toBe(200);
    expect(res.json().items).toHaveLength(1);
    expect(prismaMock.alert.findMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: {
          familyId: "fam-1",
          heldDuringSetup: false,
          NOT: { category: "suggestive_site" },
        },
      }),
    );
    await app.close();
  });

  it("childDeletedEmail matches exact EN/AR Bureau wording with no FSI/PDI in subject", () => {
    const en = childDeletedEmail("co@example.com", { childName: "Layla", actorName: "Nadia" }, "en");
    expect(en.subject).toBe("Layla was removed from your OSRA family");
    expect(en.subject).not.toMatch(/[\u2066-\u2069]/);
    expect(en.text).toContain("removed \u2068Layla\u2069 from your family on OSRA");

    const ar = childDeletedEmail("co@example.com", { childName: "ليلى", actorName: "نادية" }, "ar");
    expect(ar.subject).toBe("تمت إزالة ليلى من عائلتك في خدمة أسرة");
    expect(ar.subject).not.toMatch(/[\u2066-\u2069]/);
    expect(ar.text).toContain("تمت إزالة \u2068ليلى\u2069 من عائلتك في خدمة أسرة بطلب من \u2068نادية\u2069");
  });
});
