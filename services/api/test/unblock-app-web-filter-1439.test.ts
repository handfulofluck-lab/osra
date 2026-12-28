import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { blockedHistoryDomainFilter, isAutoBlockedAppDomainHidden } from "../src/lib/appDomains.js";
import { reportsRoutes } from "../src/routes/reports.js";
import { rulesRoutes } from "../src/routes/rules.js";
import { setDeviceWakeSender } from "../src/lib/push/notify.js";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const CHILD_ID = "child-1439";
const FAM_ID = "fam-1439";
const PARENT_ID = "parent-1439";
const DEVICE_ID = "dev-1439";

const BASE_RULESET = {
  id: "rs-1439",
  childId: CHILD_ID,
  dailyLimitMinutes: 180,
  weekendLimitMinutes: 300,
  bedtimeStart: "21:00",
  bedtimeEnd: "07:00",
  schoolHoursStart: "08:00",
  schoolHoursEnd: "15:00",
  schoolDays: [1, 2, 3, 4, 5],
  blockedCategories: ["adult"],
  allowedDomains: [],
  blockedDomains: ["manual-block.example"],
  safeSearchEnforced: true,
  youtubeRestrictedMode: "strict",
  appRules: [{ packageId: "org.telegram.messenger", appName: "Telegram", action: "block" }],
  routines: [],
  appGroupRules: [],
  alwaysAllowedApps: [],
  bonusMinutesToday: 0,
  socialMonitoring: {},
  contactAllowlist: [],
  rulesVersion: 4,
  updatedAt: new Date("2026-12-03T00:00:00Z"),
};

