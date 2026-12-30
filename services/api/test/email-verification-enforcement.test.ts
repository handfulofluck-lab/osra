import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  ALSO_COVERED,
  ALWAYS_OPEN,
  emailVerificationGuard,
  needsConfirmedAddress,
  requireVerifiedEmail,
  requireVerifiedEmailWhenRequired,
} from "../src/middleware/requireVerifiedEmail.js";
import { getRedis } from "../src/redis.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { familyRoutes } from "../src/routes/family.js";
import { inviteRoutes } from "../src/routes/invites.js";
import { meRoutes } from "../src/routes/me.js";
import { authHeader, buildApp, deviceHeader, prismaMock, type MockRedis, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/** ADR-0051 §4 (#1319 Task 4): verified-mail enforcement on the server. */

const VERIFIED = new Date("2026-11-29T10:00:00Z");
const REQUIRED = new Date("2026-11-29T09:00:00Z");
const BASE = { id: "parent-1", familyId: "fam-1", email: "p@example.com", role: "owner", permissions: [] as string[], mfaEnabled: false, mfaSecret: null };
const requiredUnverified = { ...BASE, emailVerifiedAt: null, emailVerificationRequiredAt: REQUIRED };
const requiredVerified = { ...BASE, emailVerifiedAt: VERIFIED, emailVerificationRequiredAt: REQUIRED };
const legacyUnverified = { ...BASE, emailVerifiedAt: null, emailVerificationRequiredAt: null };

const read = (rel: string) => readFileSync(fileURLToPath(new URL(rel, import.meta.url)), "utf8");

/** Stand-ins for real routes, behind the global guard exactly as server.ts orders it. */
const COVERED = [
  "GET /v1/alerts/:id", "GET /v1/devices", "GET /v1/family/children/:id", "GET /v1/rules/:childId", "GET /v1/help-requests/:id",
  "POST /v1/alerts/:id/ack", "PUT /v1/rules/:childId", "POST /v1/controls/children/:childId/pause", "POST /v1/devices/:id/command",
  "DELETE /v1/devices/:id", "POST /v1/location/geofences", "POST /v1/family/children", "DELETE /v1/family/children/:id",
  "POST /v1/social/events/:id/feedback", "POST /v1/ws-ticket", "POST /v1/me/push-token",
];
const OPEN = [
  "GET /v1/family/me", "GET /v1/family/invites", "POST /v1/family/invites/:id/accept", "DELETE /v1/family", "DELETE /v1/me",
  "DELETE /v1/me/push-token", "POST /v1/me/email-verification/resend", "POST /v1/auth/logout",
  "POST /v1/devices/pair/claims/:claimId/deny", "POST /v1/family/children/:id/consent/revoke",
];
const call = (route: string) => {
  const [method, url] = route.split(" ") as ["GET", string];
  return { method, url: url.replace(/:\w+/g, "x-1") };
};

async function guardedApp() {
  return buildApp(async (app) => {
    app.addHook("preHandler", async (req) => {
      await req.jwtVerify().catch(() => undefined);
    });
    app.addHook("preHandler", emailVerificationGuard);
    for (const route of [...COVERED, ...OPEN]) {
      const [method, url] = route.split(" ") as ["GET", string];
      app.route({ method, url, handler: async () => ({ ok: true }) });
    }
    app.post("/gated/all", { preHandler: requireVerifiedEmail }, async () => ({ ok: true }));
    app.post("/gated/required", { preHandler: requireVerifiedEmailWhenRequired }, async () => ({ ok: true }));
  }, "");
}

beforeEach(() => resetPrismaMock());

describe("child data (global guard)", () => {
  it("E1 a required, unverified parent can neither read nor change it, but can still confirm, leave and take back", async () => {
    // Mutant: drop the hook from server.ts, look at GETs only, or apply it to /v1/family/me.
    prismaMock.parent.findUnique.mockResolvedValue(requiredUnverified);
    const app = await guardedApp();
    for (const route of COVERED) {
      const res = await app.inject({ ...call(route), headers: authHeader(app) });
      expect(res.statusCode, route).toBe(403);
      expect(res.json()).toEqual({ error: "email_verification_required" });
    }
    for (const route of OPEN) expect((await app.inject({ ...call(route), headers: authHeader(app) })).statusCode, route).toBe(200);
    expect(read("../src/server.ts")).toMatch(/addHook\("preHandler", sessionGuardHook\);[\s\S]*addHook\("preHandler", emailVerificationGuard\);/);
  });

  it("E2 legacy accounts, verified accounts and device tokens go on as before", async () => {
    const app = await guardedApp();
    for (const row of [legacyUnverified, requiredVerified]) {
      prismaMock.parent.findUnique.mockResolvedValue(row);
      for (const route of COVERED) expect((await app.inject({ ...call(route), headers: authHeader(app) })).statusCode, route).toBe(200);
    }
    prismaMock.parent.findUnique.mockReset();
    expect((await app.inject({ method: "GET", url: "/v1/rules/c-1", headers: deviceHeader(app) })).statusCode).toBe(200);
    expect(prismaMock.parent.findUnique).not.toHaveBeenCalled();
    expect((await app.inject({ method: "GET", url: "/v1/devices" })).statusCode).toBe(200);
  });

  it("E3 the registered route decides, not the request's address, and a lookalike isn't covered", async () => {
    // Mutant: read `req.url`.
    prismaMock.parent.findUnique.mockResolvedValue(requiredUnverified);
    const answer = async (url: string, route: string | undefined) => {
      const reply = { code: vi.fn().mockReturnThis(), send: vi.fn().mockResolvedValue(undefined) };
      await emailVerificationGuard({ method: "GET", url, routeOptions: { url: route }, user: { role: "parent", sub: "parent-1" } } as never, reply as never);
      return reply.code.mock.calls[0]?.[0] ?? "open";
    };
    expect(await answer("/any/address", "/v1/alerts/:id")).toBe(403);
    expect(await answer("/v1/alerts/x-1", "/v1/family/me")).toBe("open");
    expect(await answer("/v1/alerts/x-1", undefined)).toBe("open");
    expect(needsConfirmedAddress("GET", "/v1/alertsfoo")).toBe(false);
    expect(needsConfirmedAddress("GET", undefined)).toBe(false);
    expect(needsConfirmedAddress("POST", "/v1/devices/pair/claims/:claimId/approve")).toBe(true);
  });
});

describe("route guards", () => {
  it("E4 billing and co-parent invites need verified mail on every account; pairing only on required ones", async () => {
    const app = await guardedApp();
    prismaMock.parent.findUnique.mockResolvedValue(legacyUnverified);
    expect((await app.inject({ method: "POST", url: "/gated/all", headers: authHeader(app) })).statusCode).toBe(403);
    expect((await app.inject({ method: "POST", url: "/gated/required", headers: authHeader(app) })).statusCode).toBe(200);
    prismaMock.parent.findUnique.mockResolvedValue(requiredUnverified);
    expect((await app.inject({ method: "POST", url: "/gated/required", headers: authHeader(app) })).statusCode).toBe(403);
    prismaMock.parent.findUnique.mockResolvedValue(requiredVerified);
    expect((await app.inject({ method: "POST", url: "/gated/all", headers: authHeader(app) })).statusCode).toBe(200);
    expect((await app.inject({ method: "POST", url: "/gated/required", headers: authHeader(app) })).statusCode).toBe(200);
  });

  it("E5 the guards sit on purchase, pairing-code creation and Allow; Deny and the phone claim are untouched", () => {
    // Mutant: drop a guard from a route, or put it on Deny / the unauthenticated claim.
    const billing = read("../src/routes/billing.ts");
    expect(billing).toContain('app.post("/google/verify", { preHandler: [requireParent, requireOwner, requireVerifiedEmail] }');
    expect(billing).toMatch(/app\.post\("\/google\/rtdn", async/);
    const devices = read("../src/routes/devices.ts");
    expect(devices).toContain('app.post("/pair", { preHandler: [requireParent, requirePermission("devices"), requireVerifiedEmailWhenRequired] }');
    expect(devices).toContain('action === "approve" ? [requireParent, requirePermission("devices"), requireVerifiedEmailWhenRequired] : [requireParent, requirePermission("devices")]');
    expect(devices).toContain('app.post("/pair/claim", { config: { rateLimit: PAIR_CLAIM_RATE_LIMIT } }');
    expect(devices).toContain('app.post("/register", { preHandler: [requireParent, requirePermission("devices")] }');
  });
});

describe("the names in the lists", () => {
  // A renamed route would leave its old name behind here: closed when it should stay open, or open when it should not.
  it("E10 each one is a route the server registers", async () => {
    const modules = { deviceRoutes, familyRoutes, meRoutes };
    const server = read("../src/server.ts");
    // Collected as registered: `hasRoute` treats `:id` and `:claimId` alike, the guard does not.
    const registered = new Set<string>();
    await Promise.all(
      Object.entries(modules).map(([name, routes]) => {
        const prefix = new RegExp(`app\\.register\\(${name}, \\{ prefix: "([^"]+)" \\}\\)`).exec(server)?.[1];
        expect(prefix, name).toBeDefined();
        return buildApp(async (app) => {
          app.addHook("onRoute", (route) => {
            for (const method of [route.method].flat()) registered.add(`${method} ${route.url}`);
          });
          await app.register(routes);
        }, prefix!);
      }),
    );
    for (const name of [...ALWAYS_OPEN, ...ALSO_COVERED]) {
      expect(registered).toContain(name);
    }
  });
});

describe("invitations", () => {
  it("E6 an unverified owner cannot invite a co-parent, but can still invite a guardian", async () => {
    prismaMock.parent.findUnique.mockResolvedValue(legacyUnverified);
    prismaMock.familyInvite.count.mockResolvedValue(0);
    prismaMock.familyInvite.create.mockResolvedValue({ id: "inv-1", status: "pending" });
    const app = await buildApp(inviteRoutes, "/v1/family");
    const co = await app.inject({ method: "POST", url: "/v1/family/invites", headers: authHeader(app), payload: { email: "co@example.com", role: "co-parent", permissions: [] } });
    expect(co.statusCode).toBe(403);
    expect(co.json()).toEqual({ error: "email_verification_required" });
    expect(prismaMock.familyInvite.create).not.toHaveBeenCalled();
    const guardian = await app.inject({ method: "POST", url: "/v1/family/invites", headers: authHeader(app), payload: { email: "g@example.com", role: "guardian", permissions: [] } });
    expect(guardian.statusCode).not.toBe(403);
    expect(prismaMock.familyInvite.create).toHaveBeenCalledTimes(1);
  });

  it.each(["guardian", "co-parent"])("E7 the id of a %s invitation is worth nothing to an unconfirmed address, and the invitation stays open", async (role) => {
    const redis = getRedis() as unknown as MockRedis;
    redis.get.mockImplementation(async (key: string) =>
      key === "invite:inv-1" ? JSON.stringify({ familyId: "fam-2", email: BASE.email, role, permissions: [] }) : null);
    redis.del.mockClear();
    prismaMock.familyInvite.findUnique.mockResolvedValue({ id: "inv-1", status: "pending" });
    const app = await buildApp(inviteRoutes, "/v1/family");
    for (const row of [requiredUnverified, legacyUnverified]) {
      prismaMock.parent.findUnique.mockResolvedValue(row);
      const res = await app.inject({ method: "POST", url: "/v1/family/invites/inv-1/accept", headers: authHeader(app) });
      expect(res.statusCode).toBe(403);
      expect(res.json()).toEqual({ error: "email_verification_required" });
    }
    expect(prismaMock.parent.update).not.toHaveBeenCalled();
    expect(prismaMock.familyInvite.update).not.toHaveBeenCalled();
    expect(prismaMock.mfaResetRequest.updateMany).not.toHaveBeenCalled();
    expect(redis.del).not.toHaveBeenCalled();
    redis.get.mockResolvedValue(null);
  });
});

describe("/v1/family/me bootstrap", () => {
  const family = (parent: Record<string, unknown>) => ({
    id: "fam-1", name: "F", region: "US", timezone: "UTC", timezoneSource: "default", storeAccountId: "acct",
    parents: [{ ...parent, passwordHash: "h", mfaRecoveryCodes: [] }],
    children: [{ id: "c-1", familyId: "fam-1", displayName: "Kid", devices: [], ruleSet: null, consents: [], geofences: [] }],
  });

  it("E8 a required, unverified caller gets the envelope with children and devices withheld", async () => {
    // Mutant: return the full envelope, or answer 403 (the app could not show its banner).
    prismaMock.parent.findUnique.mockResolvedValue(requiredUnverified);
    prismaMock.family.findUnique.mockResolvedValue(family(requiredUnverified));
    const app = await buildApp(familyRoutes, "/v1/family");
    const res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.children).toEqual([]);
    expect(body.devices).toEqual([]);
    expect(body.family.children).toEqual([]);
    expect(body.childDataWithheld).toBe(true);
    expect(body.parent).toMatchObject({ id: "parent-1", emailVerified: false, emailVerificationRequired: true });
    expect(JSON.stringify(body)).not.toContain("passwordHash");
    expect(JSON.stringify(body)).not.toContain("acct");
  });

  it("E9 a legacy unverified caller keeps the full envelope and sees the derived state", async () => {
    prismaMock.parent.findUnique.mockResolvedValue(legacyUnverified);
    prismaMock.family.findUnique.mockResolvedValue(family(legacyUnverified));
    const app = await buildApp(familyRoutes, "/v1/family");
    const res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().children).toHaveLength(1);
    expect(res.json().childDataWithheld).toBeUndefined();
    expect(res.json().parent).toMatchObject({ emailVerified: false, emailVerificationRequired: false });
    expect(res.json().parent).not.toHaveProperty("emailVerificationSent"); // #2251: only for who must confirm
  });
});
