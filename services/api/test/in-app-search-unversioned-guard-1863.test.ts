// #1863 / osra-security#157 (lead decision 7682011421): only a revision-checked write changes `in_app_search`.
//
// Mutants:
// - M1: in PUT /v1/rules/:childId, use parsed.data instead of the withStoredInAppSearch input for unversioned
//   writes -> an old Parent build's full PUT carrying in_app_search=true turns it on over a stored false or creates
//   it over an absent key (the first two tests fail).
// - M4: apply the guard when no ruleset row exists -> the first explicit opt-in on a child with no row is dropped
//   while the Parent says Saved (Codex, osra-security#157 7684428576); the no-row tests fail.
// - M2: in PATCH /v1/rules/:childId, drop withStoredInAppSearch from the socialMonitoring merge -> a PATCH
//   carrying in_app_search=true turns it on (the PATCH tests fail).
// - M3: withStoredInAppSearch keeps the request's value instead of the stored one -> the helper tests fail.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { DEFAULT_RULESET } from "../src/lib/defaultRules.js";
import { rulesRoutes, withStoredInAppSearch } from "../src/routes/rules.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const CHILD = { id: "child-1863", familyId: "fam-1", birthYear: 2012, displayName: "Omar" };

function storedRow(socialMonitoring: Record<string, boolean>) {
  return {
    id: "rs-1863",
    childId: CHILD.id,
    dailyLimitMinutes: 120,
    weekendLimitMinutes: 180,
    bedtimeStart: "21:00",
    bedtimeEnd: "07:00",
    bedtimeEnabled: true,
    schoolHoursStart: "08:00",
    schoolHoursEnd: "15:00",
    schoolHoursEnabled: false,
    schoolDays: [1, 2, 3, 4, 5],
    blockedCategories: [],
    allowedDomains: [],
    blockedDomains: [],
    safeSearchEnforced: true,
    youtubeRestrictedMode: "strict",
    appRules: [],
    routines: [],
    appGroupRules: [],
    alwaysAllowedApps: [],
    bonusMinutesToday: 0,
    socialMonitoring,
    contactAllowlist: [],
    rulesVersion: 2,
    updatedAt: new Date("2026-12-14T00:00:00Z"),
  };
}

/** The socialMonitoring map the route wrote, from the update (existing row) or create (new row) branch. */
function writtenSocial(branch: "update" | "create"): Record<string, boolean> {
  const call = prismaMock.ruleSet.upsert.mock.calls.at(-1)?.[0] as Record<string, Record<string, unknown>>;
  return call[branch].socialMonitoring as Record<string, boolean>;
}

