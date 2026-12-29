import { beforeEach, describe, expect, it, vi } from "vitest";
import { reportsRoutes } from "../src/routes/reports.js";
import { isHomeScreenLauncher } from "../src/lib/activitySummary.js";
import { classifyAppCategory } from "../src/lib/insightsV2.js";
import { MockRedis, authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const CHILD = { id: "child-1", familyId: "fam-1", displayName: "Laila", birthYear: 2012 };
const FOREIGN_CHILD = { id: "child-9", familyId: "fam-2", displayName: "Omar", birthYear: 2013 };

beforeEach(() => {
  resetPrismaMock();
  for (const r of MockRedis.instances) r.publish.mockClear();
  delete process.env.SITE_NAMES_ENABLED;
});

describe("classifyAppCategory", () => {
  it("classifies known packages and labels deterministically across all 7 categories", () => {
    expect(classifyAppCategory("com.zhiliaoapp.musically", "TikTok")).toBe("social");
    expect(classifyAppCategory("com.x.android", "X")).toBe("social");
    expect(classifyAppCategory("com.whatsapp", "WhatsApp")).toBe("communication");
    expect(classifyAppCategory("jp.naver.line.android", "LINE")).toBe("communication");
    expect(classifyAppCategory("com.google.android.youtube", "YouTube")).toBe("video");
    expect(classifyAppCategory("com.netflix.mediaclient", "Netflix")).toBe("video");
    expect(classifyAppCategory("com.roblox.client", "Roblox")).toBe("games");
    expect(classifyAppCategory("com.mojang.minecraftpe", "Minecraft")).toBe("games");
    expect(classifyAppCategory("com.android.chrome", "Chrome")).toBe("browsing");
    expect(classifyAppCategory("org.khanacademy.android", "Khan Academy")).toBe("learning");
    expect(classifyAppCategory("com.duolingo", "Duolingo")).toBe("learning");
    expect(classifyAppCategory("com.vendor.flashlight", "Flashlight")).toBe("other");
  });
});

describe("GET /v1/reports/insights", () => {
  it("rejects 401 without token, 403 for foreign child, and 400 for invalid query", async () => {
    const app = await buildApp(reportsRoutes, "/v1/reports");

    const unauth = await app.inject({ method: "GET", url: "/v1/reports/insights?childId=child-1" });
    expect(unauth.statusCode).toBe(401);

    prismaMock.child.findUnique.mockResolvedValue(FOREIGN_CHILD);
    const foreign = await app.inject({
      method: "GET",
      url: "/v1/reports/insights?childId=child-9&days=7",
      headers: authHeader(app),
    });
    expect(foreign.statusCode).toBe(403);

    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    const badDays = await app.inject({
      method: "GET",
      url: "/v1/reports/insights?childId=child-1&days=91",
      headers: authHeader(app),
    });
    expect(badDays.statusCode).toBe(400);
    await app.close();
  });

  it("computes category rollups, reconciled per-app totals, daily trend limits, and daily + per-app limit rings", async () => {
    const app = await buildApp(reportsRoutes, "/v1/reports");
    const now = new Date();
    const today = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate()));
    const yesterday = new Date(today.getTime() - 86_400_000);

    prismaMock.child.findUnique.mockResolvedValue({
      ...CHILD,
      family: { timezone: "UTC" },
      devices: [{ id: "dev-1", platform: "android", status: "online", lastSeen: now }],
    });
    prismaMock.deviceCommand.findMany.mockResolvedValue([
      { createdAt: today, payload: { minutes: 15 } },
    ]);
    prismaMock.deviceApp.findMany.mockResolvedValue([
      { packageId: "com.google.android.youtube", label: "YouTube" },
      { packageId: "com.roblox.client", label: "Roblox" },
      { packageId: "org.khanacademy.android", label: "Khan Academy" },
    ]);
    prismaMock.ruleSet.findUnique.mockResolvedValue({
      childId: "child-1",
      dailyLimitMinutes: 120,
      weekendLimitMinutes: 180,
      bonusMinutesToday: 1440,
      appRules: [
        { packageId: "com.google.android.youtube", appName: "YouTube", action: "time_limit", dailyLimitMinutes: 60 },
        { packageId: "com.roblox.client", appName: "Roblox", action: "time_limit", dailyLimitMinutes: 30 },
        { packageId: "com.zhiliaoapp.musically", appName: "TikTok", action: "block" },
      ],
    });
    prismaMock.appUsageDaily.findMany.mockResolvedValue([
      { day: yesterday, app: "com.google.android.youtube", minutes: 40, deviceId: "dev-1" },
      { day: yesterday, app: "org.khanacademy.android", minutes: 20, deviceId: "dev-1" },
      { day: today, app: "com.google.android.youtube", minutes: 50, deviceId: "dev-1" },
      { day: today, app: "com.roblox.client", minutes: 35, deviceId: "dev-1" },
      { day: today, app: "*", minutes: 85, deviceId: "dev-1" },
    ]);
    // Overlapping ActivityEvent for YouTube today (30 min <= 50 min in rollup): must NOT double-count!
    prismaMock.activityEvent.findMany.mockResolvedValue([
      {
        id: "e1",
        childId: "child-1",
        type: "app_usage",
        ts: new Date(today.getTime() + 3_600_000),
        payload: { app: "YouTube", minutes: 30 },
      },
      {
        id: "e2",
        childId: "child-1",
        type: "app_usage",
        ts: new Date(today.getTime() + 7_200_000),
        payload: { app: "YouTube", minutes: 99, live: true }, // live heartbeat ignored
      },
      {
        id: "e3",
        childId: "child-1",
        type: "lock_period",
        ts: new Date(today.getTime() + 10_800_000),
        payload: { reason: "bedtime", minutes: 60 },
      },
    ]);
    prismaMock.socialEvent.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/reports/insights?childId=child-1&days=7",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    const body = res.json();

    // Total: 90 YouTube + 35 Roblox + 20 Khan Academy = 145 (no double-count of e1, live e2 ignored).
    expect(body.totalAppMinutes).toBe(145);
    expect(body.avgDailyMinutes).toBe(Math.round(145 / 7));

    // Category rollups sorted by minutes desc: video (90), games (35), learning (20).
    expect(body.categories.map((c: { category: string; minutes: number }) => [c.category, c.minutes])).toEqual([
      ["video", 90],
      ["games", 35],
      ["learning", 20],
    ]);
    expect(body.categories[0].sharePct).toBe(Math.round((90 / 145) * 100));

    // Flat apps list sorted by minutes desc, carrying dailyLimitMinutes from RuleSet.
    expect(body.apps).toEqual([
      {
        packageId: "com.google.android.youtube",
        name: "YouTube",
        category: "video",
        minutes: 90,
        todayMinutes: 50,
        dailyLimitMinutes: 60,
      },
      {
        packageId: "com.roblox.client",
        name: "Roblox",
        category: "games",
        minutes: 35,
        todayMinutes: 35,
        dailyLimitMinutes: 30,
      },
      {
        packageId: "org.khanacademy.android",
        name: "Khan Academy",
        category: "learning",
        minutes: 20,
        todayMinutes: 0,
        dailyLimitMinutes: null,
      },
    ]);

    // Trend has 7 daily points oldest-first; each point uses weekendLimitMinutes on Sat/Sun else dailyLimitMinutes.
    expect(body.trend).toHaveLength(7);
    expect(body.trend[6].minutes).toBe(85);
    expect(body.trend[5].minutes).toBe(60);
    for (const pt of body.trend) {
      const dow = new Date(`${pt.day}T00:00:00Z`).getUTCDay();
      expect(pt.limitMinutes).toBe(dow === 0 || dow === 6 ? 180 : 120);
    }

    // Daily limit ring reflects today's usage (85) + weekday/weekend limit + bonus (15).
    const todayDow = today.getUTCDay();
    const expectedTodayLimit = todayDow === 0 || todayDow === 6 ? 180 : 120;
    expect(body.limitRings.daily).toEqual({
      usedMinutes: 85,
      limitMinutes: expectedTodayLimit,
      bonusMinutes: 15,
      effectiveLimitMinutes: expectedTodayLimit + 15,
    });

    // Per-app limit rings: only time_limit rules (Roblox 35/30 = 117% before YouTube 50/60 = 83%; blocked TikTok excluded).
    expect(body.limitRings.apps).toEqual([
      {
        packageId: "com.roblox.client",
        name: "Roblox",
        category: "games",
        usedMinutes: 35,
        limitMinutes: 30,
      },
      {
        packageId: "com.google.android.youtube",
        name: "YouTube",
        category: "video",
        usedMinutes: 50,
        limitMinutes: 60,
      },
    ]);

    // Timeline is newest-first: lock_period before app_usage.
    expect(body.timeline.map((t: { id: string }) => t.id)).toEqual(["e3", "e1"]);
    await app.close();
  });

  it("enforces SITE_NAMES_ENABLED=false strictly: zero hosts in timeline or summary, webVisit never queried", async () => {
    const app = await buildApp(reportsRoutes, "/v1/reports");
    const now = Date.now();
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.appUsageDaily.findMany.mockResolvedValue([]);
    prismaMock.deviceApp.findMany.mockResolvedValue([]);
    prismaMock.ruleSet.findUnique.mockResolvedValue(null);
    prismaMock.activityEvent.findMany.mockResolvedValue([
      { id: "u1", childId: "child-1", type: "url", ts: new Date(now - 60_000), payload: { domain: "secret.example", blocked: false } },
      { id: "u2", childId: "child-1", type: "url", ts: new Date(now - 120_000), payload: { domain: "blocked.example", blocked: true } },
      { id: "c1", childId: "child-1", type: "call", ts: new Date(now - 180_000), payload: { number: "+971501234567", durationMinutes: 4 } },
    ]);
    prismaMock.socialEvent.findMany.mockResolvedValue([
      { id: "s1", app: "WhatsApp", severity: "warning", createdAt: new Date(now - 30_000), message: "PRIVATE TEXT" },
    ]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/reports/insights?childId=child-1&days=7",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    const rawText = res.body;
    const body = res.json();

    // Mutant: leak hosts when SITE_NAMES_ENABLED is unset, or leak phone numbers / raw social message text.
    expect(prismaMock.webVisit.findMany).not.toHaveBeenCalled();
    expect(rawText).not.toContain("secret.example");
    expect(rawText).not.toContain("blocked.example");
    expect(rawText).not.toContain("+971501234567");
    expect(rawText).not.toContain("PRIVATE TEXT");
    expect(body.summary.urlVisits).toBe(0);
    expect(body.summary.topBlockedDomains).toEqual([]);
    expect(body.summary.socialConcerns).toBe(1);
    expect(body.summary.calls).toBe(1);
    expect(body.timeline.map((t: { kind: string }) => t.kind)).toEqual(["social", "call"]);
    await app.close();
  });

  it("includes deduplicated WebVisit hosts when SITE_NAMES_ENABLED=true and excludes internal hosts", async () => {
    process.env.SITE_NAMES_ENABLED = "true";
    const app = await buildApp(reportsRoutes, "/v1/reports");
    const ts = new Date(Date.now() - 60_000);
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.appUsageDaily.findMany.mockResolvedValue([]);
    prismaMock.deviceApp.findMany.mockResolvedValue([]);
    prismaMock.ruleSet.findUnique.mockResolvedValue(null);
    prismaMock.activityEvent.findMany.mockResolvedValue([
      { id: "u1", childId: "child-1", type: "url", ts, payload: { domain: "bad.example", blocked: true } },
    ]);
    prismaMock.webVisit.findMany.mockResolvedValue([
      { id: "w1", ts, domain: "bad.example", blocked: true }, // same minute+host+blocked -> deduped
      { id: "w2", ts: new Date(ts.getTime() - 120_000), domain: "khanacademy.org", blocked: false },
      { id: "w3", ts: new Date(ts.getTime() - 180_000), domain: "forcesafesearch.google.com", blocked: false },
    ]);
    prismaMock.socialEvent.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/reports/insights?childId=child-1&days=7",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.summary.urlVisits).toBe(1);
    expect(body.summary.topBlockedDomains).toEqual([{ domain: "bad.example", count: 1 }]);
    expect(body.timeline.map((t: { kind: string; title: string }) => [t.kind, t.title])).toEqual([
      ["blocked_web", "bad.example"],
      ["web", "khanacademy.org"],
    ]);
    await app.close();
  });

  it("gives a guardian without social permission the sums, and none of the single rows", async () => {
    process.env.SITE_NAMES_ENABLED = "true";
    const app = await buildApp(reportsRoutes, "/v1/reports");
    const now = Date.now();
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.parent.findUnique.mockResolvedValue({
      id: "guard-1",
      familyId: "fam-1",
      role: "guardian",
      permissions: ["location"],
    });
    prismaMock.appUsageDaily.findMany.mockResolvedValue([]);
    prismaMock.deviceApp.findMany.mockResolvedValue([]);
    prismaMock.ruleSet.findUnique.mockResolvedValue(null);
    prismaMock.activityEvent.findMany.mockResolvedValue([
      { id: "a1", childId: "child-1", type: "app_usage", ts: new Date(now - 60_000), payload: { app: "YouTube", minutes: 25 } },
      { id: "u1", childId: "child-1", type: "url", ts: new Date(now - 120_000), payload: { domain: "tiktok.com", blocked: true } },
      { id: "l1", childId: "child-1", type: "lock_period", ts: new Date(now - 150_000), payload: { minutes: 5 } },
      { id: "c1", childId: "child-1", type: "call", ts: new Date(now - 180_000), payload: {} },
      { id: "m1", childId: "child-1", type: "sms", ts: new Date(now - 240_000), payload: {} },
    ]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/reports/insights?childId=child-1&days=7",
      headers: authHeader(app, "fam-1", "guard-1"),
    });
    expect(res.statusCode).toBe(200);
    const body = res.json();

    // Mutant: query webVisit/socialEvent or include topBlockedDomains/social timeline for a guardian lacking `social`.
    expect(prismaMock.webVisit.findMany).not.toHaveBeenCalled();
    expect(prismaMock.socialEvent.findMany).not.toHaveBeenCalled();
    expect("topBlockedDomains" in body.summary).toBe(false);
    expect(body.summary.urlVisits).toBe(0);
    expect(body.summary.socialConcerns).toBe(0);
    expect(body.summary.calls).toBe(0);
    expect(body.summary.sms).toBe(0);
    // Mutant: leave app or lock rows in: `/reports/activity` refuses this reader the same rows (ADR-0014, decision 2).
    expect(body.timeline).toEqual([]);
    expect(body.timelineWithheld).toBe(true);
    expect(body.totalAppMinutes).toBe(25);
    await app.close();
  });

  it("preserves distinct package identities and limits when two apps share the same display name (Codex #1315 finding 1)", async () => {
    const app = await buildApp(reportsRoutes, "/v1/reports");
    const now = new Date();
    const today = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate()));

    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.deviceApp.findMany.mockResolvedValue([
      { packageId: "com.acme.reader.one", label: "Reader" },
      { packageId: "com.acme.reader.two", label: "Reader" },
    ]);
    prismaMock.ruleSet.findUnique.mockResolvedValue({
      childId: "child-1",
      dailyLimitMinutes: 120,
      weekendLimitMinutes: 180,
      bonusMinutesToday: 0,
      appRules: [
        { packageId: "com.acme.reader.one", appName: "Reader", action: "time_limit", dailyLimitMinutes: 15 },
        { packageId: "com.acme.reader.two", appName: "Reader", action: "time_limit", dailyLimitMinutes: 40 },
      ],
    });
    prismaMock.appUsageDaily.findMany.mockResolvedValue([
      { day: today, app: "com.acme.reader.one", minutes: 10, deviceId: "dev-1" },
      { day: today, app: "com.acme.reader.two", minutes: 20, deviceId: "dev-1" },
    ]);
    // Ambiguous legacy label "Reader" matches 2 packages so it must NOT silently merge into either package.
    prismaMock.activityEvent.findMany.mockResolvedValue([
      {
        id: "legacy-ambiguous",
        childId: "child-1",
        type: "app_usage",
        ts: new Date(today.getTime() + 1_800_000),
        payload: { app: "Reader", minutes: 5 },
      },
    ]);
    prismaMock.socialEvent.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/reports/insights?childId=child-1&days=7",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    const body = res.json();

    // Mutant: key by lowercased display name -> collapses both packages into one 30-min entry with 40-min limit.
    const byPkg = new Map<string, { name: string; minutes: number; dailyLimitMinutes: number | null }>(
      body.apps.map((a: { packageId: string; name: string; minutes: number; dailyLimitMinutes: number | null }) => [a.packageId, a]),
    );
    expect(byPkg.get("com.acme.reader.one")).toMatchObject({
      packageId: "com.acme.reader.one",
      name: "Reader",
      minutes: 10,
      todayMinutes: 10,
      dailyLimitMinutes: 15,
    });
    expect(byPkg.get("com.acme.reader.two")).toMatchObject({
      packageId: "com.acme.reader.two",
      name: "Reader",
      minutes: 20,
      todayMinutes: 20,
      dailyLimitMinutes: 40,
    });
    // Ambiguous legacy label stays separate rather than corrupting either package.
    expect(byPkg.get("Reader")).toMatchObject({
      packageId: "Reader",
      name: "Reader",
      minutes: 5,
      dailyLimitMinutes: null,
    });
    expect(body.limitRings.apps).toEqual([
      {
        packageId: "com.acme.reader.one",
        name: "Reader",
        category: "other",
        usedMinutes: 10,
        limitMinutes: 15,
      },
      {
        packageId: "com.acme.reader.two",
        name: "Reader",
        category: "other",
        usedMinutes: 20,
        limitMinutes: 40,
      },
    ]);
    await app.close();
  });

  it("reconciles per (app, UTC day) so disjoint rollup and ActivityEvent days sum instead of dropping a day (Codex #1315 finding 2)", async () => {
    const app = await buildApp(reportsRoutes, "/v1/reports");
    const now = new Date();
    const today = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate()));
    const yesterday = new Date(today.getTime() - 86_400_000);

    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.deviceApp.findMany.mockResolvedValue([
      { packageId: "com.google.android.youtube", label: "YouTube" },
    ]);
    prismaMock.ruleSet.findUnique.mockResolvedValue(null);
    // Today only in AppUsageDaily (40 min); yesterday only in ActivityEvent (30 min).
    prismaMock.appUsageDaily.findMany.mockResolvedValue([
      { day: today, app: "com.google.android.youtube", minutes: 40, deviceId: "dev-1" },
    ]);
    prismaMock.activityEvent.findMany.mockResolvedValue([
      {
        id: "yt-yesterday",
        childId: "child-1",
        type: "app_usage",
        ts: new Date(yesterday.getTime() + 3_600_000),
        payload: { app: "YouTube", minutes: 30 },
      },
    ]);
    prismaMock.socialEvent.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/reports/insights?childId=child-1&days=7",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    const body = res.json();

    // Mutant: take Math.max over whole-window sums -> returns 40 min instead of 70 min.
    expect(body.totalAppMinutes).toBe(70);
    expect(body.apps).toEqual([
      {
        packageId: "com.google.android.youtube",
        name: "YouTube",
        category: "video",
        minutes: 70,
        todayMinutes: 40,
        dailyLimitMinutes: null,
      },
    ]);
    expect(body.trend[5].minutes).toBe(30);
    expect(body.trend[6].minutes).toBe(40);
    await app.close();
  });

  it("excludes severity=info socialEvent rows from both socialConcerns count and timeline using the shared where (#2518)", async () => {
    const app = await buildApp(reportsRoutes, "/v1/reports");
    const now = new Date();
    const today = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate()));

    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.deviceApp.findMany.mockResolvedValue([]);
    prismaMock.ruleSet.findUnique.mockResolvedValue(null);
    prismaMock.appUsageDaily.findMany.mockResolvedValue([]);
    prismaMock.activityEvent.findMany.mockResolvedValue([]);

    // Case 1: one harmless `info` search row + one `warning` row -> count is 1 and timeline contains only the warning row.
    // Mutant: remove `severity: { not: "info" }` from `socialConcernWhere` or drop the in-memory filter -> returns 2 and leaks info row into timeline.
    prismaMock.socialEvent.findMany.mockResolvedValue([
      { id: "soc-info", app: "youtube", severity: "info", createdAt: new Date(today.getTime() + 1_000) },
      { id: "soc-warn", app: "whatsapp", severity: "warning", createdAt: new Date(today.getTime() + 2_000) },
    ]);

    const mixedRes = await app.inject({
      method: "GET",
      url: "/v1/reports/insights?childId=child-1&days=7",
      headers: authHeader(app),
    });
    expect(mixedRes.statusCode).toBe(200);
    const mixed = mixedRes.json();
    expect(prismaMock.socialEvent.findMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: expect.objectContaining({
          childId: "child-1",
          severity: { not: "info" },
        }),
      }),
    );
    expect(mixed.summary.socialConcerns).toBe(1);
    const mixedSocialTimeline = mixed.timeline.filter((item: { kind: string }) => item.kind === "social");
    expect(mixedSocialTimeline).toHaveLength(1);
    expect(mixedSocialTimeline[0]).toMatchObject({ id: "soc-soc-warn", severity: "warning" });

    // Case 2: only a harmless `info` row -> socialConcerns is 0 (rendered as "none" in Parent app) and timeline has no social row.
    prismaMock.socialEvent.findMany.mockResolvedValue([
      { id: "soc-info-only", app: "google", severity: "info", createdAt: new Date(today.getTime() + 3_000) },
    ]);

    const infoOnlyRes = await app.inject({
      method: "GET",
      url: "/v1/reports/insights?childId=child-1&days=7",
      headers: authHeader(app),
    });
    expect(infoOnlyRes.statusCode).toBe(200);
    const infoOnly = infoOnlyRes.json();
    expect(infoOnly.summary.socialConcerns).toBe(0);
    expect(infoOnly.timeline.filter((item: { kind: string }) => item.kind === "social")).toEqual([]);

    // Summary route shares the exact same `severity: { not: "info" }` where clause.
    prismaMock.socialEvent.count.mockResolvedValue(1);
    const summaryRes = await app.inject({
      method: "GET",
      url: "/v1/reports/summary?childId=child-1&days=7",
      headers: authHeader(app),
    });
    expect(summaryRes.statusCode).toBe(200);
    expect(prismaMock.socialEvent.count).toHaveBeenCalledWith(
      expect.objectContaining({
        where: expect.objectContaining({
          childId: "child-1",
          severity: { not: "info" },
        }),
      }),
    );

    await app.close();
  });

  it("omits home-screen launchers from Time by app, categories, and timeline while keeping total daily minutes unchanged (#2518)", async () => {
    // Unit check across OEM, AOSP, third-party, and generic launchers vs real child apps.
    for (const launcher of [
      "com.sec.android.app.launcher",
      "com.sec.android.app.easylauncher",
      "com.google.android.apps.nexuslauncher",
      "com.android.launcher3",
      "com.miui.home",
      "com.mi.android.globallauncher",
      "com.huawei.android.launcher",
      "com.hihonor.android.launcher",
      "com.oppo.launcher",
      "com.oneplus.launcher",
      "com.realme.launcher",
      "com.bbk.launcher2",
      "com.motorola.launcher3",
      "com.sonyericsson.home",
      "com.teslacoilsw.launcher",
      "app.lawnchair",
      "com.vendor.oemlauncher3",
    ]) {
      expect(isHomeScreenLauncher(launcher)).toBe(true);
    }
    for (const realApp of [
      "com.google.android.youtube",
      "com.roblox.client",
      "com.whatsapp",
      "com.android.chrome",
      "com.mojang.minecraftpe",
      "com.epicgames.launcher",
    ]) {
      expect(isHomeScreenLauncher(realApp)).toBe(false);
    }

    const app = await buildApp(reportsRoutes, "/v1/reports");
    const now = new Date();
    const today = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate()));

    prismaMock.child.findUnique.mockResolvedValue({
      ...CHILD,
      family: { timezone: "UTC" },
      devices: [{ id: "dev-1", platform: "android", status: "online", lastSeen: now }],
    });
    prismaMock.deviceCommand.findMany.mockResolvedValue([]);
    prismaMock.deviceApp.findMany.mockResolvedValue([
      { packageId: "com.google.android.youtube", label: "YouTube" },
      { packageId: "com.sec.android.app.launcher", label: "One UI Home" },
      { packageId: "com.google.android.apps.nexuslauncher", label: "Pixel Launcher" },
      { packageId: "com.miui.home", label: "System launcher" },
    ]);
    prismaMock.ruleSet.findUnique.mockResolvedValue(null);
    prismaMock.appUsageDaily.findMany.mockResolvedValue([
      { day: today, app: "com.google.android.youtube", minutes: 40, deviceId: "dev-1" },
      { day: today, app: "com.sec.android.app.launcher", minutes: 1, deviceId: "dev-1" },
      { day: today, app: "com.google.android.apps.nexuslauncher", minutes: 2, deviceId: "dev-1" },
      { day: today, app: "com.miui.home", minutes: 1, deviceId: "dev-1" },
      { day: today, app: "*", minutes: 44, deviceId: "dev-1" },
    ]);
    prismaMock.activityEvent.findMany.mockResolvedValue([
      {
        id: "ev-launcher",
        childId: "child-1",
        type: "app_usage",
        ts: new Date(today.getTime() + 1_000),
        payload: { app: "com.sec.android.app.launcher", minutes: 1 },
      },
      {
        id: "ev-yt",
        childId: "child-1",
        type: "app_usage",
        ts: new Date(today.getTime() + 2_000),
        payload: { app: "com.google.android.youtube", minutes: 20 },
      },
    ]);
    prismaMock.socialEvent.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/reports/insights?childId=child-1&days=7",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    const body = res.json();

    // Mutant: omit `isHomeScreenLauncher` filter -> leaks launchers into `apps`, `categories`, and `timeline`.
    expect(body.apps).toEqual([
      {
        packageId: "com.google.android.youtube",
        name: "YouTube",
        category: "video",
        minutes: 40,
        todayMinutes: 40,
        dailyLimitMinutes: null,
      },
    ]);
    expect(body.categories.map((c: { category: string }) => c.category)).toEqual(["video"]);
    expect(
      body.timeline.filter((item: { kind: string; title: string }) => item.kind === "app_usage").map((i: { title: string }) => i.title),
    ).toEqual(["YouTube"]);

    // Measured daily totals remain untouched (44 min including the launcher time measured by the OS).
    expect(body.totalAppMinutes).toBe(44);
    expect(body.summary.totalAppMinutes).toBe(44);
    expect(body.trend[6].minutes).toBe(44);
    expect(body.limitRings.daily.usedMinutes).toBe(44);

    // Summary `topApps` also leaves out launchers while keeping `totalAppMinutes` unchanged.
    prismaMock.socialEvent.count.mockResolvedValue(0);
    const summaryRes = await app.inject({
      method: "GET",
      url: "/v1/reports/summary?childId=child-1&days=7",
      headers: authHeader(app),
    });
    expect(summaryRes.statusCode).toBe(200);
    const summary = summaryRes.json();
    expect(summary.totalAppMinutes).toBe(44);
    expect(summary.topApps).toEqual([{ name: "YouTube", minutes: 40 }]);

    await app.close();
  });

  // #2518 (Codex regression check): launcher exclusion runs on package IDs BEFORE grouping by display name,
  // so an ordinary app sharing a label like "Home" with a phone launcher keeps its 17 min while total stays 18.
  // Mutant: filter display names after grouping -> drops ordinary "Home" app (topApps becomes []).
  for (const mode of ["daily_only", "events_only", "both"] as const) {
    it(`#2518 preserves an ordinary app sharing the "Home" label with a launcher in /summary (${mode})`, async () => {
      const app = await buildApp(reportsRoutes, "/v1/reports");
      const now = new Date();
      const today = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate()));

      prismaMock.child.findUnique.mockResolvedValue({
        ...CHILD,
        family: { timezone: "UTC" },
        devices: [{ id: "dev-1", platform: "android", status: "online", lastSeen: now }],
      });
      prismaMock.deviceApp.findMany.mockResolvedValue([
        { packageId: "com.sec.android.app.launcher", label: "Home" },
        { packageId: "com.example.smarthome", label: "Home" },
      ]);
      prismaMock.ruleSet.findUnique.mockResolvedValue(null);
      prismaMock.socialEvent.count.mockResolvedValue(0);
      prismaMock.appUsageDaily.findMany.mockResolvedValue(
        mode === "events_only"
          ? []
          : [
              { day: today, app: "com.sec.android.app.launcher", minutes: 1, deviceId: "dev-1" },
              { day: today, app: "com.example.smarthome", minutes: 17, deviceId: "dev-1" },
            ],
      );
      prismaMock.activityEvent.findMany.mockResolvedValue(
        mode === "daily_only"
          ? []
          : [
              {
                id: "ev-launcher-home",
                childId: "child-1",
                type: "app_usage",
                ts: new Date(today.getTime() + 1_000),
                payload: { app: "com.sec.android.app.launcher", minutes: 1 },
              },
              {
                id: "ev-ordinary-home",
                childId: "child-1",
                type: "app_usage",
                ts: new Date(today.getTime() + 2_000),
                payload: { app: "com.example.smarthome", minutes: 17 },
              },
            ],
      );

      const summaryRes = await app.inject({
        method: "GET",
        url: "/v1/reports/summary?childId=child-1&days=7",
        headers: authHeader(app),
      });
      expect(summaryRes.statusCode).toBe(200);
      const summary = summaryRes.json();
      expect(summary.totalAppMinutes).toBe(18);
      expect(summary.topApps).toEqual([{ name: "Home", minutes: 17 }]);

      await app.close();
    });
  }
});
