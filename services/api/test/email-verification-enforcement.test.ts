import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  CHILD_DATA_READ_PREFIXES,
  emailVerificationReadGuard,
  isChildDataRead,
  requireVerifiedEmail,
  requireVerifiedEmailWhenRequired,
} from "../src/middleware/requireVerifiedEmail.js";
import { familyRoutes } from "../src/routes/family.js";
import { inviteRoutes } from "../src/routes/invites.js";
import { authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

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

/** An app whose routes stand in for real ones, behind the global guard exactly as server.ts orders it. */
async function guardedApp() {
  return buildApp(async (app) => {
    app.addHook("preHandler", async (req) => {
      await req.jwtVerify().catch(() => undefined);
    });
    app.addHook("preHandler", emailVerificationReadGuard);
    for (const url of ["/v1/alerts/a-1", "/v1/devices", "/v1/family/children/c-1", "/v1/family/me", "/v1/family/invites", "/v1/rules/c-1"]) {
      app.get(url, async () => ({ ok: true }));
    }
    app.post("/v1/alerts/a-1/ack", async () => ({ ok: true }));
    app.post("/gated/all", { preHandler: requireVerifiedEmail }, async () => ({ ok: true }));
    app.post("/gated/required", { preHandler: requireVerifiedEmailWhenRequired }, async () => ({ ok: true }));
  }, "");
}

beforeEach(() => resetPrismaMock());

describe("child-data reads (global guard)", () => {
  it("E1 a required, unverified parent gets 403 on child-data GETs only", async () => {
    // Mutant: drop the hook from server.ts, or apply it to POSTs or to /v1/family/me.
    prismaMock.parent.findUnique.mockResolvedValue(requiredUnverified);
    const app = await guardedApp();
    for (const url of ["/v1/alerts/a-1", "/v1/devices", "/v1/family/children/c-1", "/v1/rules/c-1"]) {
      const res = await app.inject({ method: "GET", url, headers: authHeader(app) });
      expect(res.statusCode, url).toBe(403);
      expect(res.json()).toEqual({ error: "email_verification_required" });
    }
    for (const url of ["/v1/family/me", "/v1/family/invites"]) {
      expect((await app.inject({ method: "GET", url, headers: authHeader(app) })).statusCode, url).toBe(200);
    }
    expect((await app.inject({ method: "POST", url: "/v1/alerts/a-1/ack", headers: authHeader(app) })).statusCode).toBe(200);
    expect(read("../src/server.ts")).toMatch(/addHook\("preHandler", sessionGuardHook\);[\s\S]*addHook\("preHandler", emailVerificationReadGuard\);/);
  });

  it("E2 legacy accounts, verified accounts and device tokens read as before", async () => {
    const app = await guardedApp();
    for (const row of [legacyUnverified, requiredVerified]) {
      prismaMock.parent.findUnique.mockResolvedValue(row);
      expect((await app.inject({ method: "GET", url: "/v1/alerts/a-1", headers: authHeader(app) })).statusCode).toBe(200);
    }
    prismaMock.parent.findUnique.mockReset();
    expect((await app.inject({ method: "GET", url: "/v1/rules/c-1", headers: deviceHeader(app) })).statusCode).toBe(200);
    expect(prismaMock.parent.findUnique).not.toHaveBeenCalled();
    expect((await app.inject({ method: "GET", url: "/v1/devices" })).statusCode).toBe(200);
  });

  it("E3 the prefix match is exact: a lookalike path is not child data", () => {
    expect(isChildDataRead("GET", "/v1/alerts?since=1")).toBe(true);
    expect(isChildDataRead("GET", "/v1/alertsfoo")).toBe(false);
    expect(isChildDataRead("POST", "/v1/alerts")).toBe(false);
    expect(CHILD_DATA_READ_PREFIXES).not.toContain("/v1/family/me");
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

describe("co-parent invitations", () => {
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

  it("E7 acceptance is checked in the shared acceptInvite path both entry points call", () => {
    const invites = read("../src/routes/invites.ts");
    const accept = invites.slice(invites.indexOf("export async function acceptInvite"), invites.indexOf("export async function inviteRoutes"));
    expect(accept).toContain('if (token.role === "co-parent")');
    expect(accept).toContain('error: "email_verification_required"');
    expect(accept.indexOf("email_verification_required")).toBeLessThan(accept.indexOf("prisma.parent.update"));
    expect(read("../src/routes/linkPages.ts")).toContain('result.error === "email_verification_required"');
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
