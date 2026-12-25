import { createRequire } from "node:module";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import Fastify from "fastify";
import jwt from "@fastify/jwt";
import websocket from "@fastify/websocket";
import { MockRedis, prismaMock, resetPrismaMock } from "./helpers.js";
import { withoutAlertSiteNames, redactAlertForPermissions } from "../src/lib/alertSiteNames.js";

const require = createRequire(import.meta.url);
const WebSocket = require(require.resolve("ws", { paths: [require.resolve("@fastify/websocket")] })) as typeof import("ws");

const HOST = "blocked-canary.example";
const HOST2 = "second-canary.example";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("../src/lib/push/notify.js", async (original) => ({
  ...(await original<typeof import("../src/lib/push/notify.js")>()),
  notifyParentsOfAlert: vi.fn(async () => undefined),
}));

const { alertsRoutes } = await import("../src/routes/alerts.js");
const { registerRealtime } = await import("../src/realtime/gateway.js");
const { getRedis } = await import("../src/redis.js");

function makeGroupedWebThreatAlert(overrides: Record<string, unknown> = {}) {
  return {
    id: "alert-web-1",
    childId: "child-1",
    familyId: "fam-1",
    deviceId: "dev-1",
    severity: "info",
    category: "web_threat",
    title: "Blocked site",
    body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
    acknowledged: false,
    heldDuringSetup: false,
    attemptCount: 2,
    dedupeKey: `grp:web:${HOST}:2026-12-25:0`,
    metadata: {
      domain: HOST,
      reason: `blocked_domain:${HOST}`,
      category: "adult",
      bodyKey: "alertBodyWebThreat",
      bodyParams: { site: HOST },
      blockGroup: {
        kind: "web",
        day: "2026-12-25",
        seq: 0,
        pushedCount: 1,
        attempts: [
          { at: "2026-12-25T10:00:00.000Z", site: HOST },
          { at: "2026-12-25T10:02:00.000Z", site: HOST2 },
        ],
      },
    },
    createdAt: new Date("2026-12-25T10:00:00.000Z"),
    lastActivityAt: new Date("2026-12-25T10:02:00.000Z"),
    timeRequestResolution: null,
    accessRequestResolution: null,
    ...overrides,
  };
}