describe("#1863: unversioned writes keep the stored in_app_search", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;

  beforeEach(async () => {
    resetPrismaMock();
    const redis = getRedis() as unknown as MockRedis;
    redis.get.mockResolvedValue(null);
    redis.set.mockResolvedValue("OK");
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, consentRecord: { id: "c-1", withdrawnAt: null } });
    prismaMock.device.findMany.mockResolvedValue([]);
    prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1" }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([]);
    app = await buildApp(async (instance) => {
      await instance.register(rulesRoutes, { prefix: "/v1/rules" });
    }, "");
  });

  afterEach(async () => {
    await app.close();
  });

  function useStored(socialMonitoring: Record<string, boolean> | null) {
    const row = socialMonitoring ? storedRow(socialMonitoring) : null;
    prismaMock.ruleSet.findUnique.mockResolvedValue(row);
    prismaMock.ruleSet.upsert.mockImplementation(
      async ({ update, create }: { update: Record<string, unknown>; create: Record<string, unknown> }) => ({
        ...(row ?? storedRow({})),
        ...(row ? update : create),
        rulesVersion: row ? 3 : 1,
      }),
    );
  }

  function put(socialMonitoring: Record<string, boolean>, expectedRulesVersion?: number) {
    return app.inject({
      method: "PUT",
      url: `/v1/rules/${CHILD.id}`,
      headers: authHeader(app, CHILD.familyId),
      payload: {
        ...DEFAULT_RULESET,
        socialMonitoring,
        ...(expectedRulesVersion !== undefined ? { expectedRulesVersion } : {}),
      },
    });
  }

  it("an unversioned PUT carrying in_app_search=true over a stored false leaves it off; other keys still change", async () => {
    useStored({ whatsapp: true, in_app_search: false });
    const res = await put({ whatsapp: false, in_app_search: true });
    expect(res.statusCode).toBe(200);
    expect(writtenSocial("update")).toEqual({ whatsapp: false, in_app_search: false });
  });

  it("an unversioned PUT carrying in_app_search=true over an absent key does not create it", async () => {
    useStored({ whatsapp: true });
    const res = await put({ whatsapp: true, in_app_search: true });
    expect(res.statusCode).toBe(200);
    expect(writtenSocial("update")).toEqual({ whatsapp: true });
  });

  it("with no ruleset row yet, the first save (which has no revision to send) creates in_app_search as sent", async () => {
    useStored(null);
    const on = await put({ whatsapp: true, in_app_search: true });
    expect(on.statusCode).toBe(200);
    expect(writtenSocial("create")).toEqual({ whatsapp: true, in_app_search: true });

    useStored(null);
    const patched = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD.id}`,
      headers: authHeader(app, CHILD.familyId),
      payload: { socialMonitoring: { in_app_search: true } },
    });
    expect(patched.statusCode).toBe(200);
    expect(writtenSocial("create")).toEqual({ in_app_search: true });
  });

  it("an unversioned PUT omitting in_app_search (an old Parent build) keeps a stored true", async () => {
    useStored({ whatsapp: true, in_app_search: true });
    const res = await put({ whatsapp: true });
    expect(res.statusCode).toBe(200);
    expect(writtenSocial("update")).toEqual({ whatsapp: true, in_app_search: true });
  });

  it("a revision-checked PUT does change in_app_search, both ways", async () => {
    useStored({ whatsapp: true, in_app_search: false });
    const on = await put({ whatsapp: true, in_app_search: true }, 2);
    expect(on.statusCode).toBe(200);
    expect(writtenSocial("update")).toEqual({ whatsapp: true, in_app_search: true });

    useStored({ whatsapp: true, in_app_search: true });
    const off = await put({ whatsapp: true, in_app_search: false }, 2);
    expect(off.statusCode).toBe(200);
    expect(writtenSocial("update")).toEqual({ whatsapp: true, in_app_search: false });
  });

  it("a section PATCH carrying in_app_search=true keeps the stored false, and does not create an absent key", async () => {
    useStored({ whatsapp: true, in_app_search: false });
    const res = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD.id}`,
      headers: authHeader(app, CHILD.familyId),
      payload: { socialMonitoring: { whatsapp: false, in_app_search: true } },
    });
    expect(res.statusCode).toBe(200);
    expect(writtenSocial("update")).toEqual({ whatsapp: false, in_app_search: false });

    useStored({ whatsapp: true });
    const absent = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD.id}`,
      headers: authHeader(app, CHILD.familyId),
      payload: { socialMonitoring: { in_app_search: true } },
    });
    expect(absent.statusCode).toBe(200);
    expect(writtenSocial("update")).toEqual({ whatsapp: true });
  });

  it("withStoredInAppSearch takes only the stored value, and leaves every other key as sent", () => {
    expect(withStoredInAppSearch({ a: true, in_app_search: true }, { in_app_search: false })).toEqual({
      a: true,
      in_app_search: false,
    });
    expect(withStoredInAppSearch({ in_app_search: false }, { in_app_search: true })).toEqual({ in_app_search: true });
    expect(withStoredInAppSearch({ a: false, in_app_search: true }, { a: true })).toEqual({ a: false });
    expect(withStoredInAppSearch({ in_app_search: true }, {})).toEqual({});
  });
});
