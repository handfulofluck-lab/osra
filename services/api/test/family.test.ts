import { beforeEach, describe, expect, it, vi } from "vitest";
import { familyRoutes } from "../src/routes/family.js";
import { CHILD_SCOPED_DELETE_ORDER } from "../src/lib/usageModel.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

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

const FAMILY = { id: "fam-1", region: "US" };
const CHILD_ID = "child-1";

describe("family routes", () => {
  beforeEach(() => {
    resetPrismaMock();
  });

  it("returns 428 when creating a child without an active consent record", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue(FAMILY);
    prismaMock.consentRecord.findFirst.mockResolvedValue(null);

    const res = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app),
      payload: { displayName: "Alex", birthDate: "2013-06-15" },
    });
    expect(res.statusCode).toBe(428);
    expect(res.json().error).toBe("parental_consent_required");
    expect(prismaMock.child.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("still returns 428 without inline consent even when the family has an active consent (strict gate)", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue(FAMILY);
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", jurisdiction: "US" });

    const res = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app),
      payload: { displayName: "Alex", birthDate: "2013-06-15" },
    });
    // Consent belongs to an existing child; it cannot be re-linked to a new one.
    expect(res.statusCode).toBe(428);
    expect(prismaMock.child.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("creates a child and consent atomically when consent is inline (201)", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue(FAMILY);
    prismaMock.child.create.mockResolvedValue({ id: "child-inline", displayName: "Sam" });
    prismaMock.consentRecord.create.mockResolvedValue({ id: "consent-inline", method: "sms_plus" });

    const res = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app),
      payload: { displayName: "Sam", birthDate: "2014-06-15", consent: { method: "sms_plus", jurisdiction: "US", childAgreed: true } },
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.consentRecord.create).toHaveBeenCalledWith(
      expect.objectContaining({ data: expect.objectContaining({ method: "sms_plus", jurisdiction: "US" }) }),
    );
    await app.close();
  });

  it("returns 428 when inline consent jurisdiction does not match the family region", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue(FAMILY);

    const res = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app),
      payload: { displayName: "Sam", birthDate: "2014-06-15", consent: { method: "sms_plus", jurisdiction: "EU", childAgreed: true } },
    });
    expect(res.statusCode).toBe(428);
    expect(res.json().error).toBe("consent_jurisdiction_mismatch");
    expect(prismaMock.child.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("#1305 F2: records checkbox_attestation when the parent ticks the guardian box (201)", async () => {
    // Mutant: drop `checkbox_attestation` from CONSENT_METHODS and this answers 400 instead of 201.
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue(FAMILY);
    prismaMock.child.create.mockResolvedValue({ id: "child-inline", displayName: "Sam" });
    prismaMock.consentRecord.create.mockResolvedValue({ id: "consent-inline", method: "checkbox_attestation" });

    const res = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app),
      payload: { displayName: "Sam", birthDate: "2014-06-15", consent: { method: "checkbox_attestation", jurisdiction: "US", childAgreed: true } },
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.consentRecord.create).toHaveBeenCalledWith(
      expect.objectContaining({ data: expect.objectContaining({ method: "checkbox_attestation", jurisdiction: "US" }) }),
    );
    await app.close();
  });

  // Legal pack Schedule 3.2 (#1374). Mutant: make `childAgreed` optional and the refusals answer 201.
  it("#1374: consent is refused unless the parent confirms the child agreed, and the time is recorded", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue(FAMILY);
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.child.create.mockResolvedValue({ id: "child-inline", displayName: "Sam" });
    prismaMock.consentRecord.create.mockResolvedValue({ id: "consent-1" });
    const send = (consent: object) => [
      { url: "/v1/family/children", payload: { displayName: "Sam", birthDate: "2014-06-15", consent } },
      { url: `/v1/family/children/${CHILD_ID}/consent`, payload: consent },
    ].map((request) => app.inject({ method: "POST", headers: authHeader(app), ...request }));

    for (const extra of [{}, { childAgreed: false }, { childAgreed: "true" }]) {
      for (const res of await Promise.all(send({ method: "checkbox_attestation", jurisdiction: "US", ...extra }))) {
        expect(res.statusCode, JSON.stringify(extra)).toBe(400);
      }
    }
    expect(prismaMock.child.create).not.toHaveBeenCalled();
    expect(prismaMock.consentRecord.create).not.toHaveBeenCalled();

    for (const res of await Promise.all(send({ method: "checkbox_attestation", jurisdiction: "US", childAgreed: true }))) {
      expect(res.statusCode).toBe(201);
    }
    expect(prismaMock.consentRecord.create).toHaveBeenCalledTimes(2);
    for (const [args] of prismaMock.consentRecord.create.mock.calls) {
      expect(args.data.childAgreementConfirmedAt).toBeInstanceOf(Date);
    }
    await app.close();
  });

  it("#1305 F2: the four older methods stay accepted for apps already in the field", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue(FAMILY);
    prismaMock.child.create.mockResolvedValue({ id: "child-inline", displayName: "Sam" });
    prismaMock.consentRecord.create.mockResolvedValue({ id: "consent-inline" });
    for (const method of ["sms_plus", "kba", "face_match", "credit_card"]) {
      const res = await app.inject({
        method: "POST",
        url: "/v1/family/children",
        headers: authHeader(app),
        payload: { displayName: "Sam", birthDate: "2014-06-15", consent: { method, jurisdiction: "US", childAgreed: true } },
      });
      expect(res.statusCode, method).toBe(201);
    }
    await app.close();
  });

  it("#1305 F2: an unknown inline method is still refused and creates no child (400)", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue(FAMILY);
    const res = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app),
      payload: { displayName: "Sam", birthDate: "2014-06-15", consent: { method: "checkbox", jurisdiction: "US", childAgreed: true } },
    });
    expect(res.statusCode).toBe(400);
    expect(prismaMock.child.create).not.toHaveBeenCalled();
    expect(prismaMock.consentRecord.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("#1305 F2: re-granting consent for an existing child accepts checkbox_attestation (201)", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.family.findUnique.mockResolvedValue(FAMILY);
    prismaMock.consentRecord.create.mockResolvedValue({ id: "consent-2", method: "checkbox_attestation", jurisdiction: "US" });

    const res = await app.inject({
      method: "POST",
      url: `/v1/family/children/${CHILD_ID}/consent`,
      headers: authHeader(app),
      payload: { method: "checkbox_attestation", jurisdiction: "US", childAgreed: true },
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.consentRecord.create).toHaveBeenCalledWith(
      expect.objectContaining({ data: expect.objectContaining({ method: "checkbox_attestation" }) }),
    );
    await app.close();
  });

  it("returns the /me envelope with family, parent, children and flat devices", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue({
      id: FAMILY.id,
      name: "Demo",
      region: "US",
      createdAt: new Date().toISOString(),
      parents: [{
        id: "parent-1",
        email: "demo@osratech.com",
        passwordHash: "argon2$secret",
        mfaSecret: "mfa",
        // ADR-0023: a joined batch must never reach a response, even though the relation is not
        // selected today (defence in depth against a future `include`).
        mfaRecoveryCodes: [{ id: "rc-1", codeHash: "a".repeat(64), usedAt: null }],
      }],
      children: [
        { id: CHILD_ID, displayName: "Alex", devices: [{ id: "dev-1" }], ruleSet: { id: "rs-1" }, consents: [], geofences: [] },
      ],
    });

    const res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.family.id).toBe(FAMILY.id);
    expect(body.parent.id).toBe("parent-1");
    expect(body.parent.passwordHash).toBeUndefined();
    expect(body.children).toHaveLength(1);
    expect(body.devices).toHaveLength(1);
    expect(JSON.stringify(body)).not.toContain("passwordHash");
    expect(JSON.stringify(body)).not.toContain("codeHash");
    expect(JSON.stringify(body)).not.toContain("mfaRecoveryCodes");
    await app.close();
  });

  it("carries each device's setup projection on /me, the read the parent app's device cards use (#601)", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    const reportedAt = new Date(Date.now() - 60_000);
    prismaMock.family.findUnique.mockResolvedValue({
      id: FAMILY.id,
      name: "Demo",
      region: "US",
      createdAt: new Date().toISOString(),
      parents: [],
      children: [
        {
          id: CHILD_ID,
          displayName: "Alex",
          ruleSet: null,
          consents: [],
          geofences: [],
          devices: [
            {
              id: "dev-1",
              childId: CHILD_ID,
              platform: "ios",
              model: "iPhone 15",
              osVersion: "18.1",
              status: "online",
              lastSeen: new Date(),
              capabilities: {
                client: { app: "child-ios", version: "0.1.0", build: 1, flavour: "full" },
                grants: { accessibility: "granted", overlay: "missing" },
                features: { lock_screen: "ready", app_blocking: "ready" },
              },
              capabilitiesReportedAt: reportedAt,
            },
            // Never reported: the projection still arrives, with `reportedAt: null` inside it.
            { id: "dev-2", childId: CHILD_ID, status: "offline", lastSeen: null, capabilities: null, capabilitiesReportedAt: null },
          ],
        },
      ],
    });

    const res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.devices[0].setup.reportedAt).toBe(reportedAt.toISOString());
    expect(body.devices[0].setup.features.lock_screen).toBe("ready");
    expect(body.devices[0].setup.missing).toContain("overlay");
    expect(body.devices[1].setup).toEqual({
      reportedAt: null,
      stale: true,
      features: {},
      missing: [],
      profiles: null,
      groups: null,
    });
    // Both copies of the device carry it: the nested child list and the flat list the app reads.
    expect(body.children[0].devices[0].setup).toEqual(body.devices[0].setup);
    await app.close();
  });

  it("returns a single child of the family (200) and 404 for an unknown id", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1", displayName: "Alex" });

    const res = await app.inject({
      method: "GET",
      url: `/v1/family/children/${CHILD_ID}`,
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    expect(res.json().displayName).toBe("Alex");

    prismaMock.child.findUnique.mockResolvedValue(null);
    const missing = await app.inject({
      method: "GET",
      url: `/v1/family/children/${CHILD_ID}`,
      headers: authHeader(app),
    });
    expect(missing.statusCode).toBe(404);
    await app.close();
  });

  it("returns 403 when accessing another family's child", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-2" });

    const res = await app.inject({
      method: "GET",
      url: `/v1/family/children/${CHILD_ID}`,
      headers: authHeader(app, "fam-1"),
    });
    expect(res.statusCode).toBe(403);
    await app.close();
  });

  /**
   * Issue #475: the child endpoint carries both halves of "the phone has this change", so the screens do
   * not have to make a second call they could forget.
   */
  it("issue #475: returns the rules version and the MINIMUM applied version across the child's devices", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue({ rulesVersion: 7 });
    // Two phones: one has the change, one does not — the warning is about the one that is behind.
    prismaMock.device.findMany.mockResolvedValue([{ appliedRulesVersion: 7 }, { appliedRulesVersion: 5 }]);

    const res = await app.inject({
      method: "GET",
      url: `/v1/family/children/${CHILD_ID}`,
      headers: authHeader(app, "fam-1"),
    });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({ rulesVersion: 7, appliedRulesVersion: 5 });

    // A device that has never reported yields null, which the app renders as nothing, not a warning.
    prismaMock.device.findMany.mockResolvedValue([{ appliedRulesVersion: null }]);
    const never = await app.inject({
      method: "GET",
      url: `/v1/family/children/${CHILD_ID}`,
      headers: authHeader(app, "fam-1"),
    });
    expect(never.json().appliedRulesVersion).toBeNull();
    await app.close();
  });

  /**
   * Issue #475: the pair also rides the overview, because the rule screens already load it — and the two
   * endpoints must answer the same numbers, so this row pins them against each other rather than each on
   * its own.
   */
  it("issue #475: /me and /children/:id answer the same rules and applied versions", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue({
      id: FAMILY.id,
      name: "Demo",
      region: "US",
      createdAt: new Date(),
      parents: [{ id: "parent-1", email: "demo@osratech.com", passwordHash: "x" }],
      children: [
        {
          id: CHILD_ID,
          displayName: "Alex",
          consents: [],
          geofences: [],
          ruleSet: { id: "rs-1", rulesVersion: 7 },
          // Two phones: one current, one behind — the minimum is what the warning is about.
          devices: [{ id: "dev-1", appliedRulesVersion: 7 }, { id: "dev-2", appliedRulesVersion: 5 }],
        },
      ],
    });
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: FAMILY.id });
    prismaMock.ruleSet.findUnique.mockResolvedValue({ rulesVersion: 7 });
    prismaMock.device.findMany.mockResolvedValue([{ appliedRulesVersion: 7 }, { appliedRulesVersion: 5 }]);

    const me = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    const child = await app.inject({
      method: "GET",
      url: `/v1/family/children/${CHILD_ID}`,
      headers: authHeader(app),
    });

    expect(me.statusCode).toBe(200);
    expect(child.statusCode).toBe(200);
    const meChild = me.json().children[0];
    expect(meChild.rulesVersion).toBe(7);
    expect(meChild.appliedRulesVersion).toBe(5);
    expect(meChild.rulesVersion).toBe(child.json().rulesVersion);
    expect(meChild.appliedRulesVersion).toBe(child.json().appliedRulesVersion);
    await app.close();
  });

  it("returns 401 when no JWT is provided", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    const res = await app.inject({ method: "GET", url: `/v1/family/children/${CHILD_ID}` });
    expect(res.statusCode).toBe(401);
    await app.close();
  });

  it("deletes a child with a full GDPR erasure cascade", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1", displayName: "Alex" });
    prismaMock.parent.findUnique.mockResolvedValue({
      id: "parent-1",
      familyId: "fam-1",
      email: "owner@example.com",
      displayName: "Owner",
      role: "owner",
      permissions: [],
      passwordHash: "hash",
      mfaEnabled: false,
      mfaSecret: null,
    });
    prismaMock.parent.findMany.mockResolvedValue([]);
    prismaMock.child.delete.mockResolvedValue({ id: CHILD_ID });
    prismaMock.device.findMany.mockResolvedValue([{ id: "dev-1" }, { id: "dev-2" }]);
    prismaMock.childInternetOperation.deleteMany.mockResolvedValue({ count: 1 });
    for (const m of ["deviceCommand", "locationPing", "alert", "activityEvent", "socialEvent", "installRequest", "webVisit", "appUsageDaily", "device", "ruleSet", "geofence", "consentRecord"] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 1 });
    }

    const res = await app.inject({
      method: "DELETE",
      url: `/v1/family/children/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { password: "CorrectPassword!" },
    });
    expect(res.statusCode).toBe(200);
    const cascade = { where: { childId: CHILD_ID } };
    expect(prismaMock.$queryRaw.mock.calls[0][0].join("")).toContain("FOR UPDATE");
    expect(prismaMock.$queryRaw.mock.invocationCallOrder[0]).toBeLessThan(
      prismaMock.childInternetOperation.deleteMany.mock.invocationCallOrder[0],
    );
    expect(prismaMock.childInternetOperation.deleteMany).toHaveBeenCalledWith(cascade);
    expect(prismaMock.device.deleteMany).toHaveBeenCalledWith(cascade);
    expect(prismaMock.ruleSet.deleteMany).toHaveBeenCalledWith(cascade);
    expect(prismaMock.locationPing.deleteMany).toHaveBeenCalledWith(cascade);
    expect(prismaMock.geofence.deleteMany).toHaveBeenCalledWith(cascade);
    expect(prismaMock.alert.deleteMany).toHaveBeenCalledWith(cascade);
    expect(prismaMock.consentRecord.deleteMany).toHaveBeenCalledWith(cascade);
    // Phase 2c (ADR-0013): the tables the old cascade left orphaned.
    expect(prismaMock.activityEvent.deleteMany).toHaveBeenCalledWith(cascade);
    expect(prismaMock.socialEvent.deleteMany).toHaveBeenCalledWith(cascade);
    expect(prismaMock.installRequest.deleteMany).toHaveBeenCalledWith(cascade);
    expect(prismaMock.webVisit.deleteMany).toHaveBeenCalledWith(cascade);
    expect(prismaMock.appUsageDaily.deleteMany).toHaveBeenCalledWith(cascade);
    expect(prismaMock.deviceCommand.deleteMany).toHaveBeenCalledWith({ where: { deviceId: { in: ["dev-1", "dev-2"] } } });
    // Roadmap 3.4: the installed-app inventory is child data, deleted explicitly before the device
    // rows so the erasure result can report how many rows were removed.
    expect(prismaMock.deviceApp.deleteMany).toHaveBeenCalledWith({ where: { deviceId: { in: ["dev-1", "dev-2"] } } });
    // Plan 2.7: who allowed or refused which phone is child data too.
    expect(prismaMock.pairingDecision.deleteMany).toHaveBeenCalledWith(cascade);
    expect(prismaMock.childBirthYearChange.deleteMany).toHaveBeenCalledWith(cascade);
    expect(prismaMock.child.delete).toHaveBeenCalledWith({ where: { id: CHILD_ID } });
    const txCalls = prismaMock.$transaction.mock.calls[0][0] as unknown[];
    expect(txCalls).toHaveLength(1 + CHILD_SCOPED_DELETE_ORDER.length);
    // Each deleted device's token is revoked like an unpair (#56), bounded by the token lifetime.
    const redis = getRedis() as unknown as MockRedis;
    for (const id of ["dev-1", "dev-2"]) {
      expect(redis.set).toHaveBeenCalledWith(`revoked:device:${id}`, expect.any(String), "EX", 315_576_000);
    }
    expect(res.json()).toMatchObject({
      erased: true,
      childId: CHILD_ID,
      deletedDevices: ["dev-1", "dev-2"],
      rows: { childInternetOperation: 1 },
    });
    await app.close();
  });

  it("returns 404 from /me when the family no longer exists", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue(null);

    const res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    expect(res.statusCode).toBe(404);
    expect(res.json().error).toBe("family_not_found");
    await app.close();
  });

  it("rejects /me without a token (401) and with a device token (403)", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    const unauthenticated = await app.inject({ method: "GET", url: "/v1/family/me" });
    expect(unauthenticated.statusCode).toBe(401);

    const device = await app.inject({ method: "GET", url: "/v1/family/me", headers: deviceHeader(app) });
    expect(device.statusCode).toBe(403);
    expect(device.json().error).toBe("parent_role_required");
    expect(prismaMock.family.findUnique).not.toHaveBeenCalled();
    await app.close();
  });

  it("rejects an invalid child body with 400", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    const missing = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app),
      payload: { birthDate: "2013-06-15" },
    });
    expect(missing.statusCode).toBe(400);

    // Two years on: next year's 1 January is already today in UTC+14 for the last hours of a year.
    const futureBirthYear = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app),
      payload: { displayName: "Alex", birthDate: `${new Date().getUTCFullYear() + 2}-01-01` },
    });
    expect(futureBirthYear.statusCode).toBe(400);

    const badConsentMethod = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app),
      payload: { displayName: "Alex", birthDate: "2013-06-15", consent: { method: "smoke_signals", jurisdiction: "US", childAgreed: true } },
    });
    expect(badConsentMethod.statusCode).toBe(400);
    expect(prismaMock.child.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("returns 404 when creating a child for a family that no longer exists", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue(null);

    const res = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app),
      payload: { displayName: "Alex", birthDate: "2013-06-15" },
    });
    expect(res.statusCode).toBe(404);
    expect(res.json().error).toBe("family_not_found");
    expect(prismaMock.child.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("updates a child's profile (200)", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.child.update.mockResolvedValue({ id: CHILD_ID, displayName: "Alexandra", avatarUrl: null });

    const res = await app.inject({
      method: "PATCH",
      url: `/v1/family/children/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { displayName: "Alexandra", avatarUrl: null },
    });
    expect(res.statusCode).toBe(200);
    expect(res.json().displayName).toBe("Alexandra");
    expect(prismaMock.child.update).toHaveBeenCalledWith({
      where: { id: CHILD_ID },
      data: { displayName: "Alexandra", avatarUrl: null },
    });
    await app.close();
  });

  // `lockDeviceWithOwner` relies on it: a child stays in the family it was created in. Mutant: add `familyId` to
  // `ChildPatchSchema`, or make it `.passthrough()`, and the update below carries the other family.
  it("an edit never moves a child to another family", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.child.update.mockResolvedValue({ id: CHILD_ID, displayName: "Alexandra" });
    const res = await app.inject({
      method: "PATCH",
      url: `/v1/family/children/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { displayName: "Alexandra", familyId: "fam-2" },
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.child.update).toHaveBeenCalledWith({ where: { id: CHILD_ID }, data: { displayName: "Alexandra" } });
    await app.close();
  });

  it("rejects a child name over 80 characters on create and on patch (roadmap 2.7)", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    const tooLong = "N".repeat(81);
    prismaMock.family.findUnique.mockResolvedValue(FAMILY);
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    // Mocked up front, so an unbounded create would answer 201 rather than trip over a missing mock.
    prismaMock.child.create.mockResolvedValue({ id: "child-new", displayName: tooLong });
    prismaMock.child.update.mockResolvedValue({ id: CHILD_ID, displayName: tooLong });

    const created = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app),
      payload: { displayName: tooLong, birthDate: "2014-06-15", consent: { method: "sms_plus", jurisdiction: "US", childAgreed: true } },
    });
    // Mutant: remove `.max(80)` from `ChildCreateSchema` -> 201 and the 81 characters are stored, in the
    // digest body of every later send.
    expect(created.statusCode).toBe(400);
    expect(prismaMock.child.create).not.toHaveBeenCalled();

    const patched = await app.inject({
      method: "PATCH",
      url: `/v1/family/children/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { displayName: tooLong },
    });
    // Mutant: remove `.max(80)` from `ChildPatchSchema` -> 200 and the long name replaces the short one.
    expect(patched.statusCode).toBe(400);
    expect(prismaMock.child.update).not.toHaveBeenCalled();

    // 80 is accepted on both paths.
    prismaMock.child.create.mockResolvedValue({ id: "child-80", displayName: "N".repeat(80) });
    const atLimit = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app),
      payload: { displayName: "N".repeat(80), birthDate: "2014-06-15", consent: { method: "sms_plus", jurisdiction: "US", childAgreed: true } },
    });
    expect(atLimit.statusCode).toBe(201);
    await app.close();
  });

  it("rejects a bad child patch body (400) and a missing child (404)", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });

    const emptyName = await app.inject({
      method: "PATCH",
      url: `/v1/family/children/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { displayName: "" },
    });
    expect(emptyName.statusCode).toBe(400);

    const badYear = await app.inject({
      method: "PATCH",
      url: `/v1/family/children/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { birthDate: "1899-12-31" },
    });
    expect(badYear.statusCode).toBe(400);
    expect(prismaMock.child.update).not.toHaveBeenCalled();

    prismaMock.child.findUnique.mockResolvedValue(null);
    const missing = await app.inject({
      method: "PATCH",
      url: `/v1/family/children/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { displayName: "Alex" },
    });
    expect(missing.statusCode).toBe(404);
    await app.close();
  });

  it("records a consent event for an existing child (201)", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.family.findUnique.mockResolvedValue(FAMILY);
    prismaMock.consentRecord.create.mockResolvedValue({ id: "consent-1", method: "kba", jurisdiction: "US" });

    const res = await app.inject({
      method: "POST",
      url: `/v1/family/children/${CHILD_ID}/consent`,
      headers: authHeader(app),
      payload: { method: "kba", jurisdiction: "US", thirdPartySharing: true, childAgreed: true },
    });
    expect(res.statusCode).toBe(201);
    expect(res.json().consent.id).toBe("consent-1");
    expect(prismaMock.consentRecord.create).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({
          childId: CHILD_ID,
          parentId: "parent-1",
          method: "kba",
          jurisdiction: "US",
          thirdPartySharing: true,
        }),
      }),
    );
    await app.close();
  });

  it("rejects an invalid consent body (400)", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });

    const res = await app.inject({
      method: "POST",
      url: `/v1/family/children/${CHILD_ID}/consent`,
      headers: authHeader(app),
      payload: { method: "pinky_swear", jurisdiction: "US", childAgreed: true },
    });
    expect(res.statusCode).toBe(400);
    expect(prismaMock.consentRecord.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("rejects consent whose jurisdiction does not match the family region (428)", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.family.findUnique.mockResolvedValue(FAMILY); // region US

    const res = await app.inject({
      method: "POST",
      url: `/v1/family/children/${CHILD_ID}/consent`,
      headers: authHeader(app),
      payload: { method: "kba", jurisdiction: "EU", childAgreed: true },
    });
    expect(res.statusCode).toBe(428);
    expect(res.json().error).toBe("consent_jurisdiction_mismatch");
    expect(prismaMock.consentRecord.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("GET /export downloads the family archive without credential material", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue({
      id: FAMILY.id,
      name: "Demo",
      region: "US",
      parents: [
        {
          id: "parent-1",
          email: "demo@osratech.com",
          passwordHash: "argon2$secret",
          mfaSecret: "JBSWY3DPEHPK3PXP",
          mfaEnabled: true,
          // ADR-0023: recovery-code hashes are credential material too — never in the archive.
          mfaRecoveryCodes: [{ id: "rc-1", codeHash: "b".repeat(64), usedAt: null }],
        },
      ],
      children: [
        { id: CHILD_ID, displayName: "Alex", devices: [], ruleSet: null, consents: [], geofences: [], alerts: [] },
      ],
    });

    const res = await app.inject({ method: "GET", url: "/v1/family/export", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.headers["content-disposition"]).toContain("attachment");
    expect(res.headers["content-disposition"]).toContain(`osra-export-${FAMILY.id}.json`);
    const body = res.json();
    expect(body.exportedAt).toBeTruthy();
    expect(body.family.children).toHaveLength(1);
    expect(body.family.parents).toHaveLength(1);
    expect(body.family.parents[0].email).toBe("demo@osratech.com");
    // Credential material must never leave the API — including in exports.
    const raw = JSON.stringify(body);
    expect(raw).not.toContain("passwordHash");
    expect(raw).not.toContain("mfaSecret");
    expect(raw).not.toContain("argon2$secret");
    expect(raw).not.toContain("JBSWY3DPEHPK3PXP");
    expect(raw).not.toContain("codeHash");
    expect(raw).not.toContain("mfaRecoveryCodes");
    await app.close();
  });

  it("GET /export returns 404 when the family is missing", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue(null);

    const res = await app.inject({ method: "GET", url: "/v1/family/export", headers: authHeader(app) });
    expect(res.statusCode).toBe(404);
    expect(res.json().error).toBe("family_not_found");
    await app.close();
  });

  it("issue #31: GET /me returns accumulated daily screenTimeTodayMinutes from Redis", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue({
      id: FAMILY.id,
      name: "Demo",
      region: "US",
      parents: [{ id: "parent-1", email: "demo@osratech.com" }],
      children: [{ id: CHILD_ID, displayName: "Alex", devices: [], consents: [] }],
    });

    const today = new Date().toISOString().slice(0, 10);
    const redis = MockRedis.instances[MockRedis.instances.length - 1];
    redis.get.mockImplementation(async (key: string) => {
      if (key === `usage:child:${CHILD_ID}:${today}`) return "45";
      return null;
    });

    const res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.children[0].screenTimeTodayMinutes).toBe(45);
    await app.close();
  });

  it("#1837: GET /me strips internal usageLocalStartDay and usageCutoverAt from both child collections", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue({
      id: FAMILY.id,
      name: "Demo",
      region: "US",
      timezone: "America/Los_Angeles",
      timezoneSource: "parent",
      parents: [{ id: "parent-1", email: "demo@osratech.com" }],
      children: [
        {
          id: CHILD_ID,
          displayName: "Alex",
          usageLocalStartDay: new Date("2026-12-13T00:00:00.000Z"),
          usageCutoverAt: new Date("2026-12-13T08:00:00.000Z"),
          devices: [],
          consents: [],
        },
      ],
    });
    prismaMock.appUsageLocalDaily.findMany.mockResolvedValue([]);

    // Mutant: omitting usageCutoverAt from the destructuring in GET /v1/family/me leaks it in both collections.
    const res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect("usageLocalStartDay" in body.children[0]).toBe(false);
    expect("usageCutoverAt" in body.children[0]).toBe(false);
    expect("usageLocalStartDay" in body.family.children[0]).toBe(false);
    expect("usageCutoverAt" in body.family.children[0]).toBe(false);
    await app.close();
  });
});



describe("GET /v1/family/entitlement (ADR-0041 D1)", () => {
  beforeEach(() => resetPrismaMock());

  // Counted from today: a fixed date here ended the plan, and the test, on 1 January 2027.
  const until = new Date(Date.now() + 30 * 24 * 60 * 60 * 1000);
  const purchase = {
    familyId: "fam-1", source: "google_play", productId: "family.monthly", storeRefHash: "a".repeat(64),
    status: "active", expiresAt: until, autoRenews: true,
    lastVerifiedAt: new Date("2026-11-15T00:00:00.000Z"), cause: "verify",
  };

  it("gives an owner the exact eligible response and their stable random account id", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.familyPurchase.findMany.mockResolvedValue([purchase]);
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", storeAccountId: "b".repeat(32) });
    const res = await app.inject({ method: "GET", url: "/v1/family/entitlement", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({
      plan: "family", status: "active", auto_renews: true, until: until.toISOString(), source: "google_play", manage_on: "google_play",
      service: "running", pauses_at: null, resumed_at: null, store_account_id: "b".repeat(32),
    });
    await app.close();
  });

  it("gives a guardian the plan fields and never the store account id", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.parent.findUnique.mockResolvedValue({
      id: "parent-1", familyId: "fam-1", role: "guardian", permissions: [], email: "guardian@example.com",
    });
    prismaMock.familyPurchase.findMany.mockResolvedValue([]);
    const res = await app.inject({ method: "GET", url: "/v1/family/entitlement", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ plan: null, status: "none", until: null, auto_renews: false, source: null, manage_on: null, service: "running", pauses_at: null, resumed_at: null });
    expect(prismaMock.family.updateMany).not.toHaveBeenCalled();
    await app.close();
  });

  it("does not expose the purchase-account id through the broad family envelope", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.parent.findUnique.mockResolvedValue({
      id: "parent-1", familyId: "fam-1", role: "guardian", permissions: [], email: "guardian@example.com",
    });
    prismaMock.family.findUnique.mockResolvedValue({
      id: "fam-1", name: "Demo", region: "US", timezone: "UTC", timezoneSource: "default",
      storeAccountId: "b".repeat(32), parents: [], children: [],
    });
    const res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.body).not.toContain("storeAccountId");
    expect(res.body).not.toContain("b".repeat(32));
    await app.close();
  });
});