describe("withoutAlertSiteNames & redactAlertForPermissions", () => {
  // Mutant: returning `alert` early from `withoutAlertSiteNames` or omitting any of the four
  // site-name fields (`domain`, `reason` suffix, `blockGroup.attempts[].site`, `dedupeKey`) or
  // `bodyParams.site` fails the assertions below.
  it("strips every site-name field from a grouped web_threat alert without setting siteNameDeleted", () => {
    const raw = makeGroupedWebThreatAlert();
    const out = withoutAlertSiteNames(raw);

    expect(out).not.toBe(raw);
    expect(out.id).toBe("alert-web-1");
    expect(out.title).toBe("Blocked site");
    expect(out.attemptCount).toBe(2);
    expect(out.dedupeKey).toBeNull();
    const meta = out.metadata as Record<string, unknown>;
    expect(meta.domain).toBeUndefined();
    expect(meta.reason).toBe("blocked_domain");
    expect(meta.category).toBe("adult");
    expect(meta.siteNameWithheld).toBe(true);
    expect(meta.siteNameDeleted).toBeUndefined();
    expect((meta.bodyParams as Record<string, unknown>).site).toBeUndefined();
    const attempts = ((meta.blockGroup as Record<string, unknown>).attempts as Array<Record<string, unknown>>);
    expect(attempts).toEqual([
      { at: "2026-12-25T10:00:00.000Z" },
      { at: "2026-12-25T10:02:00.000Z" },
    ]);
    expect(JSON.stringify(out)).not.toContain(HOST);
    expect(JSON.stringify(out)).not.toContain(HOST2);
  });

  // Mutant: omitting `suggestive_site` from `withoutAlertSiteNames` leaves `domain`, `bodyParams.site`,
  // and `dedupeKey` exposed to a guardian without `social`.
  it("strips domain, bodyParams.site, and dedupeKey from suggestive_site alerts while keeping generic copy", () => {
    const raw = {
      id: "alert-sug-1",
      category: "suggestive_site",
      title: "Visited a website that may not suit their age",
      body: "Your child opened a site that may not suit their age.",
      dedupeKey: "suggestive-site:abcdef0123456789",
      metadata: {
        domain: HOST,
        bodyKey: "alertBodySuggestiveSite",
        bodyParams: { childName: "Sam", site: HOST },
      },
    };
    const out = withoutAlertSiteNames(raw);

    expect(out.title).toBe(raw.title);
    expect(out.body).toBe(raw.body);
    expect(out.dedupeKey).toBeNull();
    const meta = out.metadata as Record<string, unknown>;
    expect(meta.domain).toBeUndefined();
    expect(meta.siteNameWithheld).toBe(true);
    expect(meta.siteNameDeleted).toBeUndefined();
    expect(meta.bodyParams).toEqual({ childName: "Sam" });
    expect(JSON.stringify(out)).not.toContain(HOST);
  });

  // Mutant: omitting `hostname` from `SITE_METADATA_KEYS` leaves `metadata.hostname` intact and skips `siteNameWithheld`.
  it("strips metadata.hostname and marks siteNameWithheld: true, while leaving nameless and 90-day-deleted alerts unmarked", () => {
    const withHostname = {
      id: "alert-host-1",
      category: "web_threat",
      title: "Blocked site",
      body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
      dedupeKey: "web:2026-12-25",
      metadata: { hostname: HOST, reason: "blocked_domain" },
    };
    const stripped = withoutAlertSiteNames(withHostname);
    expect((stripped.metadata as Record<string, unknown>).hostname).toBeUndefined();
    expect((stripped.metadata as Record<string, unknown>).siteNameWithheld).toBe(true);
    expect((stripped.metadata as Record<string, unknown>).siteNameDeleted).toBeUndefined();
    expect(JSON.stringify(stripped)).not.toContain(HOST);

    const nameless = {
      id: "alert-nameless-1",
      category: "web_threat",
      title: "Blocked site",
      body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
      dedupeKey: "web:2026-12-25",
      metadata: { reason: "blocked_domain", day: "2026-12-25" },
    };
    expect(withoutAlertSiteNames(nameless)).toBe(nameless);
    expect((withoutAlertSiteNames(nameless).metadata as Record<string, unknown>).siteNameWithheld).toBeUndefined();

    const deletedAfter90Days = {
      id: "alert-deleted-1",
      category: "web_threat",
      title: "Blocked site",
      body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
      dedupeKey: null,
      metadata: { reason: "blocked_domain", siteNameDeleted: true },
    };
    expect(withoutAlertSiteNames(deletedAfter90Days)).toBe(deletedAfter90Days);
    expect((withoutAlertSiteNames(deletedAfter90Days).metadata as Record<string, unknown>).siteNameWithheld).toBeUndefined();
    expect((withoutAlertSiteNames(deletedAfter90Days).metadata as Record<string, unknown>).siteNameDeleted).toBe(true);
  });

  // Mutant: running `stripBlockedSiteAlert` without a category guard would strip `:com.game` from `app_blocked`.
  it("leaves non-site alerts (such as app_blocked) untouched", () => {
    const appAlert = {
      id: "alert-app-1",
      category: "app_blocked",
      title: "App blocked",
      body: "Your child tried to open a blocked app.",
      dedupeKey: "grp:app:com.example.game:2026-12-25:0",
      metadata: {
        packageId: "com.example.game",
        reason: "blocked_app:com.example.game",
        blockGroup: { kind: "app", attempts: [{ at: "2026-12-25T10:00:00.000Z", app: "com.example.game" }] },
      },
    };
    expect(withoutAlertSiteNames(appAlert)).toBe(appAlert);
  });

  // Mutant: skipping `withoutAlertSiteNames` or `withoutAlertLocation` in `redactAlertForPermissions`
  // leaves the unguarded permission's fields on the returned object.
  it("redacts location and site names independently according to guardian permissions", () => {
    const combined = makeGroupedWebThreatAlert({
      metadata: {
        ...makeGroupedWebThreatAlert().metadata,
        lat: 25.2769,
        lng: 51.5211,
      },
    });
    expect(redactAlertForPermissions(combined, null)).toBe(combined);
    expect(redactAlertForPermissions(combined, ["alerts", "location", "social"])).toBe(combined);

    const noSocial = redactAlertForPermissions(combined, ["alerts", "location"]);
    expect((noSocial.metadata as Record<string, unknown>).lat).toBe(25.2769);
    expect(JSON.stringify(noSocial)).not.toContain(HOST);

    const noLocation = redactAlertForPermissions(combined, ["alerts", "social"]);
    expect((noLocation.metadata as Record<string, unknown>).lat).toBeUndefined();
    expect((noLocation.metadata as Record<string, unknown>).domain).toBe(HOST);

    const alertsOnly = redactAlertForPermissions(combined, ["alerts"]);
    expect((alertsOnly.metadata as Record<string, unknown>).lat).toBeUndefined();
    expect(JSON.stringify(alertsOnly)).not.toContain(HOST);
  });
});