describe("#1439 unblock app web-filter sync and parent blocked-list parity", () => {
  const wakeSpy = vi.fn(async () => ({ delivered: 1, clearedToken: false, skipped: null }));

  beforeEach(() => {
    resetPrismaMock();
    wakeSpy.mockClear();
    setDeviceWakeSender(wakeSpy);
    process.env.SITE_NAMES_ENABLED = "true";
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: FAM_ID, displayName: "Zaid" });
    prismaMock.family.findUnique.mockResolvedValue({ id: FAM_ID, region: "AE" });
    prismaMock.parent.findUnique.mockResolvedValue({ id: PARENT_ID, familyId: FAM_ID, role: "owner", displayName: "Karim", permissions: [] });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "consent-1",
      childId: CHILD_ID,
      parentId: PARENT_ID,
      method: "sms_plus",
      jurisdiction: "AE",
      grantedAt: new Date("2026-12-01T00:00:00Z"),
      expiresAt: null,
      revokedAt: null,
      thirdPartySharing: false,
    });
  });

  afterEach(() => {
    setDeviceWakeSender(null);
    vi.unstubAllEnvs();
  });

  it("removes an unblocked app's auto-added domains from /v1/reports/summary, /v1/reports/insights, and /v1/reports/web?blocked=true while keeping manually blocked domains", async () => {
    // Mutant: omitting app-domain filtering in activitySummary/insightsV2/webHistory leaves telegram.org & t.me in the API response after Telegram is unblocked.
    const now = new Date();
    const blockedUrlEvents = [
      { id: "ae-1", childId: CHILD_ID, type: "url", ts: now, payload: { url: "telegram.org", domain: "telegram.org", blocked: true } },
      { id: "ae-2", childId: CHILD_ID, type: "url", ts: now, payload: { url: "web.telegram.org", domain: "web.telegram.org", blocked: true } },
      { id: "ae-3", childId: CHILD_ID, type: "url", ts: now, payload: { url: "t.me", domain: "t.me", blocked: true } },
      { id: "ae-4", childId: CHILD_ID, type: "url", ts: now, payload: { url: "manual-block.example", domain: "manual-block.example", blocked: true } },
    ];
    const blockedWebVisits = [
      { id: "wv-1", childId: CHILD_ID, ts: now, domain: "telegram.org", url: "telegram.org", blocked: true, category: "" },
      { id: "wv-2", childId: CHILD_ID, ts: now, domain: "t.me", url: "t.me", blocked: true, category: "" },
      { id: "wv-3", childId: CHILD_ID, ts: now, domain: "manual-block.example", url: "manual-block.example", blocked: true, category: "" },
    ];

    prismaMock.activityEvent.findMany.mockResolvedValue(blockedUrlEvents);
    prismaMock.webVisit.findMany.mockResolvedValue(blockedWebVisits);
    prismaMock.appUsageDaily.findMany.mockResolvedValue([]);
    prismaMock.deviceApp.findMany.mockResolvedValue([]);
    prismaMock.socialEvent.count.mockResolvedValue(0);
    prismaMock.socialEvent.findMany.mockResolvedValue([]);
    prismaMock.alert.findMany.mockResolvedValue([]);

    const app = await buildApp(reportsRoutes, "/v1/reports");
    const headers = authHeader(app, FAM_ID, PARENT_ID);

    // 1. While Telegram is blocked, its auto-blocked sites appear alongside manually blocked sites.
    prismaMock.ruleSet.findUnique.mockResolvedValue(BASE_RULESET);
    const blockedSummary = await app.inject({ method: "GET", url: `/v1/reports/summary?childId=${CHILD_ID}&days=7`, headers });
    expect(blockedSummary.statusCode).toBe(200);
    const blockedNames = (blockedSummary.json().topBlockedDomains as Array<{ domain: string }>).map((d) => d.domain);
    expect(blockedNames).toContain("telegram.org");
    expect(blockedNames).toContain("t.me");
    expect(blockedNames).toContain("manual-block.example");

    // 2. After Telegram is unblocked (appRules: []), Telegram's auto-added sites disappear immediately,
    //    while the manually added site stays.
    prismaMock.ruleSet.findUnique.mockResolvedValue({ ...BASE_RULESET, appRules: [] });

    const unblockedSummary = await app.inject({ method: "GET", url: `/v1/reports/summary?childId=${CHILD_ID}&days=7`, headers });
    expect(unblockedSummary.statusCode).toBe(200);
    const afterNames = (unblockedSummary.json().topBlockedDomains as Array<{ domain: string }>).map((d) => d.domain);
    expect(afterNames).not.toContain("telegram.org");
    expect(afterNames).not.toContain("web.telegram.org");
    expect(afterNames).not.toContain("t.me");
    expect(afterNames).toContain("manual-block.example");

    const unblockedInsights = await app.inject({ method: "GET", url: `/v1/reports/insights?childId=${CHILD_ID}&days=7`, headers });
    expect(unblockedInsights.statusCode).toBe(200);
    const insightsBlocked = (unblockedInsights.json().summary.topBlockedDomains as Array<{ domain: string }>).map((d) => d.domain);
    expect(insightsBlocked).not.toContain("telegram.org");
    expect(insightsBlocked).not.toContain("t.me");
    expect(insightsBlocked).toContain("manual-block.example");

    const unblockedWeb = await app.inject({ method: "GET", url: `/v1/reports/web?childId=${CHILD_ID}&days=7&blocked=true`, headers });
    expect(unblockedWeb.statusCode).toBe(200);
    const webBlocked = (unblockedWeb.json().items as Array<{ domain: string }>).map((d) => d.domain);
    expect(webBlocked).not.toContain("telegram.org");
    expect(webBlocked).not.toContain("t.me");
    expect(webBlocked).toContain("manual-block.example");
  });

  it("never hides a site the parent manually added to webFilter.blockedDomains, even if it also belongs to an unblocked app", async () => {
    // Mutant: blindly stripping all domains of an unblocked app would delete a parent's hand-added telegram.org entry.
    const now = new Date();
    prismaMock.activityEvent.findMany.mockResolvedValue([
      { id: "ae-1", childId: CHILD_ID, type: "url", ts: now, payload: { url: "telegram.org", domain: "telegram.org", blocked: true } },
      { id: "ae-2", childId: CHILD_ID, type: "url", ts: now, payload: { url: "t.me", domain: "t.me", blocked: true } },
    ]);
    prismaMock.webVisit.findMany.mockResolvedValue([]);
    prismaMock.appUsageDaily.findMany.mockResolvedValue([]);
    prismaMock.deviceApp.findMany.mockResolvedValue([]);
    prismaMock.socialEvent.count.mockResolvedValue(0);
    prismaMock.ruleSet.findUnique.mockResolvedValue({
      ...BASE_RULESET,
      appRules: [],
      blockedDomains: ["telegram.org"],
    });

    const app = await buildApp(reportsRoutes, "/v1/reports");
    const res = await app.inject({
      method: "GET",
      url: `/v1/reports/summary?childId=${CHILD_ID}&days=7`,
      headers: authHeader(app, FAM_ID, PARENT_ID),
    });
    expect(res.statusCode).toBe(200);
    const names = (res.json().topBlockedDomains as Array<{ domain: string }>).map((d) => d.domain);
    expect(names).toContain("telegram.org");
    expect(names).not.toContain("t.me");
  });

  it("keeps shared domains while another owning app remains blocked (Facebook + Messenger)", async () => {
    // Mutant: hiding domains solely because one owning app is unblocked would drop messenger.com while Facebook is still blocked.
    const now = new Date();
    prismaMock.activityEvent.findMany.mockResolvedValue([
      { id: "ae-1", childId: CHILD_ID, type: "url", ts: now, payload: { url: "messenger.com", domain: "messenger.com", blocked: true } },
    ]);
    prismaMock.webVisit.findMany.mockResolvedValue([]);
    prismaMock.appUsageDaily.findMany.mockResolvedValue([]);
    prismaMock.deviceApp.findMany.mockResolvedValue([]);
    prismaMock.socialEvent.count.mockResolvedValue(0);
    prismaMock.ruleSet.findUnique.mockResolvedValue({
      ...BASE_RULESET,
      appRules: [{ packageId: "com.facebook.katana", appName: "Facebook", action: "block" }],
      blockedDomains: [],
    });

    const app = await buildApp(reportsRoutes, "/v1/reports");
    const res = await app.inject({
      method: "GET",
      url: `/v1/reports/summary?childId=${CHILD_ID}&days=7`,
      headers: authHeader(app, FAM_ID, PARENT_ID),
    });
    expect(res.statusCode).toBe(200);
    const names = (res.json().topBlockedDomains as Array<{ domain: string }>).map((d) => d.domain);
    expect(names).toContain("messenger.com");
  });

  it("unblocking an app via PATCH /v1/rules/:childId immediately queues rules_updated, fires an FCM device wake, and preserves manual blockedDomains", async () => {
    // Mutant: skipping notifyDevices / wakeDeviceDetached forces the child to wait for the next periodic poll.
    prismaMock.ruleSet.findUnique.mockResolvedValue(BASE_RULESET);
    prismaMock.ruleSet.upsert.mockResolvedValue({
      ...BASE_RULESET,
      appRules: [],
      rulesVersion: 5,
    });
    prismaMock.device.findMany.mockResolvedValue([{ id: DEVICE_ID }]);
    prismaMock.deviceCommand.findFirst.mockResolvedValue(null);
    prismaMock.deviceCommand.create.mockResolvedValue({
      id: "cmd-rules-5",
      deviceId: DEVICE_ID,
      type: "rules_updated",
      payload: { reason: "rules_changed", rulesVersion: 5, byName: "Karim" },
      status: "pending",
      createdAt: new Date(),
      expiresAt: new Date(Date.now() + 86_400_000),
      attempts: 0,
    });
    prismaMock.alert.findMany.mockResolvedValue([]);

    const app = await buildApp(rulesRoutes, "/v1/rules");
    const res = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD_ID}`,
      headers: authHeader(app, FAM_ID, PARENT_ID),
      payload: { appRules: [] },
    });

    expect(res.statusCode).toBe(200);
    expect(res.json().webFilter.blockedDomains).toEqual(["manual-block.example"]);
    expect(prismaMock.deviceCommand.create).toHaveBeenCalledWith(expect.objectContaining({
      data: expect.objectContaining({
        deviceId: DEVICE_ID,
        type: "rules_updated",
      }),
    }));
    expect(prismaMock.ruleSet.upsert).toHaveBeenCalledTimes(1);
    expect(prismaMock.deviceCommand.create).toHaveBeenCalledTimes(1);
    expect(wakeSpy).toHaveBeenCalledTimes(1);
    expect(wakeSpy).toHaveBeenCalledWith(DEVICE_ID, "cmd-rules-5", "rules_updated");
  });

  it("blocked-only web-history expresses hidden domains and manual subdomain exceptions in the DB predicate even with 501+ newer hidden rows (Codex 7365273013)", async () => {
    // Mutant: dropping the DB-level subdomain OR exception lets 501+ newer hidden telegram.org rows displace older manual blocks.
    const matchesWhere = (domain: string, clause: Record<string, unknown> | undefined): boolean => {
      if (!clause) return true;
      const d = domain.toLowerCase();
      if (clause.domain && typeof clause.domain === "object") {
        const cond = clause.domain as { equals?: string; endsWith?: string };
        if (cond.equals !== undefined && d !== cond.equals.toLowerCase()) return false;
        if (cond.endsWith !== undefined && !d.endsWith(cond.endsWith.toLowerCase())) return false;
      }
      if (Array.isArray(clause.OR)) {
        if (!(clause.OR as Array<Record<string, unknown>>).some((sub) => matchesWhere(d, sub))) return false;
      }
      if (clause.NOT && typeof clause.NOT === "object") {
        if (matchesWhere(d, clause.NOT as Record<string, unknown>)) return false;
      }
      return true;
    };

    const baseTs = new Date("2026-12-02T12:00:00Z").getTime();
    const hiddenBurst = Array.from({ length: 505 }, (_, i) => ({
      id: `v-hidden-${i}`,
      childId: CHILD_ID,
      ts: new Date(baseTs + (600 - i) * 1000),
      domain: i % 2 === 0 ? "telegram.org" : "web.telegram.org",
      url: i % 2 === 0 ? "telegram.org" : "web.telegram.org",
      blocked: true,
      category: "app",
    }));
    const manualSubdomain = {
      id: "v-sub",
      childId: CHILD_ID,
      ts: new Date(baseTs + 2_000),
      domain: "special.telegram.org",
      url: "special.telegram.org",
      blocked: true,
      category: "custom",
    };
    const olderManual = {
      id: "v-old",
      childId: CHILD_ID,
      ts: new Date(baseTs + 1_000),
      domain: "manual-block.example",
      url: "manual-block.example",
      blocked: true,
      category: "custom",
    };
    const allRows = [...hiddenBurst, manualSubdomain, olderManual];

    prismaMock.webVisit.findMany.mockImplementation(async (args?: { skip?: number; take?: number; where?: Record<string, unknown> }) => {
      const skip = args?.skip ?? 0;
      const take = args?.take ?? allRows.length;
      const filtered = allRows.filter((row) => matchesWhere(row.domain, args?.where));
      return filtered.slice(skip, skip + take);
    });

    // Case 1: 505 hidden telegram hits + manual subdomain `special.telegram.org` + older `manual-block.example`, limit=2.
    prismaMock.ruleSet.findUnique.mockResolvedValue({
      ...BASE_RULESET,
      appRules: [],
      blockedDomains: ["special.telegram.org", "manual-block.example"],
    });
    const app = await buildApp(reportsRoutes, "/v1/reports");
    const resBoth = await app.inject({
      method: "GET",
      url: `/v1/reports/web?childId=${CHILD_ID}&days=7&blocked=true&limit=2`,
      headers: authHeader(app, FAM_ID, PARENT_ID),
    });
    expect(resBoth.statusCode).toBe(200);
    expect((resBoth.json().items as Array<{ domain: string }>).map((v) => v.domain)).toEqual([
      "special.telegram.org",
      "manual-block.example",
    ]);

    // Case 2: 505 hidden telegram hits + manual subdomain `special.telegram.org` (no hit for it) + older `manual-block.example`, limit=1.
    const rowsWithoutSubHit = [...hiddenBurst, olderManual];
    prismaMock.webVisit.findMany.mockImplementation(async (args?: { skip?: number; take?: number; where?: Record<string, unknown> }) => {
      const skip = args?.skip ?? 0;
      const take = args?.take ?? rowsWithoutSubHit.length;
      return rowsWithoutSubHit.filter((row) => matchesWhere(row.domain, args?.where)).slice(skip, skip + take);
    });
    const resOne = await app.inject({
      method: "GET",
      url: `/v1/reports/web?childId=${CHILD_ID}&days=7&blocked=true&limit=1`,
      headers: authHeader(app, FAM_ID, PARENT_ID),
    });
    expect(resOne.statusCode).toBe(200);
    expect((resOne.json().items as Array<{ domain: string }>).map((v) => v.domain)).toEqual(["manual-block.example"]);
    expect(prismaMock.webVisit.findMany).toHaveBeenCalledTimes(2);
  });

  it("keeps category-blocked domains (e.g. reddit.com and x.com under DEFAULT_BLOCKED_CATEGORIES) visible in summary, insights, and blocked web history with no app rules (Ahmed 7370036318)", async () => {
    // Mutant: ignoring `blockedCategories` in `isAutoBlockedAppDomainHidden` / `blockedHistoryDomainFilter`
    // hides `reddit.com`, `old.reddit.com`, and `x.com` for families on default rules with no Reddit/X app rule.
    const defaultRules = {
      ...BASE_RULESET,
      appRules: [],
      blockedDomains: [],
      blockedCategories: ["pornography", "gambling", "drugs", "weapons", "malware", "violence", "social_media_nsfw"],
    };

    expect(isAutoBlockedAppDomainHidden("reddit.com", defaultRules)).toBe(false);
    expect(isAutoBlockedAppDomainHidden("old.reddit.com", defaultRules)).toBe(false);
    expect(isAutoBlockedAppDomainHidden("x.com", defaultRules)).toBe(false);
    // Unrelated unblocked app domain not covered by any active category is still hidden.
    expect(isAutoBlockedAppDomainHidden("telegram.org", defaultRules)).toBe(true);
    // Once `social_media_nsfw` is turned off, reddit.com and x.com hide again when no app/manual rule owns them.
    const withoutNsfwSocial = { ...defaultRules, blockedCategories: ["pornography"] };
    expect(isAutoBlockedAppDomainHidden("reddit.com", withoutNsfwSocial)).toBe(true);
    expect(isAutoBlockedAppDomainHidden("x.com", withoutNsfwSocial)).toBe(true);

    const { hiddenAppDomains } = blockedHistoryDomainFilter(defaultRules);
    expect(hiddenAppDomains).not.toContain("reddit.com");
    expect(hiddenAppDomains).not.toContain("x.com");
    expect(hiddenAppDomains).toContain("telegram.org");

    const now = new Date();
    const visitRows = [
      { id: "v-1", childId: CHILD_ID, ts: now, domain: "reddit.com", url: "reddit.com", blocked: true, category: "social_media_nsfw" },
      { id: "v-2", childId: CHILD_ID, ts: now, domain: "old.reddit.com", url: "old.reddit.com", blocked: true, category: "social_media_nsfw" },
      { id: "v-3", childId: CHILD_ID, ts: now, domain: "x.com", url: "x.com", blocked: true, category: "social_media_nsfw" },
      { id: "v-4", childId: CHILD_ID, ts: now, domain: "telegram.org", url: "telegram.org", blocked: true, category: "app" },
    ];
    prismaMock.activityEvent.findMany.mockResolvedValue([
      { id: "ae-1", childId: CHILD_ID, type: "url", ts: now, payload: { url: "reddit.com", domain: "reddit.com", blocked: true } },
      { id: "ae-2", childId: CHILD_ID, type: "url", ts: now, payload: { url: "old.reddit.com", domain: "old.reddit.com", blocked: true } },
      { id: "ae-3", childId: CHILD_ID, type: "url", ts: now, payload: { url: "x.com", domain: "x.com", blocked: true } },
      { id: "ae-4", childId: CHILD_ID, type: "url", ts: now, payload: { url: "telegram.org", domain: "telegram.org", blocked: true } },
    ]);
    prismaMock.webVisit.findMany.mockResolvedValue(visitRows);
    prismaMock.appUsageDaily.findMany.mockResolvedValue([]);
    prismaMock.deviceApp.findMany.mockResolvedValue([]);
    prismaMock.socialEvent.count.mockResolvedValue(0);
    prismaMock.ruleSet.findUnique.mockResolvedValue(defaultRules);

    const app = await buildApp(reportsRoutes, "/v1/reports");

    // 1. Summary topBlockedDomains
    const summaryRes = await app.inject({
      method: "GET",
      url: `/v1/reports/summary?childId=${CHILD_ID}&days=7`,
      headers: authHeader(app, FAM_ID, PARENT_ID),
    });
    expect(summaryRes.statusCode).toBe(200);
    const summaryDomains = (summaryRes.json().topBlockedDomains as Array<{ domain: string }>).map((d) => d.domain);
    expect(summaryDomains).toEqual(expect.arrayContaining(["reddit.com", "old.reddit.com", "x.com"]));
    expect(summaryDomains).not.toContain("telegram.org");

    // 2. Insights summary.topBlockedDomains
    const insightsRes = await app.inject({
      method: "GET",
      url: `/v1/reports/insights?childId=${CHILD_ID}&days=7`,
      headers: authHeader(app, FAM_ID, PARENT_ID),
    });
    expect(insightsRes.statusCode).toBe(200);
    const insightsDomains = (insightsRes.json().summary.topBlockedDomains as Array<{ domain: string }>).map((d) => d.domain);
    expect(insightsDomains).toEqual(expect.arrayContaining(["reddit.com", "old.reddit.com", "x.com"]));
    expect(insightsDomains).not.toContain("telegram.org");

    // 3. Blocked web history
    const webRes = await app.inject({
      method: "GET",
      url: `/v1/reports/web?childId=${CHILD_ID}&days=7&blocked=true`,
      headers: authHeader(app, FAM_ID, PARENT_ID),
    });
    expect(webRes.statusCode).toBe(200);
    const webDomains = (webRes.json().items as Array<{ domain: string }>).map((v) => v.domain);
    expect(webDomains).toEqual(expect.arrayContaining(["reddit.com", "old.reddit.com", "x.com"]));
    expect(webDomains).not.toContain("telegram.org");
  });
});
