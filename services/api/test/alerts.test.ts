import { beforeEach, describe, expect, it, vi } from "vitest";
import { createHmac } from "node:crypto";
import { signV2 } from "../src/lib/internalAuth.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { ringAlertFields } from "../src/lib/alerts.js";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

/** #1562: the generic ack is an atomic transition then a re-read; requireFamily's lookup includes `child`. */
function mockAckedRow(acked: unknown) {
  const before = prismaMock.alert.findUnique.getMockImplementation();
  prismaMock.alert.findUnique.mockImplementation((async (args: { include?: { child?: boolean } }) =>
    args?.include?.child ? before?.(args as never) : acked) as never);
}


vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const SECRET = "test-internal-secret";
const CHILD = { id: "child-1", familyId: "fam-1" };

const sign = (raw: string) => createHmac("sha256", SECRET).update(raw).digest("hex");

describe("alerts routes", () => {
  beforeEach(() => {
    resetPrismaMock();
    process.env.INTERNAL_HMAC_SECRET = SECRET;
  });

  it("lists alerts in the {items, meta} envelope scoped to the family", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.alert.count.mockResolvedValue(7);
    const providerOutcomes = { own: { status: "scored", model: "v9b", flagged: true,
      flagged_categories: ["self_harm"], categories: { self_harm: 0.41 } } };
    prismaMock.alert.findMany.mockResolvedValue([{ id: "a1", metadata: { providerOutcomes } }, { id: "a2" }]);

    const res = await app.inject({ method: "GET", url: "/v1/alerts?page=1&limit=2", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().items[0].metadata.providerOutcomes).toEqual(providerOutcomes);
    expect(prismaMock.alert.findMany).toHaveBeenCalledWith(expect.objectContaining({
      where: { familyId: "fam-1", heldDuringSetup: false, NOT: { category: "suggestive_site" } },
    }));
    const body = res.json();
    expect(body.items).toHaveLength(2);
    expect(body.meta).toEqual({ total: 7, page: 1, limit: 2 });
    await app.close();
  });

  it("rejects an internal alert without a valid HMAC signature (401)", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);

    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "x-familyshield-signature": "deadbeef" },
      payload: { childId: CHILD.id, severity: "info", category: "sos", title: "t", body: "b" },
    });
    expect(res.statusCode).toBe(401);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("persists and publishes a validly-signed internal alert (201)", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockResolvedValue({ id: "a-new", category: "grooming" });

    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "critical",
      category: "grooming",
      title: "t",
      body: "b",
      metadata: {
        src: "ai",
        pushDeliveryId: "producer-fixture",
        pushDeliverySeq: 1,
        pushDeliveries: [],
        eventNotices: [{ eventId: "forged" }],
        summaryGroupedInto: "producer-fixture",
      },
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: {
        "content-type": "application/json",
        ...signV2(SECRET, raw, { caller: "ai-engine" }),
      },
      payload: raw,
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({
          childId: CHILD.id,
          category: "grooming",
          metadata: { src: "ai", bodyKey: "alertBodyGrooming", bodyParams: {} },
        }),
      }),
    );
    // The alert must be published on the family's realtime channel.
    const publishes = MockRedis.instances.flatMap((r) => r.publish.mock.calls);
    expect(publishes.some(([channel, msg]) =>
      channel === "family:fam-1:events" && JSON.parse(msg as string).type === "alert",
    )).toBe(true);
    await app.close();
  });

  it("#1066 B: accepts the additive app_first_used category and still rejects an unknown one", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "a-first-use", ...data }));

    const payload = {
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "info",
      category: "app_first_used",
      title: "New app used for the first time",
      body: "Maps was opened for the first time on this device",
      metadata: { packageId: "com.example.maps", appName: "Maps" },
    };
    const raw = JSON.stringify(payload);
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: {
        "content-type": "application/json",
        ...signV2(SECRET, raw, { caller: "ai-engine" }),
      },
      payload: raw,
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledWith(
      expect.objectContaining({ data: expect.objectContaining({ category: "app_first_used" }) }),
    );

    // Control: the internal schema is still an enum, so a typo cannot create a category no screen renders.
    const typo = JSON.stringify({ ...payload, category: "app_first_used_" });
    const rejected = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: {
        "content-type": "application/json",
        ...signV2(SECRET, typo, { caller: "ai-engine" }),
      },
      payload: typo,
    });
    expect(rejected.statusCode).toBe(400);
    await app.close();
  });

  // #1066 E, Neon's adcfca98 finding 1: the phone cannot set bodyKey (raiseAlert strips a caller-supplied one),
  // so without a server-owned key every locale rendered the agent's English. These rows pin the server's choice,
  // including the Bureau's "never the package id" rule, which older agents and label-less APKs both break.
  it("#1066 E: owns the app-alert body key, named or NoName, and never passes a package id as the app", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "a-app", ...data }));

    const post = async (payload: Record<string, unknown>) => {
      const raw = JSON.stringify(payload);
      const res = await app.inject({
        method: "POST",
        url: "/v1/alerts/internal",
        headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
        payload: raw,
      });
      expect(res.statusCode).toBe(201);
      const call = prismaMock.alert.create.mock.calls.at(-1)?.[0] as { data: { metadata: Record<string, unknown> } };
      return call.data.metadata;
    };

    const base = {
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "info",
      title: "New app",
      body: "agent English",
    };

    const firstUse = await post({
      ...base,
      category: "app_first_used",
      metadata: { packageId: "com.example.maps", appName: "Maps" },
    });
    expect(firstUse.bodyKey).toBe("alertBodyAppFirstUsed");
    expect(firstUse.bodyParams).toEqual({ app: "Maps" });

    const firstUseNoLabel = await post({
      ...base,
      category: "app_first_used",
      metadata: { packageId: "com.example.maps", appName: "com.example.maps" },
    });
    expect(firstUseNoLabel.bodyKey).toBe("alertBodyAppFirstUsedNoName");
    expect(firstUseNoLabel.bodyParams).toEqual({});

    const firstUseEmpty = await post({
      ...base,
      category: "app_first_used",
      metadata: { packageId: "com.example.maps" },
    });
    expect(firstUseEmpty.bodyKey).toBe("alertBodyAppFirstUsedNoName");

    const installed = await post({
      ...base,
      category: "install_request",
      metadata: { packageId: "com.example.maps", appName: "Maps" },
    });
    expect(installed.bodyKey).toBe("alertBodyAppInstalled");
    expect(installed.bodyParams).toEqual({ app: "Maps" });

    const installedNoLabel = await post({
      ...base,
      category: "install_request",
      metadata: { packageId: "com.example.maps", appName: "com.example.maps" },
    });
    expect(installedNoLabel.bodyKey).toBe("alertBodyInstallNoName");
    expect(installedNoLabel.bodyParams).toEqual({});

    // Other categories receive the server-owned #1148 default; app metadata cannot replace it.
    const grooming = await post({
      ...base,
      category: "grooming",
      metadata: { packageId: "com.example.maps", appName: "Maps" },
    });
    expect(grooming.bodyKey).toBe("alertBodyGrooming");

    await app.close();
  });

  it("redacts a web_threat to a hostless count while the site-name flag is off (Fable blocker B)", async () => {
    delete process.env.SITE_NAMES_ENABLED;
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "a-redacted", ...data }));

    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "info",
      category: "web_threat",
      title: "Blocked site opened: tiktok.com",
      body: "Your child tried to open tiktok.com.",
      metadata: { domain: "tiktok.com", host: "tiktok.com", url: "tiktok.com", site: "tiktok.com", reason: "blocked_domain:tiktok.com" },
      dedupeKey: "domain:tiktok.com:2026-11-16",
      attemptCount: 2,
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });
    expect(res.statusCode).toBe(201);
    const stored = (prismaMock.alert.create.mock.calls[0][0] as { data: Record<string, unknown> }).data;
    // #1222: the run key replaces the per-day key; neither it nor the metadata names a site.
    const meta = stored.metadata as Record<string, unknown>;
    expect(meta).toMatchObject({ reason: "blocked_domain", day: expect.stringMatching(/^\d{4}-\d{2}-\d{2}$/) });
    for (const k of ["domain", "host", "url", "site"]) expect(meta).not.toHaveProperty(k);
    expect(stored.dedupeKey).toMatch(/^grp:web::\d{4}-\d{2}-\d{2}:\d+$/);
    expect(JSON.stringify(stored)).not.toContain("tiktok");
    // No client text either: a title or body could carry the name.
    expect(stored.title).toBe("Blocked site");
    expect(stored.body).toBe(
      "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
    );
    await app.close();
  });

  it("keeps the host on a web_threat while the site-name flag is on", async () => {
    process.env.SITE_NAMES_ENABLED = "true";
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "a-host", ...data }));

    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "info",
      category: "web_threat",
      title: "Blocked site opened",
      body: "Your child tried to open a blocked site.",
      metadata: { domain: "tiktok.com", reason: "blocked_domain:tiktok.com" },
      dedupeKey: "domain:tiktok.com:2026-11-16",
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });
    expect(res.statusCode).toBe(201);
    const stored = (prismaMock.alert.create.mock.calls[0][0] as { data: Record<string, unknown> }).data;
    expect(stored.metadata).toMatchObject({ domain: "tiktok.com", reason: "blocked_domain:tiktok.com" });
    expect(stored.dedupeKey).toMatch(/^grp:web:tiktok\.com:\d{4}-\d{2}-\d{2}:\d+$/);
    delete process.env.SITE_NAMES_ENABLED;
    await app.close();
  });

  it("keeps bare domain (without path/query) on a web_threat when only BLOCKED_SITE_NAMES_ENABLED is on", async () => {
    delete process.env.SITE_NAMES_ENABLED;
    process.env.BLOCKED_SITE_NAMES_ENABLED = "true";
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "a-blocked-only", ...data }));

    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "warning",
      category: "web_threat",
      title: "Blocked website: https://TikTok.com/secret/video?token=99",
      body: "https://TikTok.com/secret/video?token=99 (category: social)",
      metadata: {
        domain: "https://TikTok.com/secret/video?token=99",
        url: "https://TikTok.com/secret/video?token=99",
        host: "tiktok.com",
        reason: "blocked_domain:https://TikTok.com/secret/video?token=99",
      },
      dedupeKey: "web:https://tiktok.com/secret/video:2026-12-24",
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });
    delete process.env.BLOCKED_SITE_NAMES_ENABLED;
    expect(res.statusCode).toBe(201);
    const stored = (prismaMock.alert.create.mock.calls[0][0] as { data: Record<string, unknown> }).data;
    // Mutant: passing client title/body/url through or skipping hostOf leaks path/query into the alert row.
    expect(stored.title).toBe("Blocked site");
    expect(stored.body).toBe(
      "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
    );
    expect(stored.dedupeKey).toMatch(/^grp:web:tiktok\.com:\d{4}-\d{2}-\d{2}:\d+$/);
    const meta = stored.metadata as Record<string, unknown>;
    expect(meta).toMatchObject({ domain: "tiktok.com", reason: "blocked_domain:tiktok.com" });
    for (const k of ["url", "host", "site"]) expect(meta).not.toHaveProperty(k);
    expect(JSON.stringify(stored)).not.toContain("secret");
    expect(JSON.stringify(stored)).not.toContain("token=99");
    await app.close();
  });

  it("redacts excluded hosts on a web_threat even when BLOCKED_SITE_NAMES_ENABLED is on", async () => {
    delete process.env.SITE_NAMES_ENABLED;
    process.env.BLOCKED_SITE_NAMES_ENABLED = "true";
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "a-excl", ...data }));

    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "info",
      category: "web_threat",
      title: "Blocked site opened",
      body: "Your child tried to open a blocked site.",
      metadata: { domain: "api.osratech.com", reason: "blocked_domain:api.osratech.com" },
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });
    delete process.env.BLOCKED_SITE_NAMES_ENABLED;
    expect(res.statusCode).toBe(201);
    const stored = (prismaMock.alert.create.mock.calls[0][0] as { data: Record<string, unknown> }).data;
    expect(stored.dedupeKey).toMatch(/^grp:web::\d{4}-\d{2}-\d{2}:\d+$/);
    expect(JSON.stringify(stored)).not.toContain("osratech.com");
    await app.close();
  });

  it("device-signed metadata cannot supply localized copy or server model attribution", async () => {
    // The phone's reserved fields are stripped, then the server derives its own category key. Putting the old
    // `return input.metadata` back would retain the forged search key and fail this row (Fable's n13).
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "a-smuggle", ...data }));

    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "critical",
      category: "tamper",
      title: "t",
      body: "b",
      metadata: { src: "ai", bodyKey: "alertBodySearchFlagged", bodyParams: { engine: "forged" }, providerOutcomes: { own: { flagged: true } } },
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });
    expect(res.statusCode).toBe(201);

    const stored = (prismaMock.alert.create.mock.calls[0][0] as { data: { metadata: Record<string, unknown> } }).data.metadata;
    expect(stored).toEqual({ src: "ai", bodyKey: "alertBodyTamper", bodyParams: {} });
    await app.close();
  });

  it("acknowledges an alert", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.alert.findUnique.mockResolvedValue({ id: "a1", child: { familyId: "fam-1" } });
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    mockAckedRow({ id: "a1", acknowledged: true });

    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/a1/ack",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    expect(res.json().alert.acknowledged).toBe(true);
    await app.close();
  });

  /**
   * Issue #252: a malformed or empty JSON body must be the caller's error (400), not ours (500).
   * The raw-body parser used to hand Fastify a `JSON.parse` error with no status code, so both cases
   * came back as server faults.
   */
  describe("body parsing (issue #252)", () => {
    it("answers an empty JSON body with 400, not 500", async () => {
      const app = await buildApp(alertsRoutes, "/v1/alerts");
      prismaMock.alert.findUnique.mockResolvedValue({ id: "a1", child: { familyId: "fam-1" } });
      const res = await app.inject({
        method: "POST",
        url: "/v1/alerts/a1/ack",
        headers: { ...authHeader(app), "content-type": "application/json" },
        payload: "",
      });
      expect(res.statusCode).toBe(400);
      await app.close();
    });

    it("answers a malformed JSON body with 400, not 500", async () => {
      const app = await buildApp(alertsRoutes, "/v1/alerts");
      prismaMock.alert.findUnique.mockResolvedValue({ id: "a1", child: { familyId: "fam-1" } });
      const res = await app.inject({
        method: "POST",
        url: "/v1/alerts/a1/ack",
        headers: { ...authHeader(app), "content-type": "application/json" },
        payload: "{bad",
      });
      expect(res.statusCode).toBe(400);
      await app.close();
    });

    it("still accepts a valid JSON body", async () => {
      const app = await buildApp(alertsRoutes, "/v1/alerts");
      prismaMock.alert.findUnique.mockResolvedValue({ id: "a1", child: { familyId: "fam-1" } });
      prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
      mockAckedRow({ id: "a1", acknowledged: true });
      const res = await app.inject({
        method: "POST",
        url: "/v1/alerts/a1/ack",
        headers: { ...authHeader(app), "content-type": "application/json" },
        payload: JSON.stringify({ acknowledged: true }),
      });
      expect(res.statusCode).toBe(200);
      await app.close();
    });
  });

  /** Issue #225 bug 1: the receiver's alert and the worker retry share a dedupe key. */
  it("returns 200 and creates no second row for a duplicate dedupeKey", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    const existing = { id: "a-admin-1", category: "tamper" };
    prismaMock.alert.findFirst
      .mockResolvedValueOnce(null) // first POST: key not seen
      .mockResolvedValueOnce(existing); // second POST: key already stored
    prismaMock.alert.create.mockResolvedValue(existing);

    const payload = {
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "critical",
      category: "tamper",
      title: "Device admin was removed",
      body: "b",
      dedupeKey: "dev-1|device_admin_removed|1700000000000",
    };
    const post = () => {
      const raw = JSON.stringify(payload);
      return app.inject({
        method: "POST",
        url: "/v1/alerts/internal",
        headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
        payload: raw,
      });
    };

    const first = await post();
    const retry = await post();

    expect(first.statusCode).toBe(201);
    expect(retry.statusCode).toBe(200);
    expect(retry.json().alert.id).toBe(existing.id);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    expect(prismaMock.alert.create).toHaveBeenCalledWith(
      expect.objectContaining({ data: expect.objectContaining({ dedupeKey: payload.dedupeKey }) }),
    );
    await app.close();
  });

  /** The two workers can race past the pre-check; the partial unique index must still answer 200. */
  it("treats a unique-index collision on dedupeKey as a successful retry", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    const existing = { id: "a-admin-2", category: "tamper" };
    prismaMock.alert.findFirst
      .mockResolvedValueOnce(null) // both workers pass the pre-check
      .mockResolvedValueOnce(existing); // then lose the insert race and read the winner
    prismaMock.alert.create.mockRejectedValue(
      Object.assign(new Error("Unique constraint failed"), { code: "P2002" }),
    );

    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "critical",
      category: "tamper",
      title: "Device admin was removed",
      body: "b",
      dedupeKey: "dev-1|device_admin_removed|1700000000001",
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });

    expect(res.statusCode).toBe(200);
    expect(res.json().alert.id).toBe(existing.id);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    await app.close();
  });

  /**
   * Issue #227: a repeated attempt inside the same 5-minute window is not a second alert. The
   * repeat carries the aggregate count and updates the row that already exists; the parent is not
   * pushed again. This is deliberately not the #225 rule — that key names one event, this key names
   * one window whose count grows.
   */
  it("updates the existing row's attempt count instead of creating a second row", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    const firstRow = { id: "a-guard-1", category: "tamper", attemptCount: 1, body: "opened" };
    const updated = { ...firstRow, attemptCount: 2, body: "2 attempts" };
    prismaMock.alert.findFirst
      .mockResolvedValueOnce(null) // attempt 1: the window's first alert
      .mockResolvedValueOnce(firstRow); // attempt 2: same window, new count
    prismaMock.alert.create.mockResolvedValue(firstRow);
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.alert.findUnique.mockResolvedValue(updated);

    const payload = {
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "critical",
      category: "tamper",
      title: "Someone tried to remove protection",
      body: "opened",
      dedupeKey: "dev-1|protection_screen_opened|1700000000000",
      attemptCount: 1,
    };
    const post = (attemptCount: number, body: string) => {
      const raw = JSON.stringify({ ...payload, attemptCount, body });
      return app.inject({
        method: "POST",
        url: "/v1/alerts/internal",
        headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
        payload: raw,
      });
    };

    const first = await post(1, "opened");
    const repeat = await post(2, "2 attempts");

    expect(first.statusCode).toBe(201);
    expect(repeat.statusCode).toBe(200);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    expect(prismaMock.alert.update).not.toHaveBeenCalled();
    expect(prismaMock.alert.updateMany).toHaveBeenCalledTimes(1);
    expect(prismaMock.alert.updateMany).toHaveBeenCalledWith({
      where: { id: firstRow.id, attemptCount: { lt: 2 } },
      data: expect.objectContaining({ attemptCount: 2, body: "2 attempts" }),
    });
    expect(repeat.json().alert.attemptCount).toBe(2);
    // An aggregate update is not a new page: push fan-out must not run a second time.
    expect(prismaMock.parentPushToken.findMany).not.toHaveBeenCalled();
    await app.close();
  });

  it("a higher count re-opens an acknowledged alert without paging again (#227 D2)", async () => {
    // Claude's D2: acknowledging "5 attempts" and then seeing no badge meant the parent never learned
    // the child kept trying. A higher count marks the row unread; it still must not push.
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    const acknowledgedRow = { id: "a-guard-ack", category: "tamper", attemptCount: 5, acknowledged: true };
    const reopened = { ...acknowledgedRow, attemptCount: 6, acknowledged: false };
    prismaMock.alert.findFirst.mockResolvedValue(acknowledgedRow);
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.alert.findUnique.mockResolvedValue(reopened);

    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "critical",
      category: "tamper",
      title: "Someone tried to remove protection",
      body: "6 attempts",
      dedupeKey: "dev-1|protection_screen_opened|1700000000000",
      attemptCount: 6,
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });

    expect(res.statusCode).toBe(200);
    expect(prismaMock.alert.updateMany).toHaveBeenCalledWith({
      where: { id: acknowledgedRow.id, attemptCount: { lt: 6 } },
      data: expect.objectContaining({ attemptCount: 6, acknowledged: false }),
    });
    expect(res.json().alert.acknowledged).toBe(false);
    expect(prismaMock.parentPushToken.findMany).not.toHaveBeenCalled();
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("an equal or lower count leaves acknowledgement alone (#227 D2)", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    const acknowledgedRow = { id: "a-guard-ack", category: "tamper", attemptCount: 5, acknowledged: true };
    prismaMock.alert.findFirst.mockResolvedValue(acknowledgedRow);

    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "critical",
      category: "tamper",
      title: "Someone tried to remove protection",
      body: "5 attempts",
      dedupeKey: "dev-1|protection_screen_opened|1700000000000",
      attemptCount: 5,
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });

    expect(res.statusCode).toBe(200);
    expect(prismaMock.alert.updateMany).not.toHaveBeenCalled();
    expect(res.json().alert.acknowledged).toBe(true);
    await app.close();
  });

  it("a new window creates a new row even when the previous window is still open", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.findFirst.mockResolvedValue(null); // a different window key was never seen
    prismaMock.alert.create.mockResolvedValue({ id: "a-guard-2", attemptCount: 2 });

    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "critical",
      category: "tamper",
      title: "Someone tried to remove protection",
      body: "opened",
      dedupeKey: "dev-1|protection_screen_opened|1700000300000",
      attemptCount: 1,
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });

    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledWith(
      expect.objectContaining({ data: expect.objectContaining({ attemptCount: 1 }) }),
    );
    await app.close();
  });

  it("an out-of-order lower count does not lower the stored count", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    const existing = { id: "a-guard-3", category: "tamper", attemptCount: 5, body: "5 attempts" };
    prismaMock.alert.findFirst.mockResolvedValue(existing);

    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "critical",
      category: "tamper",
      title: "Someone tried to remove protection",
      body: "3 attempts",
      dedupeKey: "dev-1|protection_screen_opened|1700000000000",
      attemptCount: 3,
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });

    expect(res.statusCode).toBe(200);
    expect(res.json().alert.attemptCount).toBe(5);
    expect(prismaMock.alert.updateMany).not.toHaveBeenCalled();
    await app.close();
  });

  it("applies pagination math: page 3 with limit 20 skips 40 rows", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.alert.count.mockResolvedValue(100);
    prismaMock.alert.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/alerts?page=3&limit=20",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.alert.findMany).toHaveBeenCalledWith(
      expect.objectContaining({ skip: 40, take: 20, orderBy: [{ lastActivityAt: "desc" }, { id: "desc" }] }),
    );
    expect(res.json().meta).toEqual({ total: 100, page: 3, limit: 20 });
    await app.close();
  });

  // Mutant: reverting GET /v1/alerts to `orderBy: { createdAt: "desc" }` drops an older-created
  // grouped alert with newer activity off page 1 behind 50 newer ordinary alerts (#1349).
  it("orders alerts by lastActivityAt desc with id tie-breaker before pagination (#1349)", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const olderCreatedButNewestActivity = {
      id: "alert-grouped",
      createdAt: new Date("2026-12-02T08:00:00Z"),
      lastActivityAt: new Date("2026-12-02T12:00:00Z"),
      metadata: { latestAt: "2026-12-02T12:00:00Z", flaggedCount: 3 },
    };
    const ordinaryAlerts = Array.from({ length: 50 }, (_, idx) => {
      const minute = String(idx).padStart(2, "0");
      const ts = new Date(`2026-12-02T10:${minute}:00Z`);
      return { id: `alert-ord-${minute}`, createdAt: ts, lastActivityAt: ts, metadata: {} };
    });
    const allRows = [olderCreatedButNewestActivity, ...ordinaryAlerts];

    prismaMock.alert.count.mockResolvedValue(allRows.length);
    prismaMock.alert.findMany.mockImplementation((async ({ orderBy, skip = 0, take = 20 }: {
      orderBy?: Array<Record<string, "asc" | "desc">> | Record<string, "asc" | "desc">;
      skip?: number;
      take?: number;
    }) => {
      const specs = Array.isArray(orderBy) ? orderBy : orderBy ? [orderBy] : [];
      const sorted = [...allRows].sort((a, b) => {
        for (const spec of specs) {
          const [field, dir] = Object.entries(spec)[0]!;
          const av = (a as Record<string, unknown>)[field];
          const bv = (b as Record<string, unknown>)[field];
          const cmp = av instanceof Date && bv instanceof Date
            ? av.getTime() - bv.getTime()
            : String(av).localeCompare(String(bv));
          if (cmp !== 0) return dir === "desc" ? -cmp : cmp;
        }
        return 0;
      });
      return sorted.slice(skip, skip + take);
    }) as never);

    const res = await app.inject({
      method: "GET",
      url: "/v1/alerts?page=1&limit=20",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.alert.findMany).toHaveBeenCalledWith(
      expect.objectContaining({
        orderBy: [{ lastActivityAt: "desc" }, { id: "desc" }],
        skip: 0,
        take: 20,
      }),
    );
    expect(res.json().items[0].id).toBe("alert-grouped");
    expect(res.json().items).toHaveLength(20);
    await app.close();
  });

  it("defaults pagination to page 1 / limit 20 when params are absent", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.alert.count.mockResolvedValue(0);
    prismaMock.alert.findMany.mockResolvedValue([]);

    const res = await app.inject({ method: "GET", url: "/v1/alerts", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.alert.findMany).toHaveBeenCalledWith(expect.objectContaining({ skip: 0, take: 20 }));
    expect(res.json().meta).toEqual({ total: 0, page: 1, limit: 20 });
    await app.close();
  });

  it("rejects out-of-range pagination and unknown enum filters with 400 (not 500)", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    for (const query of ["page=0", "page=-2", "page=abc", "limit=0", "limit=101", "limit=many", "severity=bogus"]) {
      const res = await app.inject({ method: "GET", url: `/v1/alerts?${query}`, headers: authHeader(app) });
      expect(res.statusCode).toBe(400);
    }
    expect(prismaMock.alert.findMany).not.toHaveBeenCalled();
    await app.close();
  });

  it("passes childId/severity/category filters into the query, always family-scoped", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.alert.count.mockResolvedValue(1);
    prismaMock.alert.findMany.mockResolvedValue([{ id: "a1" }]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/alerts?childId=child-1&severity=critical&category=sos",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    const expectedWhere = {
      familyId: "fam-1",
      childId: "child-1",
      heldDuringSetup: false,
      severity: "critical",
      category: "sos",
      NOT: { category: "suggestive_site" },
    };
    expect(prismaMock.alert.count).toHaveBeenCalledWith({ where: expectedWhere });
    expect(prismaMock.alert.findMany).toHaveBeenCalledWith(expect.objectContaining({ where: expectedWhere }));
    await app.close();
  });

  it("requires a parent JWT for listing (401 without one, 403 for device tokens)", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const unauthenticated = await app.inject({ method: "GET", url: "/v1/alerts" });
    expect(unauthenticated.statusCode).toBe(401);

    const device = await app.inject({ method: "GET", url: "/v1/alerts", headers: deviceHeader(app) });
    expect(device.statusCode).toBe(403);
    expect(device.json().error).toBe("parent_role_required");
    expect(prismaMock.alert.findMany).not.toHaveBeenCalled();
    await app.close();
  });

  it("returns 404 when acknowledging a missing alert and 403 for another family's", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.alert.findUnique.mockResolvedValue(null);
    const missing = await app.inject({ method: "POST", url: "/v1/alerts/a9/ack", headers: authHeader(app) });
    expect(missing.statusCode).toBe(404);

    prismaMock.alert.findUnique.mockResolvedValue({ id: "a1", child: { familyId: "fam-2" } });
    const foreign = await app.inject({ method: "POST", url: "/v1/alerts/a1/ack", headers: authHeader(app, "fam-1") });
    expect(foreign.statusCode).toBe(403);
    expect(prismaMock.alert.update).not.toHaveBeenCalled();
    await app.close();
  });

  it("rejects a well-signed internal alert with an invalid payload (400)", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const raw = JSON.stringify({ childId: CHILD.id, severity: "info", category: "nonsense", title: "t", body: "b" });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });
    expect(res.statusCode).toBe(400);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("returns 404 for a well-signed internal alert naming an unknown child", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(null);

    const raw = JSON.stringify({ childId: "child-9", severity: "info", category: "sos", title: "t", body: "b" });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });
    expect(res.statusCode).toBe(404);
    expect(res.json().error).toBe("child_not_found");
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    await app.close();
  });
});


