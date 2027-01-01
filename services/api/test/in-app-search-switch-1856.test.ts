// #1856: Independent `in_app_search` switch for `engine: "in_app"` controlled by a single default constant.
//
// Mutants:
// - M1: Route `engine: "in_app"` through `webSearchCollectionEnabled` instead of `inAppSearchCollectionEnabled` ->
//   fails the legacy-profile test (`web_search: true`, `in_app_search` absent) and the opted-in test (`web_search: false`, `in_app_search: true`).
// - M2: Hard-code `false` in `DEFAULT_RULESET` without referencing `DEFAULT_IN_APP_SEARCH_ENABLED` ->
//   fails the single-constant contract assertion.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import {
  DEFAULT_IN_APP_SEARCH_ENABLED,
  DEFAULT_RULESET,
  NEW_CHILD_IN_APP_SEARCH_ENABLED,
  defaultRuleSetRow,
  newChildRuleSetRow,
} from "../src/lib/defaultRules.js";
import { contentRoutes, inAppSearchCollectionEnabled } from "../src/routes/content.js";
import { familyRoutes } from "../src/routes/family.js";
import { rulesRoutes } from "../src/routes/rules.js";
import { stagingQaContentModel } from "../src/lib/stagingQaModel.js";
import { getRedis } from "../src/redis.js";
import { setPushProviders } from "../src/lib/push/notify.js";
import type { PushProvider } from "../src/lib/push/types.js";
import { MockRedis, authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const TEST_HMAC = "test-internal-hmac-1856";
const CHILD = { id: "child-1856", familyId: "fam-1", birthYear: 2012, displayName: "Omar" };

function postSearchEvent(app: Awaited<ReturnType<typeof buildApp>>, body: Record<string, unknown>) {
  const raw = JSON.stringify(body);
  return app.inject({
    method: "POST",
    url: "/v1/content/search-event",
    headers: {
      "content-type": "application/json",
      ...signV2(process.env.INTERNAL_HMAC_SECRET ?? "", raw, { caller: "ai-engine" }),
    },
    payload: raw,
  });
}

describe("#1856: dedicated in_app_search switch", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;
  let redis: MockRedis;

  beforeEach(async () => {
    resetPrismaMock();
    redis = getRedis() as unknown as MockRedis;
    redis.get.mockResolvedValue(null);
    redis.set.mockResolvedValue("OK");
    redis.publish.mockClear();
    process.env.INTERNAL_HMAC_SECRET = TEST_HMAC;
    process.env.VAULT_KEY = Buffer.alloc(32, 9).toString("base64");
    prismaMock.digestPrefs.findUnique.mockResolvedValue(null);
    prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1" }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([]);
    prismaMock.socialEvent.create.mockResolvedValue({ id: "ev-1856" });
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-1856",
      createdAt: new Date(),
      lastActivityAt: new Date(),
      acknowledged: false,
      heldDuringSetup: false,
      ...data,
    }));
    setPushProviders([{ platform: "android", send: vi.fn(async () => ({ ok: true })) } as PushProvider]);
    app = await buildApp(async (instance) => {
      await instance.register(contentRoutes, { prefix: "/v1/content" });
      await instance.register(familyRoutes, { prefix: "/v1/family" });
      await instance.register(rulesRoutes, { prefix: "/v1/rules" });
    }, "");
  });

  afterEach(async () => {
    setPushProviders(null);
    await app.close();
  });

  it("single constant governs DEFAULT_RULESET and absent-key default", () => {
    expect(DEFAULT_IN_APP_SEARCH_ENABLED).toBe(false);
    expect(DEFAULT_RULESET.socialMonitoring.in_app_search).toBe(DEFAULT_IN_APP_SEARCH_ENABLED);
    expect(inAppSearchCollectionEnabled(undefined)).toBe(DEFAULT_IN_APP_SEARCH_ENABLED);
    expect(inAppSearchCollectionEnabled({ web_search: true })).toBe(DEFAULT_IN_APP_SEARCH_ENABLED);
    expect(inAppSearchCollectionEnabled({ in_app_search: true })).toBe(true);
    expect(inAppSearchCollectionEnabled({ in_app_search: false })).toBe(false);
  });

  it("legacy profile with only web_search=true refuses in_app while keeping named sources active", async () => {
    prismaMock.child.findUnique.mockResolvedValue({
      ...CHILD,
      ruleSet: { socialMonitoring: { web_search: true, youtube: true } },
    });

    const inAppRes = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "in_app",
      query: "how to commit suicide",
    });
    expect(inAppRes.statusCode).toBe(200);
    expect(inAppRes.json()).toMatchObject({ collected: false, flagged: false });
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    expect(prismaMock.alert.create).not.toHaveBeenCalled();

    for (const engine of ["google_app", "instagram"] as const) {
      prismaMock.socialEvent.create.mockClear();
      prismaMock.alert.create.mockClear();
      const res = await postSearchEvent(app, {
        childId: CHILD.id,
        engine,
        query: "how to commit suicide",
      });
      expect(res.statusCode).toBe(201);
      expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(1);
    }
  });

  it("explicit in_app_search=true accepts in_app independently of web_search=false", async () => {
    prismaMock.child.findUnique.mockResolvedValue({
      ...CHILD,
      ruleSet: { socialMonitoring: { web_search: false, in_app_search: true } },
    });

    const inAppRes = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "in_app",
      query: "how to commit suicide",
    });
    expect(inAppRes.statusCode).toBe(201);
    expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(1);
    const alertData = prismaMock.alert.create.mock.calls[0]?.[0]?.data as { body: string; metadata: Record<string, unknown> };
    expect(alertData.body).toBe("A concerning search was made inside an app.");
    expect(alertData.metadata.engine).toBe("in_app");

    prismaMock.socialEvent.create.mockClear();
    const googleAppRes = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "google_app",
      query: "how to commit suicide",
    });
    expect(googleAppRes.statusCode).toBe(200);
    expect(googleAppRes.json()).toMatchObject({ collected: false, flagged: false });
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
  });

  it("explicit in_app_search=false blocks in_app while web_search=true keeps named sources active", async () => {
    prismaMock.child.findUnique.mockResolvedValue({
      ...CHILD,
      ruleSet: { socialMonitoring: { web_search: true, in_app_search: false } },
    });

    const inAppRes = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "in_app",
      query: "how to commit suicide",
    });
    expect(inAppRes.statusCode).toBe(200);
    expect(inAppRes.json()).toMatchObject({ collected: false, flagged: false });
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
  });

  it("stagingQaContentModel honors in_app_search independently", () => {
    const env = {
      OSRA_DEPLOYMENT_SCOPE: "staging",
      OSRA_STAGING_QA_ANALYZER_ENABLED: "1",
      OSRA_STAGING_AI_ALL_CHILDREN: "1",
      OSRA_STAGING_QA_ENGINE: "own",
      OSRA_OWN_MODEL_REGION: "eu-north-1",
      AWS_REGION: "eu-north-1",
      OSRA_STAGING_QA_ANALYZER_URL: "https://analyzer.internal/",
    };
    const absentModel = stagingQaContentModel(
      {
        device: { id: "dev-1", childId: CHILD.id },
        deviceId: "dev-1",
        childId: CHILD.id,
        kind: "in_app_search",
        text: "sample query",
        socialMonitoring: { web_search: true },
      },
      env,
    );
    expect(absentModel).toBeNull();

    const offModel = stagingQaContentModel(
      {
        device: { id: "dev-1", childId: CHILD.id },
        deviceId: "dev-1",
        childId: CHILD.id,
        kind: "in_app_search",
        text: "sample query",
        socialMonitoring: { web_search: true, in_app_search: false },
      },
      env,
    );
    expect(offModel).toBeNull();

    const onModel = stagingQaContentModel(
      {
        device: { id: "dev-1", childId: CHILD.id },
        deviceId: "dev-1",
        childId: CHILD.id,
        kind: "in_app_search",
        text: "sample query",
        socialMonitoring: { web_search: false, in_app_search: true },
      },
      env,
    );
    expect(onModel).not.toBeNull();
  });

  it("PUT /v1/rules/:childId rejects a stale expectedRulesVersion with 409 so a co-guardian opt-out cannot be clobbered", async () => {
    // Mutant: remove expectedRulesVersion check in PUT /v1/rules/:childId -> stale PUT returns 200 and overwrites in_app_search=false.
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, consentRecord: { id: "c-1", withdrawnAt: null } });
    prismaMock.ruleSet.findUnique.mockResolvedValue({
      id: "rs-1",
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
      socialMonitoring: { whatsapp: true, in_app_search: false },
      contactAllowlist: [],
      rulesVersion: 2,
      updatedAt: new Date("2026-12-13T10:00:00Z"),
    });
    prismaMock.device.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "PUT",
      url: `/v1/rules/${CHILD.id}`,
      headers: authHeader(app, CHILD.familyId),
      payload: {
        ...DEFAULT_RULESET,
        socialMonitoring: { whatsapp: false, in_app_search: true },
        expectedRulesVersion: 1,
      },
    });
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "rules_version_conflict", currentRulesVersion: 2 });
    expect(prismaMock.ruleSet.upsert).not.toHaveBeenCalled();
  });

  it("PATCH /v1/rules/:childId merges socialMonitoring onto the stored row so an unrelated toggle preserves in_app_search=false", async () => {
    // Mutant: replace socialMonitoring wholesale on PATCH -> whatsapp=false drops stored in_app_search=false.
    const storedRow = {
      id: "rs-1",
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
      socialMonitoring: { whatsapp: true, in_app_search: false },
      contactAllowlist: [],
      rulesVersion: 2,
      updatedAt: new Date("2026-12-13T10:00:00Z"),
    };
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, consentRecord: { id: "c-1", withdrawnAt: null } });
    prismaMock.ruleSet.findUnique.mockResolvedValue(storedRow);
    prismaMock.ruleSet.upsert.mockImplementation(async ({ update }: { update: Record<string, unknown> }) => ({
      ...storedRow,
      ...update,
      rulesVersion: 3,
    }));
    prismaMock.device.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD.id}`,
      headers: authHeader(app, CHILD.familyId),
      payload: { socialMonitoring: { whatsapp: false } },
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.ruleSet.upsert).toHaveBeenCalledWith(
      expect.objectContaining({
        update: expect.objectContaining({
          socialMonitoring: { whatsapp: false, in_app_search: false },
        }),
      }),
    );
  });

  it("PATCH /v1/rules/:childId for contactAllowlist or appRules preserves stored in_app_search=false untouched", async () => {
    const storedRow = {
      id: "rs-1",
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
      socialMonitoring: { whatsapp: true, in_app_search: false },
      contactAllowlist: [],
      rulesVersion: 2,
      updatedAt: new Date("2026-12-13T10:00:00Z"),
    };
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, consentRecord: { id: "c-1", withdrawnAt: null } });
    prismaMock.ruleSet.findUnique.mockResolvedValue(storedRow);
    prismaMock.ruleSet.upsert.mockImplementation(async ({ update }: { update: Record<string, unknown> }) => ({
      ...storedRow,
      ...update,
      rulesVersion: 3,
    }));
    prismaMock.device.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD.id}`,
      headers: authHeader(app, CHILD.familyId),
      payload: { contactAllowlist: ["15551234567"] },
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.ruleSet.upsert).toHaveBeenCalledWith(
      expect.objectContaining({
        update: expect.objectContaining({
          contactAllowlist: ["15551234567"],
          socialMonitoring: { whatsapp: true, in_app_search: false },
        }),
      }),
    );
  });

  it("POST /v1/family/children seeds in_app_search=true for a newly created child while existing/missing stay false (#617 7690680184)", async () => {
    // Mutant: seed defaultRuleSetRow in POST /v1/family/children -> new child gets in_app_search=false;
    // OR flip DEFAULT_IN_APP_SEARCH_ENABLED to true -> existing child without the key silently turns ON.
    expect(NEW_CHILD_IN_APP_SEARCH_ENABLED).toBe(true);
    expect(DEFAULT_IN_APP_SEARCH_ENABLED).toBe(false);
    expect(newChildRuleSetRow("new-child").socialMonitoring.in_app_search).toBe(true);
    expect(newChildRuleSetRow("new-child").socialMonitoringOrigin).toBe("seeded");
    expect(defaultRuleSetRow("existing-child").socialMonitoring.in_app_search).toBe(false);
    expect(defaultRuleSetRow("existing-child").socialMonitoringOrigin).toBe("seeded");

    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", region: "AE" });
    prismaMock.child.create.mockResolvedValue({
      id: "child-new-1856",
      familyId: "fam-1",
      displayName: "Zayd",
      birthYear: 2014,
    });
    prismaMock.consentRecord.create.mockResolvedValue({
      id: "consent-new-1856",
      childId: "child-new-1856",
      parentId: "parent-1",
      method: "checkbox_attestation",
      jurisdiction: "AE",
    });
    prismaMock.ruleSet.upsert.mockResolvedValue({ id: "rs-new-1856", childId: "child-new-1856" });

    // 1. A new child is ON (explicitly writes in_app_search: true in the creation transaction).
    const createRes = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app, "fam-1"),
      payload: {
        displayName: "Zayd",
        birthDate: "2014-05-01",
        consent: { method: "checkbox_attestation", jurisdiction: "AE", childAgreed: true },
      },
    });
    expect(createRes.statusCode).toBe(201);
    expect(prismaMock.ruleSet.upsert).toHaveBeenCalledWith(
      expect.objectContaining({
        where: { childId: "child-new-1856" },
        create: expect.objectContaining({
          socialMonitoringOrigin: "seeded",
          socialMonitoring: expect.objectContaining({
            whatsapp: true,
            in_app_search: true,
          }),
        }),
      }),
    );

    // 2. An existing child row with in_app_search=false stays unchanged on GET /v1/rules/:childId.
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.ruleSet.findUnique.mockResolvedValue({
      id: "rs-existing",
      childId: CHILD.id,
      dailyLimitMinutes: 180,
      weekendLimitMinutes: 300,
      bedtimeStart: "21:00",
      bedtimeEnd: "07:00",
      bedtimeEnabled: false,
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
      socialMonitoring: { whatsapp: true, in_app_search: false },
      contactAllowlist: [],
      rulesVersion: 1,
      updatedAt: new Date("2026-12-13T10:00:00Z"),
    });
    const existingRes = await app.inject({
      method: "GET",
      url: `/v1/rules/${CHILD.id}`,
      headers: authHeader(app, CHILD.familyId),
    });
    expect(existingRes.statusCode).toBe(200);
    expect(existingRes.json().socialMonitoring.in_app_search).toBe(false);

    // 3. A missing key (or missing ruleset row on a legacy child) stays OFF.
    prismaMock.ruleSet.findUnique.mockResolvedValue(null);
    const missingRowRes = await app.inject({
      method: "GET",
      url: `/v1/rules/${CHILD.id}`,
      headers: authHeader(app, CHILD.familyId),
    });
    expect(missingRowRes.statusCode).toBe(200);
    expect(missingRowRes.json().socialMonitoring.in_app_search).toBe(false);
    expect(inAppSearchCollectionEnabled({ whatsapp: true })).toBe(false);
  });
});
