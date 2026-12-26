import { beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import { reportsRoutes } from "../src/routes/reports.js";
import { toApiRuleSet } from "../src/lib/ruleSync.js";
import {
  blockedSiteNamesEnabled,
  isExcludedSiteHost,
  redactedBlockedSiteKey,
  redactBlockedSiteHost,
  sanitizeBlockedSiteMetadata,
  siteNamesEnabled,
  siteVisitRetentionDays,
  stripBlockedSiteAlert,
  suggestiveSiteAlertsEnabled,
} from "../src/lib/siteNames.js";
import { judgeActivityEvent } from "../src/lib/activityV2.js";
import { applyRetention, recordActivityUsage } from "../src/lib/usageModel.js";
import { authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const DEVICE_ROW = { id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } };

async function postActivity(payload: unknown) {
  const app = await buildApp(deviceRoutes, "/v1/devices");
  prismaMock.device.findUnique.mockResolvedValue(DEVICE_ROW);
  prismaMock.activityEvent.createMany.mockResolvedValue({ count: 1 });
  prismaMock.appUsageDaily.upsert.mockResolvedValue({});
  prismaMock.webVisit.createMany.mockResolvedValue({ count: 1 });
  const res = await app.inject({
    method: "POST",
    url: "/v1/devices/dev-1/activity",
    headers: deviceHeader(app),
    payload: payload as Record<string, unknown>,
  });
  await app.close();
  return res;
}

beforeEach(() => {
  resetPrismaMock();
  delete process.env.SITE_NAMES_ENABLED;
  delete process.env.BLOCKED_SITE_NAMES_ENABLED;
  delete process.env.SUGGESTIVE_SITE_ALERTS_ENABLED;
});

describe("#830 site names — the flag", () => {
  it("is off by default and only the literal true turns it on", () => {
    expect(siteNamesEnabled({} as NodeJS.ProcessEnv)).toBe(false);
    expect(siteNamesEnabled({ SITE_NAMES_ENABLED: "" } as NodeJS.ProcessEnv)).toBe(false);
    expect(siteNamesEnabled({ SITE_NAMES_ENABLED: "1" } as NodeJS.ProcessEnv)).toBe(false);
    expect(siteNamesEnabled({ SITE_NAMES_ENABLED: "no" } as NodeJS.ProcessEnv)).toBe(false);
    expect(siteNamesEnabled({ SITE_NAMES_ENABLED: "true" } as NodeJS.ProcessEnv)).toBe(true);
    expect(siteNamesEnabled({ SITE_NAMES_ENABLED: " TRUE " } as NodeJS.ProcessEnv)).toBe(true);
  });

  it("travels with the rule projection so the agent can honour it", () => {
    const row = { id: "rs-1", childId: "child-1" };
    expect((toApiRuleSet(row) as { siteNames: boolean }).siteNames).toBe(false);
    process.env.SITE_NAMES_ENABLED = "true";
    expect((toApiRuleSet(row) as { siteNames: boolean }).siteNames).toBe(true);
  });

  it("keeps site names to 90 days even when the raw window is longer", () => {
    expect(siteVisitRetentionDays(365)).toBe(90);
    expect(siteVisitRetentionDays(90)).toBe(90);
    expect(siteVisitRetentionDays(30)).toBe(30);
  });
});

describe("#830 site names — the blocked attempt is a hostless count while the flag is off", () => {
  it("strips the domain and the blocked word from an alert, and groups by day", () => {
    const at = new Date("2026-11-16T10:00:00Z");
    // An allowlist: `domain`, `childId` — and any other key a client invents — are not stored.
    expect(
      redactBlockedSiteHost(
        { domain: "bad.example", host: "bad.example", url: "bad.example", site: "bad.example", childId: "child-1", reason: "blocked_domain:bad.example" },
        at,
      ),
    ).toEqual({ reason: "blocked_domain", day: "2026-11-16" });
    expect(redactedBlockedSiteKey(at)).toBe("web:2026-11-16");
  });
});

describe("#830 site names — host exclusions", () => {
  it("excludes our API and any of its subdomains", () => {
    expect(isExcludedSiteHost("api.osratech.com")).toBe(true);
    expect(isExcludedSiteHost("osratech.com")).toBe(true);
    expect(isExcludedSiteHost("staging.osratech.com")).toBe(true);
    expect(isExcludedSiteHost("notosratech.com")).toBe(false);
  });

  it("excludes a name that arrives with its DNS trailing dot (#841 CI)", () => {
    expect(isExcludedSiteHost("api.osratech.com.")).toBe(true);
    expect(isExcludedSiteHost("CONNECTIVITYCHECK.GSTATIC.COM.")).toBe(true);
    expect(isExcludedSiteHost("example.com.")).toBe(false);
  });

  it("excludes the enforcement hosts the filter forces and the OS connectivity checks", () => {
    for (const host of [
      "forcesafesearch.google.com",
      "strict.bing.com",
      "safe.duckduckgo.com",
      "restrict.youtube.com",
      "connectivitycheck.gstatic.com",
      "connectivitycheck.android.com",
      "time.android.com",
      "clients3.google.com",
    ]) {
      expect(isExcludedSiteHost(host)).toBe(true);
    }
    expect(isExcludedSiteHost("example.com")).toBe(false);
    expect(isExcludedSiteHost("")).toBe(true);
  });
});

describe("#830 site names — the activity route while the flag is off", () => {
  it("stores no visit for any url event while the flag is off, blocked included (Claude's finding-5 ruling)", async () => {
    const res = await postActivity({
      events: [
        { ts: "2026-10-15T10:00:00Z", type: "url", payload: { url: "https://example.com/page?a=1", blocked: false } },
        { ts: "2026-10-15T10:01:00Z", type: "url", payload: { url: "bad.example", blocked: true } },
      ],
    });
    expect(res.statusCode).toBe(202);
    // No host is stored anywhere while the flag is off: not in WebVisit, not in the raw log. The blocked
    // attempt still reaches the parent as a hostless count through the alert route.
    expect(prismaMock.webVisit.createMany).not.toHaveBeenCalled();
    expect(prismaMock.activityEvent.createMany).not.toHaveBeenCalled();
  });

  it("writes no row at all when every name in the batch was unblocked", async () => {
    const res = await postActivity({
      events: [{ ts: "2026-10-15T10:00:00Z", type: "url", payload: { url: "example.com", blocked: false } }],
    });
    expect(res.statusCode).toBe(202);
    expect(prismaMock.webVisit.createMany).not.toHaveBeenCalled();
    expect(prismaMock.activityEvent.createMany).not.toHaveBeenCalled();
  });

  it("reduces a blocked event's full address to its host before the raw insert", async () => {
    process.env.SITE_NAMES_ENABLED = "true";
    const res = await postActivity({
      events: [
        { ts: "2026-10-15T10:00:00Z", type: "url", payload: { url: "https://Bad.example/secret?a=1", blocked: true, category: "gambling" } },
      ],
    });
    expect(res.statusCode).toBe(202);
    const raw = prismaMock.activityEvent.createMany.mock.calls[0][0].data as Array<{ payload: Record<string, unknown> }>;
    expect(raw[0].payload).toEqual({ url: "bad.example", domain: "bad.example", blocked: true, category: "gambling" });
  });

  it("stores an app_usage event untouched, so the gate only covers url events", async () => {
    const res = await postActivity({
      // Relative to now so #1853's 7-day app_usage freshness bound treats this fixture as in-bound.
      events: [{ ts: new Date().toISOString(), type: "app_usage", payload: { app: "YouTube", minutes: 3 } }],
    });
    expect(res.statusCode).toBe(202);
    const raw = prismaMock.activityEvent.createMany.mock.calls[0][0].data as Array<{ payload: Record<string, unknown> }>;
    expect(raw[0].payload).toEqual({ app: "YouTube", minutes: 3 });
  });
});

describe("#830 site names — the activity route with the flag on", () => {
  beforeEach(() => {
    process.env.SITE_NAMES_ENABLED = "true";
  });

  it("stores an unblocked name as its host only, never the path", async () => {
    const res = await postActivity({
      events: [{ ts: "2026-10-15T10:00:00Z", type: "url", payload: { url: "https://Example.com/secret/page?token=1", blocked: false } }],
    });
    expect(res.statusCode).toBe(202);
    expect(prismaMock.webVisit.createMany).toHaveBeenCalledWith({
      data: [expect.objectContaining({ domain: "example.com", url: "example.com", blocked: false })],
    });
  });

  it("still drops an excluded host, from both tables", async () => {
    const res = await postActivity({
      events: [
        { ts: "2026-10-15T10:00:00Z", type: "url", payload: { url: "api.osratech.com", blocked: false } },
        { ts: "2026-10-15T10:00:01Z", type: "url", payload: { url: "connectivitycheck.gstatic.com", blocked: false } },
        { ts: "2026-10-15T10:00:02Z", type: "url", payload: { url: "example.com", blocked: false } },
      ],
    });
    expect(res.statusCode).toBe(202);
    const data = prismaMock.webVisit.createMany.mock.calls[0][0].data as Array<{ domain: string }>;
    expect(data.map((row) => row.domain)).toEqual(["example.com"]);
    const raw = prismaMock.activityEvent.createMany.mock.calls[0][0].data as Array<{ payload: Record<string, unknown> }>;
    expect(raw.map((row) => row.payload.domain)).toEqual(["example.com"]);
  });
});

describe("#830 site names — the read side", () => {
  it("the web report returns no address at all while the flag is off (Fable blocker C)", async () => {
    const app = await buildApp(reportsRoutes, "/v1/reports");
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", displayName: "Laila", birthYear: 2012 });
    prismaMock.webVisit.findMany.mockResolvedValue([{ id: "w1", domain: "bad.example", blocked: true }]);
    const res = await app.inject({
      method: "GET",
      url: "/v1/reports/web?childId=child-1&blocked=true",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ childId: "child-1", days: 7, items: [] });
    expect(prismaMock.webVisit.findMany).not.toHaveBeenCalled();
    await app.close();
  });

  it("the activity report returns no url row at all while the flag is off (Fable blocker C)", async () => {
    const app = await buildApp(reportsRoutes, "/v1/reports");
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", displayName: "Laila", birthYear: 2012 });
    prismaMock.activityEvent.findMany.mockResolvedValue([]);
    const res = await app.inject({
      method: "GET",
      url: "/v1/reports/activity?childId=child-1&type=url",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    const where = prismaMock.activityEvent.findMany.mock.calls[0][0].where as Record<string, unknown>;
    expect(where.NOT).toEqual({ type: "url" });
    await app.close();
  });
});

describe("blocked-site-names switch (BLOCKED_SITE_NAMES_ENABLED)", () => {
  it("is off by default, turns on only for literal true, and keeps visited & suggestive switches off", () => {
    expect(blockedSiteNamesEnabled({} as NodeJS.ProcessEnv)).toBe(false);
    expect(blockedSiteNamesEnabled({ BLOCKED_SITE_NAMES_ENABLED: "" } as NodeJS.ProcessEnv)).toBe(false);
    expect(blockedSiteNamesEnabled({ BLOCKED_SITE_NAMES_ENABLED: "1" } as NodeJS.ProcessEnv)).toBe(false);
    expect(blockedSiteNamesEnabled({ BLOCKED_SITE_NAMES_ENABLED: "true" } as NodeJS.ProcessEnv)).toBe(true);
    expect(blockedSiteNamesEnabled({ BLOCKED_SITE_NAMES_ENABLED: " TRUE " } as NodeJS.ProcessEnv)).toBe(true);
    // SITE_NAMES_ENABLED=true implies blocked-site names are on too.
    expect(blockedSiteNamesEnabled({ SITE_NAMES_ENABLED: "true" } as NodeJS.ProcessEnv)).toBe(true);
    // Mutant: turning BLOCKED_SITE_NAMES_ENABLED on must never turn SITE_NAMES_ENABLED or suggestive alerts on.
    const onlyBlocked = {
      BLOCKED_SITE_NAMES_ENABLED: "true",
      SUGGESTIVE_SITE_ALERTS_ENABLED: "true",
    } as NodeJS.ProcessEnv;
    expect(siteNamesEnabled(onlyBlocked)).toBe(false);
    expect(suggestiveSiteAlertsEnabled(onlyBlocked)).toBe(false);
  });

  it("projects blockedSiteNames=true while keeping siteNames=false so older apps never start sending visits", () => {
    const row = { id: "rs-1", childId: "child-1" };
    const off = toApiRuleSet(row) as { siteNames: boolean; blockedSiteNames: boolean };
    expect(off.siteNames).toBe(false);
    expect(off.blockedSiteNames).toBe(false);

    process.env.BLOCKED_SITE_NAMES_ENABLED = "true";
    // Mutant: setting siteNames=true here would cause older apps that know only `siteNames` to send visits.
    const blockedOnly = toApiRuleSet(row) as { siteNames: boolean; blockedSiteNames: boolean };
    expect(blockedOnly.siteNames).toBe(false);
    expect(blockedOnly.blockedSiteNames).toBe(true);

    process.env.SITE_NAMES_ENABLED = "true";
    const both = toApiRuleSet(row) as { siteNames: boolean; blockedSiteNames: boolean };
    expect(both.siteNames).toBe(true);
    expect(both.blockedSiteNames).toBe(true);
  });

  it("leaves nothing on the server for a visited site when only BLOCKED_SITE_NAMES_ENABLED is on", async () => {
    process.env.BLOCKED_SITE_NAMES_ENABLED = "true";
    const res = await postActivity({
      events: [
        { ts: "2026-12-24T10:00:00Z", type: "url", payload: { url: "https://visited.example/path?a=1", blocked: false } },
      ],
    });
    expect(res.statusCode).toBe(202);
    // Mutant: letting unblocked url events pass when only BLOCKED_SITE_NAMES_ENABLED is on writes to WebVisit/ActivityEvent.
    expect(prismaMock.webVisit.createMany).not.toHaveBeenCalled();
    expect(prismaMock.activityEvent.createMany).not.toHaveBeenCalled();
  });

  it("stores only blocked sites as bare domains (without path/query) and drops visited and excluded sites", async () => {
    process.env.BLOCKED_SITE_NAMES_ENABLED = "true";
    const res = await postActivity({
      events: [
        { ts: "2026-12-24T10:00:00Z", type: "url", payload: { url: "https://visited.example/secret?token=1", blocked: false } },
        { ts: "2026-12-24T10:01:00Z", type: "url", payload: { url: "https://Blocked.Example/secret/path?x=9", blocked: true, category: "adult" } },
        { ts: "2026-12-24T10:02:00Z", type: "url", payload: { url: "https://api.osratech.com/v1/rules", blocked: true } },
      ],
    });
    expect(res.statusCode).toBe(202);
    const raw = prismaMock.activityEvent.createMany.mock.calls[0][0].data as Array<{ payload: Record<string, unknown> }>;
    expect(raw).toHaveLength(1);
    expect(raw[0].payload).toEqual({ url: "blocked.example", domain: "blocked.example", blocked: true, category: "adult" });
    const visits = prismaMock.webVisit.createMany.mock.calls[0][0].data as Array<Record<string, unknown>>;
    expect(visits).toHaveLength(1);
    expect(visits[0]).toMatchObject({ domain: "blocked.example", url: "blocked.example", blocked: true });
    expect(JSON.stringify(raw)).not.toContain("visited.example");
    expect(JSON.stringify(raw)).not.toContain("secret");
    expect(JSON.stringify(visits)).not.toContain("visited.example");
    expect(JSON.stringify(visits)).not.toContain("secret");
  });

  it("recordActivityUsage drops unblocked visits when called directly with blockedSiteNames=true, siteNames=false", async () => {
    prismaMock.webVisit.createMany.mockResolvedValue({ count: 1 });
    const out = await recordActivityUsage(
      "child-1",
      "dev-1",
      [
        { ts: "2026-12-24T10:00:00Z", type: "url", payload: { url: "https://visited.example/p", blocked: false } },
        { ts: "2026-12-24T10:01:00Z", type: "url", payload: { url: "https://bad.example/p?q=1", blocked: true } },
      ],
      { siteNames: false, blockedSiteNames: true },
    );
    expect(out.visits).toBe(1);
    const visits = prismaMock.webVisit.createMany.mock.calls[0][0].data as Array<Record<string, unknown>>;
    expect(visits).toEqual([expect.objectContaining({ domain: "bad.example", url: "bad.example", blocked: true })]);
  });

  it("read reports return only blocked domains (never visited rows) when only BLOCKED_SITE_NAMES_ENABLED is on", async () => {
    process.env.BLOCKED_SITE_NAMES_ENABLED = "true";
    const app = await buildApp(reportsRoutes, "/v1/reports");
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", displayName: "Laila", birthYear: 2012 });

    // /v1/reports/web?blocked=false returns empty without touching WebVisit.
    const unblockedWeb = await app.inject({
      method: "GET",
      url: "/v1/reports/web?childId=child-1&blocked=false",
      headers: authHeader(app),
    });
    expect(unblockedWeb.statusCode).toBe(200);
    expect(unblockedWeb.json()).toEqual({ childId: "child-1", days: 7, items: [] });
    expect(prismaMock.webVisit.findMany).not.toHaveBeenCalled();

    // /v1/reports/web (without blocked param) forces blocked=true and filters out any unblocked row.
    prismaMock.ruleSet.findUnique.mockResolvedValue(null);
    prismaMock.webVisit.findMany.mockResolvedValue([
      { id: "w-blocked", domain: "bad.example", blocked: true },
      { id: "w-visited", domain: "visited.example", blocked: false },
    ]);
    const webRes = await app.inject({
      method: "GET",
      url: "/v1/reports/web?childId=child-1",
      headers: authHeader(app),
    });
    expect(webRes.statusCode).toBe(200);
    expect(webRes.json().items).toEqual([{ id: "w-blocked", domain: "bad.example", blocked: true }]);
    expect(prismaMock.webVisit.findMany.mock.calls[0][0].where).toMatchObject({ blocked: true });

    // /v1/reports/activity?type=url filters to blocked=true and drops unblocked url rows.
    prismaMock.activityEvent.findMany.mockResolvedValue([
      { id: "e-blocked", type: "url", payload: { domain: "bad.example", blocked: true } },
      { id: "e-visited", type: "url", payload: { domain: "visited.example", blocked: false } },
    ]);
    const actRes = await app.inject({
      method: "GET",
      url: "/v1/reports/activity?childId=child-1&type=url",
      headers: authHeader(app),
    });
    expect(actRes.statusCode).toBe(200);
    expect(actRes.json().items).toEqual([
      { id: "e-blocked", type: "url", payload: { domain: "bad.example", blocked: true } },
    ]);

    // /v1/reports/summary keeps urlVisits=0 and returns topBlockedDomains without visited sites.
    prismaMock.activityEvent.findMany.mockResolvedValue([
      { type: "url", payload: { domain: "visited.example", blocked: false } },
      { type: "url", payload: { domain: "bad.example", blocked: true } },
    ]);
    prismaMock.webVisit.findMany.mockClear();
    prismaMock.webVisit.findMany.mockResolvedValue([
      { domain: "bad.example", blocked: true },
      { domain: "visited.example", blocked: false },
    ]);
    prismaMock.appUsageDaily.findMany.mockResolvedValue([]);
    prismaMock.deviceApp.findMany.mockResolvedValue([]);
    prismaMock.socialEvent.count.mockResolvedValue(0);
    const sumRes = await app.inject({
      method: "GET",
      url: "/v1/reports/summary?childId=child-1",
      headers: authHeader(app),
    });
    expect(sumRes.statusCode).toBe(200);
    expect(sumRes.json()).toMatchObject({
      urlVisits: 0,
      topBlockedDomains: [{ domain: "bad.example", count: 1 }],
    });
    expect(prismaMock.webVisit.findMany.mock.calls[0][0].where).toMatchObject({ blocked: true });

    // /v1/reports/insights keeps summary.urlVisits=0 and never leaks visited hosts into timeline or summary.
    prismaMock.webVisit.findMany.mockClear();
    prismaMock.webVisit.findMany.mockResolvedValue([
      { id: "w1", ts: new Date(), domain: "bad.example", blocked: true },
      { id: "w2", ts: new Date(), domain: "visited.example", blocked: false },
    ]);
    prismaMock.activityEvent.findMany.mockResolvedValue([
      { id: "a1", ts: new Date(), type: "url", payload: { domain: "visited.example", blocked: false } },
      { id: "a2", ts: new Date(), type: "url", payload: { domain: "bad.example", blocked: true } },
    ]);
    prismaMock.socialEvent.findMany.mockResolvedValue([]);
    prismaMock.alert.findMany.mockResolvedValue([]);
    const insRes = await app.inject({
      method: "GET",
      url: "/v1/reports/insights?childId=child-1",
      headers: authHeader(app),
    });
    expect(insRes.statusCode).toBe(200);
    const insBody = insRes.json();
    expect(insBody.summary.urlVisits).toBe(0);
    expect(insBody.summary.topBlockedDomains).toEqual([{ domain: "bad.example", count: 1 }]);
    expect(JSON.stringify(insBody)).not.toContain("visited.example");
    expect(prismaMock.webVisit.findMany.mock.calls[0][0].where).toMatchObject({ blocked: true });
    await app.close();
  });

  it("sanitizeBlockedSiteMetadata reduces URLs to bare domains, drops paths and excluded hosts", () => {
    expect(
      sanitizeBlockedSiteMetadata({
        url: "https://Bad.Example:8443/secret/path?token=abc#frag",
        host: "bad.example/other",
        reason: "blocked_domain:https://Bad.Example/secret?token=abc",
        extraUntrusted: "https://leak.example/p",
      }),
    ).toEqual({
      domain: "bad.example",
      reason: "blocked_domain:bad.example",
    });
    expect(sanitizeBlockedSiteMetadata({ domain: "api.osratech.com" })).toBeNull();
    expect(sanitizeBlockedSiteMetadata({ domain: "" })).toBeNull();
  });

  it("stripBlockedSiteAlert strips all domain copies idempotently", () => {
    const alert = {
      title: "Blocked website: bad.example",
      body: "https://bad.example/secret (category: adult)",
      dedupeKey: "grp:web:bad.example:2026-08-01:1700000000",
      metadata: {
        domain: "bad.example",
        url: "https://bad.example/secret",
        reason: "blocked_domain:bad.example",
        bodyKey: "alertBodyWebThreat",
        bodyParams: {},
        blockGroup: {
          kind: "web",
          day: "2026-08-01",
          firstAt: "2026-08-01T10:00:00.000Z",
          latestAt: "2026-08-01T10:01:00.000Z",
          pushedCount: 1,
          summaryPending: false,
          attempts: [{ at: "2026-08-01T10:00:00.000Z", site: "bad.example" }],
        },
      },
    };
    const stripped = stripBlockedSiteAlert(alert);
    expect(stripped).not.toBeNull();
    expect(JSON.stringify(stripped)).not.toContain("bad.example");
    expect(JSON.stringify(stripped)).not.toContain("secret");
    expect(stripped).toMatchObject({
      title: "Blocked site",
      body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
      dedupeKey: null,
      metadata: {
        reason: "blocked_domain",
        siteNameDeleted: true,
        bodyKey: "alertBodyWebThreat",
        bodyParams: {},
        blockGroup: expect.objectContaining({
          attempts: [{ at: "2026-08-01T10:00:00.000Z" }],
        }),
      },
    });
    // Idempotent: a second pass sees nothing left to strip.
    expect(stripBlockedSiteAlert({ ...alert, ...stripped })).toBeNull();

    // Mutant: setting siteNameDeleted on an alert that never stored a site name claims a deletion that never happened (#2258).
    // Both pre-#2164 legacy wording and #2164 calm wording are recognized as nameless generic copy.
    expect(
      stripBlockedSiteAlert({
        title: "Blocked site opened",
        body: "Your child tried to open a blocked site.",
        dedupeKey: "web:2026-08-01",
        metadata: { reason: "blocked_domain" },
      }),
    ).toBeNull();
    expect(
      stripBlockedSiteAlert({
        title: "Blocked site",
        body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
        dedupeKey: "web:2026-08-01",
        metadata: { reason: "blocked_domain" },
      }),
    ).toBeNull();

    // Named alerts with either old or new wording lose their domain and get siteNameDeleted: true.
    for (const copy of [
      { title: "Blocked site opened", body: "Your child tried to open a blocked site." },
      {
        title: "Blocked site",
        body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
      },
    ]) {
      const cleaned = stripBlockedSiteAlert({
        ...copy,
        dedupeKey: "grp:web:bad.example:2026-08-01:1700000000",
        metadata: { domain: "bad.example", reason: "blocked_domain:bad.example" },
      });
      expect(cleaned).toEqual({
        dedupeKey: null,
        metadata: { reason: "blocked_domain", siteNameDeleted: true },
      });
      expect(stripBlockedSiteAlert({ ...copy, dedupeKey: null, metadata: cleaned?.metadata })).toBeNull();
    }

    // Also marks siteNameDeleted when the domain lived only in title/body/dedupeKey (not metadata).
    expect(
      stripBlockedSiteAlert({
        title: "Blocked website: bad.example",
        body: "Your child tried to open a blocked site.",
        dedupeKey: null,
        metadata: { reason: "category" },
      }),
    ).toEqual({
      title: "Blocked site",
      metadata: { reason: "category", siteNameDeleted: true },
    });

    // Mutant: marking siteNameDeleted on a changed generic title or generic key that carried no site name
    // falsely tells the parent a site name was deleted.
    const genericTitleChange = stripBlockedSiteAlert({
      title: "Blocked site attempted",
      body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
      dedupeKey: "web:legacy-no-domain",
      metadata: { reason: "blocked_domain" },
    });
    expect(genericTitleChange).toEqual({
      title: "Blocked site",
      dedupeKey: null,
    });
    expect(genericTitleChange?.metadata).toBeUndefined();
    expect(
      stripBlockedSiteAlert({
        title: "Blocked site",
        body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
        dedupeKey: null,
        metadata: { reason: "blocked_domain" },
      }),
    ).toBeNull();
  });

  // Mutant: enabling both switches double-counts either row or lets RETENTION_DAYS extend the 90-day cutoff.
  it("when both BLOCKED_SITE_NAMES_ENABLED and SITE_NAMES_ENABLED are on, one visited and one blocked site each arrive once as bare domains and leave after 90 days", async () => {
    process.env.SITE_NAMES_ENABLED = "true";
    process.env.BLOCKED_SITE_NAMES_ENABLED = "true";

    const res = await postActivity({
      events: [
        { ts: "2026-12-24T10:00:00Z", type: "url", payload: { url: "https://Visited.Example/secret/page?q=1", blocked: false } },
        { ts: "2026-12-24T10:01:00Z", type: "url", payload: { url: "https://Blocked.Example/private/path?x=9", blocked: true, category: "adult" } },
      ],
    });
    expect(res.statusCode).toBe(202);

    const raw = prismaMock.activityEvent.createMany.mock.calls[0][0].data as Array<{ payload: Record<string, unknown> }>;
    expect(raw.map((row) => row.payload)).toEqual([
      { url: "visited.example", domain: "visited.example", blocked: false },
      { url: "blocked.example", domain: "blocked.example", blocked: true, category: "adult" },
    ]);

    const visits = prismaMock.webVisit.createMany.mock.calls[0][0].data as Array<Record<string, unknown>>;
    expect(visits).toHaveLength(2);
    expect(visits).toEqual([
      expect.objectContaining({ domain: "visited.example", url: "visited.example", blocked: false }),
      expect.objectContaining({ domain: "blocked.example", url: "blocked.example", blocked: true }),
    ]);

    for (const m of ["activityEvent", "webVisit", "socialEvent", "locationPing", "appUsageDaily", "appUsageLocalDaily", "usageTelemetryWindow", "alert"] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 0 });
    }
    prismaMock.alert.findMany.mockResolvedValue([]);
    const now = new Date("2027-03-26T02:00:00Z");
    const ninetyDaysAgo = new Date(now.getTime() - 90 * 86_400_000);
    await applyRetention(now, { RETENTION_DAYS: "365", ROLLUP_RETENTION_DAYS: "365" } as NodeJS.ProcessEnv);
    expect(prismaMock.webVisit.deleteMany).toHaveBeenCalledWith({ where: { ts: { lt: ninetyDaysAgo } } });
    expect(prismaMock.activityEvent.deleteMany).toHaveBeenCalledWith({ where: { type: "url", ts: { lt: ninetyDaysAgo } } });
  });

  // Mutant: v2 judgeActivityEvent checks only siteNamesEnabled() and ignores blockedSiteNames, dropping blocked
  // site uploads or keeping unblocked visits when BLOCKED_SITE_NAMES_ENABLED=true and SITE_NAMES_ENABLED=false,
  // or checks blockedSiteNames before the ended-consent-period guard (#2216).
  it("v2 judgeActivityEvent keeps only blocked bare hosts when blockedSiteNames=true and siteNames=false, and rejects ended-period blocked visits first", () => {
    const now = new Date("2026-12-25T00:00:00Z");
    const ts = "2026-12-24T23:55:00Z";
    const id = "11111111-1111-4111-8111-111111111111";
    const period = {
      reference: "period-current-ref",
      startedAt: new Date("2026-12-24T20:00:00Z"),
      hasEarlier: true,
    };

    expect(
      judgeActivityEvent({ eventId: id, ts, type: "url", payload: { host: "visited.example", blocked: false }, consentPeriod: period.reference }, now, false, period, true),
    ).toEqual({ keep: false, reason: "site_disabled" });

    expect(
      judgeActivityEvent({ eventId: id, ts, type: "url", payload: { host: "Blocked.Example.", blocked: true }, consentPeriod: period.reference }, now, false, period, true),
    ).toEqual({ keep: true, payload: { url: "blocked.example", domain: "blocked.example", blocked: true } });

    expect(
      judgeActivityEvent({ eventId: id, ts, type: "url", payload: { host: "api.osratech.com", blocked: true }, consentPeriod: period.reference }, now, false, period, true),
    ).toEqual({ keep: false, reason: "excluded" });

    expect(
      judgeActivityEvent({ eventId: id, ts, type: "url", payload: { host: "blocked.example", blocked: true }, consentPeriod: period.reference }, now, false, period, false),
    ).toEqual({ keep: false, reason: "site_disabled" });

    // #2216 consent-period interaction (Codex 8063744259): an ended-period blocked visit (or missing current period)
    // is discarded with consent_period_ended even when blockedSiteNames=true; the same blocked visit in the current period is kept.
    expect(
      judgeActivityEvent(
        { eventId: id, ts, type: "url", payload: { host: "Blocked.Example.", blocked: true }, consentPeriod: "period-ended-ref" },
        now,
        false,
        period,
        true,
      ),
    ).toEqual({ keep: false, reason: "consent_period_ended" });

    expect(
      judgeActivityEvent(
        { eventId: id, ts, type: "url", payload: { host: "Blocked.Example.", blocked: true }, consentPeriod: period.reference },
        now,
        false,
        null,
        true,
      ),
    ).toEqual({ keep: false, reason: "consent_period_ended" });
  });
});