describe("ring alert intake", () => {
  const ringId = "6F1C2B8E-3D4A-4E5F-9A0B-1C2D3E4F5A6B";
  const fallback: Record<string, string> = {
    child_dismissed: "The ring alert was dismissed on the phone. It is ringing again.",
    pin_stopped: "The ring was stopped on the phone with the parent PIN.",
    parent_stopped: "A parent stopped the ring from the OSRA app.",
    timed_out: "The ring ended by itself after 5 minutes.",
  };

  async function fixture() {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.deviceCommand.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) =>
      where.id === ringId.toLowerCase()
        ? { id: ringId.toLowerCase(), deviceId: "dev-1", type: "ring", createdAt: new Date() }
        : null);
    const rows: Array<Record<string, unknown>> = [];
    prismaMock.alert.findFirst.mockImplementation(async ({ where }: { where: { dedupeKey?: string } }) =>
      rows.find((row) => row.dedupeKey === where.dedupeKey) ?? null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      if (data.dedupeKey && rows.some((row) => row.dedupeKey === data.dedupeKey)) {
        throw Object.assign(new Error("Unique constraint failed"), { code: "P2002" });
      }
      const row = { id: `ring-alert-${rows.length + 1}`, createdAt: new Date(), ...data };
      rows.push(row);
      return row;
    });
    prismaMock.alert.updateMany.mockImplementation(async ({ where, data }: { where: { id: string }, data: Record<string, unknown> }) => {
      const row = rows.find((candidate) => candidate.id === where.id);
      if (!row) return { count: 0 };
      if (Number(data.attemptCount) <= Number(row.attemptCount ?? 1)) return { count: 0 };
      Object.assign(row, data);
      return { count: 1 };
    });
    prismaMock.alert.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) =>
      rows.find((candidate) => candidate.id === where.id) ?? null);
    async function postRing(state: string, dismissalCount: number | string = 0, extraMetadata: Record<string, unknown> = {}, overrideDedupeKey?: string | null, forRingId: string = ringId) {
      const canonicalRingId = forRingId.toLowerCase();
      const computedDedupeKey = state === "child_dismissed"
        ? `ring:${canonicalRingId}:child_dismissed:${dismissalCount}`
        : `ring:${canonicalRingId}:${state}`;
      const dedupeKey = overrideDedupeKey === null ? undefined : (overrideDedupeKey ?? computedDedupeKey);
      const payload: Record<string, unknown> = {
        childId: CHILD.id, deviceId: "dev-1", severity: state === "child_dismissed" ? "warning" : "info",
        category: "ring", title: "Phone ring",
        body: state === "child_dismissed" && dismissalCount !== 1
          ? `The ring alert was dismissed on the phone ${dismissalCount} times. It is still ringing.`
          : state === "timed_out" && extraMetadata.afterRestart === true
            ? "The ring ended after the phone was restarted."
            : fallback[state],
        metadata: { state, ringId: canonicalRingId, ...extraMetadata },
      };
      if (dedupeKey !== undefined) payload.dedupeKey = dedupeKey;
      const raw = JSON.stringify(payload);
      return app.inject({
        method: "POST", url: "/v1/alerts/internal",
        headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
        payload: raw,
      });
    }
    return { app, rows, postRing };
  }

  it("accepts ring and returns the existing alert on dedupe", async () => {
    const { app, rows, postRing } = await fixture();
    try {
      expect((await postRing("child_dismissed", 1)).statusCode).toBe(201);
      const retry = await postRing("child_dismissed", 1);
      expect(retry.statusCode).toBe(200);
      expect(rows).toHaveLength(1);
      expect(retry.json().alert.metadata.bodyParams.dismissalCount).toBe(1);
    } finally { await app.close(); }
  });

  it("strips a device bodyKey and stores the server key", async () => {
    const { app, postRing } = await fixture();
    try {
      const response = await postRing("pin_stopped", 0, {
        bodyKey: "callerChoice", bodyParams: { ringId: "callerChoice" },
      });
      expect(response.statusCode).toBe(201);
      expect(response.json().alert.metadata.bodyKey).toBe("alertBodyRingPinStopped");
      expect(response.json().alert.metadata.bodyParams).toEqual({ ringId: ringId.toLowerCase() });
    } finally { await app.close(); }
  });

  it("maps all four states, deriving the count from the dedupe key", async () => {
    const { app, postRing } = await fixture();
    try {
      const cases = [
        ["child_dismissed", 3, "alertBodyRingChildDismissed", { ringId: ringId.toLowerCase(), dismissalCount: 3 }],
        ["pin_stopped", 0, "alertBodyRingPinStopped", { ringId: ringId.toLowerCase() }],
        ["parent_stopped", 0, "alertBodyRingParentStopped", { ringId: ringId.toLowerCase() }],
        ["timed_out", 0, "alertBodyRingTimedOut", { ringId: ringId.toLowerCase() }],
      ] as const;
      for (const [state, count, key, params] of cases) {
        const response = await postRing(state, count);
        expect(response.statusCode).toBe(201);
        expect(response.json().alert.metadata.bodyKey).toBe(key);
        expect(response.json().alert.metadata.bodyParams).toEqual(params);
        expect(response.json().alert.body).toBe(state === "child_dismissed"
          ? `The ring alert was dismissed on the phone ${count} times. It is still ringing.`
          : fallback[state]);
      }
    } finally { await app.close(); }
  });

  it("caps dismissal rows at ten per ring and keeps the latest count on the tenth", async () => {
    const { app, rows, postRing } = await fixture();
    try {
      for (let count = 1; count <= 10; count += 1) {
        expect((await postRing("child_dismissed", count)).statusCode).toBe(201);
      }
      for (let count = 11; count <= 12; count += 1) {
        expect((await postRing("child_dismissed", count)).statusCode).toBe(200);
      }
      expect(rows).toHaveLength(10);
      expect(rows[9].dedupeKey).toBe(`ring:${ringId.toLowerCase()}:child_dismissed:10`);
      expect(rows[9].attemptCount).toBe(12);
      expect(rows[9].body).toBe("The ring alert was dismissed on the phone 12 times. It is still ringing.");
      expect((rows[9].metadata as { bodyParams: { dismissalCount: number } }).bodyParams.dismissalCount).toBe(12);
    } finally { await app.close(); }
  });

  it("rejects a missing or malformed dismissal key instead of creating a row", async () => {
    const { app, rows, postRing } = await fixture();
    try {
      expect((await postRing("child_dismissed", 1, {}, null)).statusCode).toBe(400);
      expect((await postRing("child_dismissed", 1, {}, "not-a-ring-key")).statusCode).toBe(400);
      expect(rows).toHaveLength(0);
    } finally { await app.close(); }
  });

  it("canonicalizes a case-variant dismissal key to one row", async () => {
    const { app, rows, postRing } = await fixture();
    try {
      expect((await postRing("child_dismissed", 1)).statusCode).toBe(201);
      const mixedCase = `ring:${ringId.toUpperCase()}:child_dismissed:1`;
      expect((await postRing("child_dismissed", 1, {}, mixedCase)).statusCode).toBe(200);
      expect(rows).toHaveLength(1);
    } finally { await app.close(); }
  });

  it("collapses concurrent same-bucket dismissal reports to one row", async () => {
    const { app, rows, postRing } = await fixture();
    try {
      const responses = await Promise.all([
        postRing("child_dismissed", 11),
        postRing("child_dismissed", 11),
      ]);
      expect(responses.map((response) => response.statusCode).sort()).toEqual([200, 201]);
      expect(rows).toHaveLength(1);
      expect(rows[0].dedupeKey).toBe(`ring:${ringId.toLowerCase()}:child_dismissed:10`);
      expect(rows[0].attemptCount).toBe(11);
    } finally { await app.close(); }
  });

  it("keeps the ten-row ceiling per ring, not per device", async () => {
    const ring2 = "0A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D";
    const { app, rows, postRing } = await fixture();
    try {
      prismaMock.deviceCommand.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) =>
        [ringId.toLowerCase(), ring2.toLowerCase()].includes(where.id)
          ? { id: where.id, deviceId: "dev-1", type: "ring", createdAt: new Date() }
          : null);
      for (let count = 1; count <= 10; count += 1) {
        expect((await postRing("child_dismissed", count)).statusCode).toBe(201);
      }
      expect((await postRing("child_dismissed", 1, {}, undefined, ring2)).statusCode).toBe(201);
      expect(rows).toHaveLength(11);
      expect(rows[10].metadata as { ringId: string }).toMatchObject({ ringId: ring2.toLowerCase() });
    } finally { await app.close(); }
  });

  it("keeps an unexpired restart ring active and returns its remaining seconds", async () => {
    const started = Date.now() - 100_000;
    const { app, rows, postRing } = await fixture();
    prismaMock.deviceCommand.findUnique.mockResolvedValue({
      id: ringId.toLowerCase(), deviceId: "dev-1", type: "ring", status: "acked",
      createdAt: new Date(started), ackedAt: new Date(started),
    });
    try {
      const response = await postRing("timed_out", 0, { afterRestart: true });
      expect(response.statusCode).toBe(200);
      expect(response.json()).toEqual({ active: true, retryAfterSeconds: 200 });
      expect(rows).toHaveLength(0);
    } finally { await app.close(); }
  });

  it("does not ack a restart timeout that is still within the 5-minute cap (#760 review)", async () => {
    const { app, rows, postRing } = await fixture();
    prismaMock.deviceCommand.findUnique.mockResolvedValue({
      id: ringId.toLowerCase(), deviceId: "dev-1", type: "ring", status: "delivered",
      createdAt: new Date(Date.now() - 600_000), ackedAt: null,
    });
    try {
      prismaMock.deviceCommand.updateMany.mockClear();
      const response = await postRing("timed_out", 0, { afterRestart: true });
      expect(response.statusCode).toBe(200);
      expect(response.json()).toEqual({ active: true, retryAfterSeconds: 300 });
      expect(rows).toHaveLength(0);
      // The command must stay delivered so the re-push job keeps trying and the parent /ack can settle it.
      expect(prismaMock.deviceCommand.updateMany).not.toHaveBeenCalled();
    } finally { await app.close(); }
  });

  it("measures the restart cap from the first successful application", async () => {
    const now = Date.now();
    const { app, rows, postRing } = await fixture();
    prismaMock.deviceCommand.findUnique.mockResolvedValue({
      id: ringId.toLowerCase(), deviceId: "dev-1", type: "ring", status: "acked",
      createdAt: new Date(now - 600_000), ackedAt: new Date(now - 60_000),
    });
    try {
      const response = await postRing("timed_out", 0, { afterRestart: true });
      expect(response.statusCode).toBe(200);
      expect(response.json()).toEqual({ active: true, retryAfterSeconds: 240 });
      expect(rows).toHaveLength(0);
    } finally { await app.close(); }
  });

  it("does not certify a restart timeout without an applied acknowledgement", async () => {
    const { app, rows, postRing } = await fixture();
    prismaMock.deviceCommand.findUnique.mockResolvedValue({
      id: ringId.toLowerCase(), deviceId: "dev-1", type: "ring", status: "delivered",
      createdAt: new Date(Date.now() - 600_000), ackedAt: null,
    });
    try {
      const response = await postRing("timed_out", 0, { afterRestart: true });
      expect(response.statusCode).toBe(200);
      expect(response.json()).toEqual({ active: true, retryAfterSeconds: 300 });
      expect(rows).toHaveLength(0);
    } finally { await app.close(); }
  });

  it("accepts a genuine restart timeout with afterRestart and the approved fallback", async () => {
    const started = Date.now() - 600_000;
    const { app, rows, postRing } = await fixture();
    prismaMock.deviceCommand.findUnique.mockResolvedValue({
      id: ringId.toLowerCase(), deviceId: "dev-1", type: "ring", status: "acked",
      createdAt: new Date(started), ackedAt: new Date(started),
    });
    try {
      const response = await postRing("timed_out", 0, { afterRestart: true });
      expect(response.statusCode).toBe(201);
      expect(response.json().alert.metadata.afterRestart).toBe(true);
      expect(response.json().alert.metadata.bodyKey).toBe("alertBodyRingTimedOut");
      expect(response.json().alert.metadata.bodyParams).toEqual({ ringId: ringId.toLowerCase(), afterRestart: true });
      expect(prismaMock.deviceCommand.findUnique).toHaveBeenCalledWith({ where: { id: ringId.toLowerCase() } });
      expect(response.json().alert.body).toBe("The ring ended after the phone was restarted.");
      expect(rows).toHaveLength(1);
    } finally {
      await app.close();
      vi.useRealTimers();
    }
  });

  it("does not accept a restart timeout for an unknown ring command", async () => {
    const { app, rows, postRing } = await fixture();
    prismaMock.deviceCommand.findUnique.mockResolvedValue(null);
    try {
      const response = await postRing("timed_out", 0, { afterRestart: true });
      expect(response.statusCode).toBe(400);
      expect(response.json().error).toBe("invalid_ring_command");
      expect(rows).toHaveLength(0);
    } finally { await app.close(); }
  });

  it("refuses a ring id that belongs to another device", async () => {
    const { app, rows, postRing } = await fixture();
    prismaMock.deviceCommand.findUnique.mockResolvedValue({
      id: ringId.toLowerCase(), deviceId: "dev-2", type: "ring", createdAt: new Date(),
    });
    try {
      expect((await postRing("pin_stopped")).statusCode).toBe(400);
      expect(rows).toHaveLength(0);
    } finally { await app.close(); }
  });

  it("refuses a command that is not a ring", async () => {
    const { app, rows, postRing } = await fixture();
    prismaMock.deviceCommand.findUnique.mockResolvedValue({
      id: ringId.toLowerCase(), deviceId: "dev-1", type: "lock", createdAt: new Date(),
    });
    try {
      expect((await postRing("parent_stopped")).statusCode).toBe(400);
      expect(rows).toHaveLength(0);
    } finally { await app.close(); }
  });

  it("does not give a body key to a missing ring id", async () => {
    const { app, rows, postRing } = await fixture();
    try {
      const response = await postRing("pin_stopped", 0, { ringId: undefined });
      expect(response.statusCode).toBe(400);
      expect(response.json().error).toBe("invalid_ring_command");
      expect(rows).toHaveLength(0);
    } finally { await app.close(); }
  });

  it("rejects zero, malformed, oversized, or another ring's dismissal count", async () => {
    const { app, rows, postRing } = await fixture();
    try {
      for (const count of [0, "abc", 999999999999]) {
        const response = await postRing("child_dismissed", count);
        expect(response.statusCode).toBe(400);
        expect(response.json().error).toBe("invalid_ring_dedupe");
      }
      expect(rows).toHaveLength(0);
      const other = ringAlertFields("ring", { state: "child_dismissed", ringId },
        "ring:00000000-0000-0000-0000-000000000000:child_dismissed:2");
      expect(other.bodyKey).toBeUndefined();
    } finally { await app.close(); }
  });

  it("drops localization for a wrong or missing dedupe key on non-dismissal ring states", async () => {
    const { app, postRing } = await fixture();
    try {
      for (const state of ["pin_stopped", "parent_stopped", "timed_out"]) {
        const wrong = await postRing(state, 0, {}, `ring:not-this-ring:${state}`);
        expect(wrong.statusCode).toBe(201);
        expect(wrong.json().alert.metadata.bodyKey).toBeUndefined();
        expect(wrong.json().alert.metadata.bodyParams).toBeUndefined();
      }
      const missing = await postRing("pin_stopped", 0, {}, null);
      expect(missing.statusCode).toBe(201);
      expect(missing.json().alert.metadata.bodyKey).toBeUndefined();
      expect(missing.json().alert.metadata.bodyParams).toBeUndefined();
    } finally { await app.close(); }
  });
});

