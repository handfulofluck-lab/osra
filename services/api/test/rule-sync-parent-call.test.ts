import { beforeEach, describe, expect, it, vi } from "vitest";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

import { filterAgentRules } from "../src/lib/ruleSync.js";
import { PREMIUM_FEATURES } from "../src/lib/planGate.js";
import { rulesRoutes } from "../src/routes/rules.js";

const CHILD_ID = "child-1";
const VERIFIED_AT = new Date("2026-01-01T00:00:00.000Z");
const CREATED_AT = new Date("2026-01-02T00:00:00.000Z");

function parentRow(overrides: Record<string, unknown> = {}) {
  return {
    id: "parent-default",
    displayName: "Parent",
    role: "co-parent",
    phoneNumber: "+12025550100",
    phoneVerifiedAt: VERIFIED_AT,
    createdAt: CREATED_AT,
    ...overrides,
  };
}

function mockFamily(parents: Array<Record<string, unknown>>) {
  prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
  prismaMock.parent.findMany.mockResolvedValue(parents);
}

beforeEach(() => resetPrismaMock());

describe("parentCall agent projection", () => {
  it("adds an empty contacts list when the family has no parents", async () => {
    mockFamily([]);
    const stored = { childId: CHILD_ID, appRules: [] };

    const projected = await filterAgentRules(CHILD_ID, stored);

    expect(projected).toEqual({
      childId: CHILD_ID, appRules: [], parentCall: { contacts: [] }, adultNames: [], suggestiveSiteAlerts: false, incomingPreviewsEnabled: false, incomingPreviewsVersion: 0,
        service: "running", serviceVersion: 0,
    });
    expect(stored).toEqual({ childId: CHILD_ID, appRules: [] });
  });

  it("projects one normalized contact and excludes unverified, malformed, and guardian phones", async () => {
    mockFamily([
      parentRow({ id: "unverified", displayName: "Unverified", phoneNumber: "+12025550101", phoneVerifiedAt: null }),
      parentRow({ id: "malformed", displayName: "Malformed", phoneNumber: "202-555-0102", role: "owner" }),
      parentRow({ id: "guardian", displayName: "Guardian", phoneNumber: "+12025550103", role: "guardian" }),
      parentRow({ id: "verified", displayName: "Verified Co-parent", phoneNumber: "+1 (202) 555-0104" }),
    ]);

    const projected = await filterAgentRules(CHILD_ID, { childId: CHILD_ID });

    expect(projected.parentCall).toEqual({
      contacts: [{ displayName: "Verified Co-parent", phoneE164: "+12025550104" }],
    });
  });

  it("puts the owner first, orders co-parents by createdAt and id, and caps two after filtering", async () => {
    mockFamily([
      parentRow({ id: "co-b", displayName: "Co B", phoneNumber: "+12025550112" }),
      parentRow({ id: "owner", displayName: "Owner", phoneNumber: "+12025550110", role: "owner", createdAt: new Date("2026-02-01T00:00:00.000Z") }),
      parentRow({ id: "co-0", displayName: "Later", phoneNumber: "+12025550113", createdAt: new Date("2026-01-03T00:00:00.000Z") }),
      parentRow({ id: "co-a", displayName: "Co A", phoneNumber: "+12025550111" }),
      parentRow({ id: "invalid-first", displayName: "Invalid First", phoneNumber: "not-a-phone", createdAt: new Date("2025-01-01T00:00:00.000Z") }),
    ]);

    const projected = await filterAgentRules(CHILD_ID, { childId: CHILD_ID });

    expect(projected.parentCall).toEqual({
      contacts: [
        { displayName: "Owner", phoneE164: "+12025550110" },
        { displayName: "Co A", phoneE164: "+12025550111" },
      ],
    });
  });

  it("keeps parentCall while premium fields are filtered without mutating the input", async () => {
    PREMIUM_FEATURES.socialMonitoring = true;
    try {
      mockFamily([parentRow({ role: "owner", displayName: "Owner", phoneNumber: "+12025550120" })]);
      prismaMock.familyPurchase.findMany.mockResolvedValue([]);
      const stored = { childId: CHILD_ID, socialMonitoring: { whatsapp: true }, appRules: [{ packageId: "keep" }] };

      const projected = await filterAgentRules(CHILD_ID, stored);

      expect(projected.socialMonitoring).toBeUndefined();
      expect(projected.appRules).toEqual([{ packageId: "keep" }]);
      expect(projected.parentCall).toEqual({ contacts: [{ displayName: "Owner", phoneE164: "+12025550120" }] });
      expect(stored).toEqual({ childId: CHILD_ID, socialMonitoring: { whatsapp: true }, appRules: [{ packageId: "keep" }] });
    } finally {
      delete PREMIUM_FEATURES.socialMonitoring;
    }
  });

  it("keeps parentCall and premium fields on the enforcing-plan early return", async () => {
    PREMIUM_FEATURES.socialMonitoring = true;
    try {
      mockFamily([parentRow({ role: "owner", displayName: "Owner", phoneNumber: "+12025550121" })]);
      prismaMock.familyPurchase.findMany.mockResolvedValue([{
        status: "active",
        source: "grant",
        expiresAt: new Date("2099-01-01T00:00:00.000Z"),
        lastVerifiedAt: VERIFIED_AT,
      }]);

      const projected = await filterAgentRules(CHILD_ID, { childId: CHILD_ID, socialMonitoring: { whatsapp: true } });

      expect(projected.socialMonitoring).toEqual({ whatsapp: true });
      expect(projected.parentCall).toEqual({ contacts: [{ displayName: "Owner", phoneE164: "+12025550121" }] });
    } finally {
      delete PREMIUM_FEATURES.socialMonitoring;
    }
  });
});

describe("parentCall rules route boundary", () => {
  it("adds parentCall to a device default-rules GET but not parent or guardian GETs", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    try {
      mockFamily([parentRow({ role: "owner", displayName: "Owner", phoneNumber: "+12025550130" })]);
      prismaMock.ruleSet.findUnique.mockResolvedValue(null);

      const device = await app.inject({ method: "GET", url: `/v1/rules/${CHILD_ID}`, headers: deviceHeader(app) });
      expect(device.statusCode).toBe(200);
      expect(device.json().parentCall).toEqual({ contacts: [{ displayName: "Owner", phoneE164: "+12025550130" }] });
      expect(device.json().screenTime.dailyLimitMinutes).toBe(180);

      const parent = await app.inject({ method: "GET", url: `/v1/rules/${CHILD_ID}`, headers: authHeader(app) });
      expect(parent.statusCode).toBe(200);
      expect(parent.json()).not.toHaveProperty("parentCall");

      prismaMock.parent.findUnique.mockResolvedValue({
        id: "guardian-1", familyId: "fam-1", role: "guardian", permissions: [], sessionVersion: 0,
      });
      const guardian = await app.inject({
        method: "GET",
        url: `/v1/rules/${CHILD_ID}`,
        headers: authHeader(app, "fam-1", "guardian-1"),
      });
      expect(guardian.statusCode).toBe(200);
      expect(guardian.json()).not.toHaveProperty("parentCall");
    } finally {
      await app.close();
    }
  });
});