describe("alerts routes & realtime gateway follow the helper's social permission", () => {
  const app = Fastify();
  let base = "";

  const connect = (url: string) => {
    const ws = new WebSocket(url);
    const frames: Array<Record<string, unknown>> = [];
    ws.on("message", (raw) => {
      frames.push(JSON.parse(raw.toString("utf8")));
    });
    const waitFor = (pred: () => boolean, timeoutMs = 2_000) =>
      new Promise<void>((resolve, reject) => {
        const start = Date.now();
        const timer = setInterval(() => {
          if (pred()) {
            clearInterval(timer);
            resolve();
          } else if (Date.now() - start > timeoutMs) {
            clearInterval(timer);
            reject(new Error("timed out waiting for ws frame"));
          }
        }, 10);
      });
    return { ws, frames, waitFor };
  };

  beforeAll(async () => {
    await app.register(jwt, { secret: "test-secret-for-alert-site-names-perms" });
    await app.register(websocket);
    await app.register(alertsRoutes, { prefix: "/v1/alerts" });
    registerRealtime(app);
    await app.listen({ host: "127.0.0.1", port: 0 });
    const addr = app.server.address() as { port: number };
    base = `127.0.0.1:${addr.port}`;
  });

  afterAll(async () => {
    await app.close();
  });

  const store = new Map<string, string>();
  beforeEach(() => {
    store.clear();
    resetPrismaMock();
    const redis = getRedis() as unknown as MockRedis;
    redis.get.mockImplementation(async (k: string) => store.get(k) ?? null);
    redis.set.mockImplementation(async (k: string, v: string) => { store.set(k, String(v)); return "OK"; });
    redis.del.mockImplementation(async (...ks: string[]) => ks.reduce((n, k) => n + (store.delete(k) ? 1 : 0), 0));
  });

  const tokenFor = (sub: string) => app.jwt.sign({ sub, familyId: "fam-1", role: "parent" });

  // Mutant: removing `redactAlertForPermissions` from `GET /v1/alerts` exposes `HOST`/`HOST2` to a
  // guardian without `social`.
  it("GET /v1/alerts strips site names for a guardian without social and keeps them for guardian+social, co-parent, and owner", async () => {
    const alert = makeGroupedWebThreatAlert();
    prismaMock.alert.count.mockResolvedValue(1);
    prismaMock.alert.findMany.mockResolvedValue([alert]);

    const cases: Array<{ label: string; parent: { role: string; permissions: string[]; familyId: string }; expectSite: boolean }> = [
      { label: "guardian without social", parent: { role: "guardian", permissions: ["alerts"], familyId: "fam-1" }, expectSite: false },
      { label: "guardian with social", parent: { role: "guardian", permissions: ["alerts", "social"], familyId: "fam-1" }, expectSite: true },
      { label: "co-parent", parent: { role: "co_parent", permissions: [], familyId: "fam-1" }, expectSite: true },
      { label: "owner", parent: { role: "owner", permissions: [], familyId: "fam-1" }, expectSite: true },
    ];

    for (const c of cases) {
      prismaMock.parent.findUnique.mockResolvedValue(c.parent);
      const res = await app.inject({
        method: "GET",
        url: "/v1/alerts",
        headers: { authorization: `Bearer ${tokenFor(`p-${c.label}`)}` },
      });
      expect(res.statusCode).toBe(200);
      const body = res.json();
      expect(body.items).toHaveLength(1);
      const item = body.items[0];
      expect(item.title).toBe("Blocked site");
      if (c.expectSite) {
        expect(item.metadata.domain).toBe(HOST);
        expect(item.metadata.siteNameWithheld).toBeUndefined();
        expect(item.dedupeKey).toContain(HOST);
        expect(item.metadata.blockGroup.attempts[0].site).toBe(HOST);
      } else {
        expect(item.metadata.domain).toBeUndefined();
        expect(item.metadata.reason).toBe("blocked_domain");
        expect(item.metadata.siteNameWithheld).toBe(true);
        expect(item.metadata.siteNameDeleted).toBeUndefined();
        expect(item.dedupeKey).toBeNull();
        expect(item.metadata.blockGroup.attempts).toHaveLength(2);
        expect(JSON.stringify(item)).not.toContain(HOST);
        expect(JSON.stringify(item)).not.toContain(HOST2);
      }
    }
  });

  // Mutant: removing `redactAlertForPermissions` from `POST /v1/alerts/:id/ack` (fresh or replay path)
  // exposes `HOST` on the returned `{ alert }` to a guardian without `social`.
  it("POST /v1/alerts/:id/ack strips site names for a guardian without social on both fresh ack and idempotent replay", async () => {
    const freshAlert = makeGroupedWebThreatAlert({ acknowledged: false });
    const ackedAlert = makeGroupedWebThreatAlert({ acknowledged: true });
    prismaMock.parent.findUnique.mockResolvedValue({ role: "guardian", permissions: ["alerts"], familyId: "fam-1" });
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.alert.findUnique
      .mockResolvedValueOnce(freshAlert)
      .mockResolvedValueOnce(ackedAlert)
      .mockResolvedValueOnce(ackedAlert);

    const first = await app.inject({
      method: "POST",
      url: "/v1/alerts/alert-web-1/ack",
      headers: { authorization: `Bearer ${tokenFor("guardian-no-social")}` },
    });
    expect(first.statusCode).toBe(200);
    expect(first.json().alert.acknowledged).toBe(true);
    expect(JSON.stringify(first.json().alert)).not.toContain(HOST);
    expect(JSON.stringify(first.json().alert)).not.toContain(HOST2);

    const replay = await app.inject({
      method: "POST",
      url: "/v1/alerts/alert-web-1/ack",
      headers: { authorization: `Bearer ${tokenFor("guardian-no-social")}` },
    });
    expect(replay.statusCode).toBe(200);
    expect(JSON.stringify(replay.json().alert)).not.toContain(HOST);
    expect(JSON.stringify(replay.json().alert)).not.toContain(HOST2);
  });

  // Mutant: caching guardian permissions at socket connect (or omitting `withoutAlertSiteNames` in
  // `gateway.ts`) leaks `HOST` on the second live event after `social` is revoked.
  it("realtime WebSocket strips site names as soon as a guardian's social permission is revoked while connected", async () => {
    let guardianPerms = ["alerts", "social"];
    prismaMock.parent.findUnique.mockImplementation(async (args: { where: { id: string } }) => {
      if (args.where.id === "owner-1") return { role: "owner", permissions: [], familyId: "fam-1" };
      if (args.where.id === "coparent-1") return { role: "co_parent", permissions: [], familyId: "fam-1" };
      return { role: "guardian", permissions: guardianPerms, familyId: "fam-1" };
    });

    const subscribe = async (sub: string) => {
      const ticketRes = await app.inject({
        method: "POST",
        url: "/v1/ws-ticket",
        headers: { authorization: `Bearer ${tokenFor(sub)}` },
      });
      const c = connect(`ws://${base}/v1/ws?ticket=${encodeURIComponent(ticketRes.json().ticket)}`);
      await c.waitFor(() => c.frames.length >= 1);
      return c;
    };

    const guardian = await subscribe("guardian-live-1");
    const owner = await subscribe("owner-1");
    const coparent = await subscribe("coparent-1");
    const sub = MockRedis.instances.find((r) => r.psubscribe.mock.calls.length > 0);
    const pmessage = sub!.on.mock.calls.find((c) => c[0] === "pmessage")![1] as (p: string, ch: string, msg: string) => void;

    // 1. Before revocation: guardian has `social` and sees the site name alongside owner & co-parent.
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: makeGroupedWebThreatAlert({ id: "a-live-1" }) }));
    await Promise.all([
      guardian.waitFor(() => guardian.frames.length >= 2),
      owner.waitFor(() => owner.frames.length >= 2),
      coparent.waitFor(() => coparent.frames.length >= 2),
    ]);
    expect((guardian.frames[1].payload as any).metadata.domain).toBe(HOST);
    expect((owner.frames[1].payload as any).metadata.domain).toBe(HOST);
    expect((coparent.frames[1].payload as any).metadata.domain).toBe(HOST);

    // 2. Owner revokes `social` while the guardian's WebSocket stays open.
    guardianPerms = ["alerts"];
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: makeGroupedWebThreatAlert({ id: "a-live-2" }) }));
    await Promise.all([
      guardian.waitFor(() => guardian.frames.length >= 3),
      owner.waitFor(() => owner.frames.length >= 3),
      coparent.waitFor(() => coparent.frames.length >= 3),
    ]);

    const guardianPayload = guardian.frames[2].payload as Record<string, unknown>;
    expect(guardianPayload.id).toBe("a-live-2");
    expect(guardianPayload.title).toBe("Blocked site");
    expect((guardianPayload.metadata as Record<string, unknown>).domain).toBeUndefined();
    expect((guardianPayload.metadata as Record<string, unknown>).reason).toBe("blocked_domain");
    expect((guardianPayload.metadata as Record<string, unknown>).siteNameWithheld).toBe(true);
    expect((guardianPayload.metadata as Record<string, unknown>).siteNameDeleted).toBeUndefined();
    expect(guardianPayload.dedupeKey).toBeNull();
    expect(JSON.stringify(guardianPayload)).not.toContain(HOST);
    expect(JSON.stringify(guardianPayload)).not.toContain(HOST2);

    // Owner and co-parent still see the full site name on the same broadcast, with no withheld mark.
    expect((owner.frames[2].payload as any).metadata.domain).toBe(HOST);
    expect((owner.frames[2].payload as any).metadata.siteNameWithheld).toBeUndefined();
    expect((coparent.frames[2].payload as any).metadata.domain).toBe(HOST);
    expect((coparent.frames[2].payload as any).metadata.siteNameWithheld).toBeUndefined();

    guardian.ws.close();
    owner.ws.close();
    coparent.ws.close();
  });
});