/**
 * Issue #672: an SOS carried `{deviceId}` and nothing about where the child was, while a 13-minute-old fix
 * sat on the phone. The agent now attaches the five `SosLocationPolicy` keys; the route normalises them so
 * the stored row holds a location the parent app can place a pin on, or none at all.
 *
 * Both refusal directions are pinned on purpose:
 * - **a location is not required** — an SOS the phone could not place in the world must still reach the
 *   parent. This row is the one that must never go green-by-deletion.
 * - **a bad location does not reject the alert** — it is dropped; only the five keys go.
 */
/**
 * Issue #672 review (Fable B1, ADR-0014 amendment decision 3): a guardian may be given `alerts` without
 * `location`. The alert is theirs; the child's place is not. One row per read — this one is the list, the
 * next is the realtime frame (test/realtime.test.ts).
 */
describe("a guardian without `location` reads alerts without a place (issue #672 B1)", () => {
  const row = {
    id: "a-sos",
    childId: CHILD.id,
    category: "sos",
    severity: "critical",
    metadata: { deviceId: "dev-1", lat: 25.2769, lng: 51.5211, accuracyM: 12, takenAt: "2026-11-13T19:11:00.000Z", ageSeconds: 300 },
  };

  const listAs = async (permissions: string[]) => {
    prismaMock.parent.findUnique.mockResolvedValue({ id: "guardian-1", role: "guardian", permissions, familyId: "fam-1", email: "g@example.com", displayName: "G", passwordHash: "x", mfaEnabled: false, mfaSecret: null });
    prismaMock.alert.count.mockResolvedValue(1);
    prismaMock.alert.findMany.mockResolvedValue([row]);
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const res = await app.inject({ method: "GET", url: "/v1/alerts", headers: authHeader(app, "fam-1", "guardian-1") });
    await app.close();
    return res;
  };

  it("a guardian holding `alerts` but not `location` receives the alert with no location keys", async () => {
    const res = await listAs(["alerts"]);
    expect(res.statusCode).toBe(200);
    const item = res.json().items[0];
    expect(item.id).toBe("a-sos");
    expect(item.metadata).toEqual({ deviceId: "dev-1" });
    expect(res.json().meta.total).toBe(1);
  });

  it("a guardian holding both `alerts` and `location` receives the place", async () => {
    const res = await listAs(["alerts", "location"]);
    expect(res.statusCode).toBe(200);
    expect(res.json().items[0].metadata).toMatchObject({ lat: 25.2769, lng: 51.5211 });
  });

  it("acknowledging an alert gives a guardian without `location` no place either (B1b)", async () => {
    // The ack returns the row, so the same guardian who cannot read the place in the list could read it
    // here — the list was stripped and this route was not (Claude's B1b, #743).
    prismaMock.parent.findUnique.mockResolvedValue({ id: "guardian-1", role: "guardian", permissions: ["alerts"], familyId: "fam-1", email: "g@example.com", displayName: "G", passwordHash: "x", mfaEnabled: false, mfaSecret: null });
    prismaMock.alert.findUnique.mockResolvedValue({ id: row.id, child: { familyId: "fam-1" } });
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    mockAckedRow({ ...row, acknowledged: true });
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const res = await app.inject({
      method: "POST",
      url: `/v1/alerts/${row.id}/ack`,
      headers: authHeader(app, "fam-1", "guardian-1"),
    });
    await app.close();

    expect(res.statusCode).toBe(200);
    expect(res.json().alert.metadata).toEqual({ deviceId: "dev-1" });
  });

  it("acknowledging an alert keeps the place for the family's owner (k2)", async () => {
    // The strip is for a guardian whose invite withheld `location`. An owner holds everything, and a change
    // that hid the place from the parents who own the family would pass every other row (Claude's k2).
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", role: "owner", permissions: null, familyId: "fam-1", email: "o@example.com", displayName: "O", passwordHash: "x", mfaEnabled: false, mfaSecret: null });
    prismaMock.alert.findUnique.mockResolvedValue({ id: row.id, child: { familyId: "fam-1" } });
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    mockAckedRow({ ...row, acknowledged: true });
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const res = await app.inject({
      method: "POST",
      url: `/v1/alerts/${row.id}/ack`,
      headers: authHeader(app),
    });
    await app.close();

    expect(res.statusCode).toBe(200);
    expect(res.json().alert.metadata).toMatchObject({ lat: 25.2769, lng: 51.5211 });
  });

  it("acknowledging an alert keeps the place for a guardian who holds `location`", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ id: "guardian-1", role: "guardian", permissions: ["alerts", "location"], familyId: "fam-1", email: "g@example.com", displayName: "G", passwordHash: "x", mfaEnabled: false, mfaSecret: null });
    prismaMock.alert.findUnique.mockResolvedValue({ id: row.id, child: { familyId: "fam-1" } });
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    mockAckedRow({ ...row, acknowledged: true });
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const res = await app.inject({
      method: "POST",
      url: `/v1/alerts/${row.id}/ack`,
      headers: authHeader(app, "fam-1", "guardian-1"),
    });
    await app.close();

    expect(res.statusCode).toBe(200);
    expect(res.json().alert.metadata).toMatchObject({ lat: 25.2769, lng: 51.5211 });
  });
});

describe("SOS location on an internal alert (issue #672)", () => {
  const postSos = (app: Awaited<ReturnType<typeof buildApp>>, metadata: Record<string, unknown> | undefined) => {
    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "critical",
      category: "sos",
      title: "SOS from SM-F721B",
      body: "Your child pressed the SOS button",
      ...(metadata === undefined ? {} : { metadata }),
    });
    return app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });
  };

  beforeEach(() => {
    resetPrismaMock();
    process.env.INTERNAL_HMAC_SECRET = SECRET;
  });

  it("stores the fix an SOS carried, normalised for the parent app", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockResolvedValue({ id: "a-sos", category: "sos" });

    const res = await postSos(app, {
      deviceId: "dev-1",
      lat: "25.2769",
      lng: "51.5211",
      accuracyM: "12.0",
      takenAt: "2026-11-13T19:11:00Z",
      ageSeconds: "300",
    });

    expect(res.statusCode).toBe(201);
    const stored = prismaMock.alert.create.mock.calls[0][0].data.metadata as Record<string, unknown>;
    expect(stored).toMatchObject({
      deviceId: "dev-1",
      lat: 25.2769,
      lng: 51.5211,
      accuracyM: 12,
      takenAt: "2026-11-13T19:11:00.000Z",
      ageSeconds: 300,
    });
    await app.close();
  });

  it("accepts an SOS with no location at all", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockResolvedValue({ id: "a-sos", category: "sos" });

    const res = await postSos(app, { deviceId: "dev-1" });

    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    expect(prismaMock.alert.create.mock.calls[0][0].data.metadata).toMatchObject({ deviceId: "dev-1" });
    await app.close();
  });

  it("accepts an SOS whose location is broken, and stores no location", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockResolvedValue({ id: "a-sos", category: "sos" });

    const res = await postSos(app, { deviceId: "dev-1", lat: 991, lng: 51.5211 });

    expect(res.statusCode).toBe(201);
    const stored = prismaMock.alert.create.mock.calls[0][0].data.metadata as Record<string, unknown>;
    expect(stored).toEqual({
      deviceId: "dev-1",
      bodyKey: "alertBodySos",
      bodyParams: {},
      sosDeliveryId: expect.any(String),
      sosDeliverySeq: 1,
      sosLastRemindedAt: expect.any(String),
      sosRemindedCount: 0,
    });
    await app.close();
  });
});
