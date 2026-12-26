import { execFile } from "node:child_process";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import Fastify from "fastify";
import jwt from "@fastify/jwt";
import websocket from "@fastify/websocket";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

const require = createRequire(import.meta.url);
const WebSocket = require(require.resolve("ws", { paths: [require.resolve("@fastify/websocket")] })) as typeof import("ws");

/**
 * Real-Postgres verification that site names on alerts follow the reader's `social` permission
 * across the alert list, review/ack answers, and live WebSocket events — including revoking
 * `social` on an already-open socket. Runs on the loopback, trust-only osra_test_* database CI
 * provides, in its own schema. Synthetic data only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "alert_site_names_perms";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (
  target &&
  (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) ||
    target.password)
) {
  throw new Error("The alert site name permission tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "alert_site_names_perms");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return {
    Redis: class extends MockRedis {
      constructor() {
        super();
        this.publish = vi.fn(async (channel: string, message: string) => {
          for (const inst of MockRedis.instances) {
            for (const call of inst.on.mock.calls) {
              if (call[0] === "pmessage") (call[1] as (p: string, ch: string, m: string) => void)("family:*:events", channel, message);
            }
          }
          return MockRedis.instances.length;
        });
      }
    },
  };
});
vi.mock("../src/lib/push/notify.js", async (original) => ({
  ...(await original<typeof import("../src/lib/push/notify.js")>()),
  notifyParentsOfAlert: vi.fn(async () => undefined),
}));

const { MockRedis } = await import("./helpers.js");
const { getRedis } = await import("../src/redis.js");
const { prisma } = await import("../src/db.js");
const { recordBlockedAttempt } = await import("../src/lib/blockedAttemptWindow.js");
const { alertsRoutes } = await import("../src/routes/alerts.js");
const { registerRealtime } = await import("../src/realtime/gateway.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const HOST1 = "canary-first.example";
const HOST2 = "canary-second.example";

let app: ReturnType<typeof Fastify>;
let base = "";
let ids: {
  family: string;
  child: string;
  device: string;
  owner: string;
  coParent: string;
  guardianWithSocial: string;
  guardianNoSocial: string;
};

function tokenFor(parentId: string) {
  return app.jwt.sign({ sub: parentId, familyId: ids.family, role: "parent" });
}

function connectWs(url: string) {
  const ws = new WebSocket(url);
  const frames: Array<Record<string, unknown>> = [];
  ws.on("message", (raw) => frames.push(JSON.parse(raw.toString("utf8"))));
  const waitFor = (pred: () => boolean, timeoutMs = 3_000) =>
    new Promise<void>((resolve, reject) => {
      const start = Date.now();
      const timer = setInterval(() => {
        if (pred()) {
          clearInterval(timer);
          resolve();
        } else if (Date.now() - start > timeoutMs) {
          clearInterval(timer);
          reject(new Error("timed out waiting for realtime ws frame"));
        }
      }, 10);
    });
  return { ws, frames, waitFor };
}

async function subscribeParent(parentId: string) {
  const res = await app.inject({
    method: "POST",
    url: "/v1/ws-ticket",
    headers: { authorization: `Bearer ${tokenFor(parentId)}` },
  });
  expect(res.statusCode).toBe(200);
  const client = connectWs(`ws://${base}/v1/ws?ticket=${encodeURIComponent(res.json().ticket)}`);
  await client.waitFor(() => client.frames.length >= 1);
  return client;
}

describeDatabase("site names in alerts follow helper permissions (real Postgres)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: target!.toString() }, maxBuffer: 4 * 1024 * 1024 },
    );
    app = Fastify();
    await app.register(jwt, { secret: "db-test-secret-alert-site-names-perms" });
    await app.register(websocket);
    await app.register(alertsRoutes, { prefix: "/v1/alerts" });
    registerRealtime(app);
    await app.listen({ host: "127.0.0.1", port: 0 });
    const addr = app.server.address() as { port: number };
    base = `127.0.0.1:${addr.port}`;
  }, 120_000);

  const store = new Map<string, string>();

  beforeEach(async () => {
    store.clear();
    const redis = getRedis() as unknown as InstanceType<typeof MockRedis>;
    redis.get.mockImplementation(async (k: string) => store.get(k) ?? null);
    redis.set.mockImplementation(async (k: string, v: string, ...rest: unknown[]) => {
      if (rest.includes("NX") && store.has(k)) return null;
      store.set(k, String(v));
      return "OK";
    });
    redis.del.mockImplementation(async (...ks: string[]) => ks.reduce((n, k) => n + (store.delete(k) ? 1 : 0), 0));
    await prisma.alert.deleteMany();
    await prisma.parent.deleteMany();
    await prisma.device.deleteMany();
    await prisma.child.deleteMany();
    await prisma.family.deleteMany();

    const family = await prisma.family.create({ data: { name: "Perm Family", region: "EU", timezone: "UTC" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Child One", birthYear: 2015 } });
    const device = await prisma.device.create({
      data: { childId: child.id, platform: "android", model: "Test Phone", osVersion: "14", pairedAt: new Date() },
    });
    const mkParent = (email: string, role: string, permissions: string[]) =>
      prisma.parent.create({
        data: {
          familyId: family.id,
          email,
          passwordHash: "not-used",
          displayName: role,
          role,
          permissions,
          emailVerifiedAt: new Date(),
        },
      });
    const owner = await mkParent("owner@example.test", "owner", []);
    const coParent = await mkParent("coparent@example.test", "co_parent", []);
    const guardianWithSocial = await mkParent("g-social@example.test", "guardian", ["alerts", "social"]);
    const guardianNoSocial = await mkParent("g-alerts@example.test", "guardian", ["alerts"]);
    ids = {
      family: family.id,
      child: child.id,
      device: device.id,
      owner: owner.id,
      coParent: coParent.id,
      guardianWithSocial: guardianWithSocial.id,
      guardianNoSocial: guardianNoSocial.id,
    };
  });

  afterAll(async () => {
    await app?.close();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  it("hides site names from a guardian without social across list, ack, and live grouped events, while keeping them for social guardian, co-parent, and owner", async () => {
    const wsNoSocial = await subscribeParent(ids.guardianNoSocial);
    const wsWithSocial = await subscribeParent(ids.guardianWithSocial);
    const wsCoParent = await subscribeParent(ids.coParent);
    const wsOwner = await subscribeParent(ids.owner);

    const t1 = new Date("2026-12-25T10:00:00Z");
    const t2 = new Date("2026-12-25T10:01:00Z");

    // Two attempts in the same window produce a grouped alert whose metadata carries domain,
    // reason suffix, blockGroup.attempts[].site, and dedupeKey.
    const first = await recordBlockedAttempt({
      childId: ids.child,
      familyId: ids.family,
      deviceId: ids.device,
      timeZone: "UTC",
      category: "web_threat",
      severity: "info",
      title: "Blocked site",
      body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
      metadata: { domain: HOST1, reason: `blocked_domain:${HOST1}` },
      siteNames: true,
      now: t1,
    });
    const second = await recordBlockedAttempt({
      childId: ids.child,
      familyId: ids.family,
      deviceId: ids.device,
      timeZone: "UTC",
      category: "web_threat",
      severity: "info",
      title: "Blocked site",
      body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
      metadata: { domain: HOST1, reason: `blocked_domain:${HOST1}` },
      siteNames: true,
      now: t2,
    });
    expect(second.alert.id).toBe(first.alert.id);
    expect(second.alert.attemptCount).toBe(2);

    await Promise.all([
      wsNoSocial.waitFor(() => wsNoSocial.frames.length >= 3),
      wsWithSocial.waitFor(() => wsWithSocial.frames.length >= 3),
      wsCoParent.waitFor(() => wsCoParent.frames.length >= 3),
      wsOwner.waitFor(() => wsOwner.frames.length >= 3),
    ]);

    // 1. Live events (single + grouped): guardian without social sees alerts with zero site names.
    for (const idx of [1, 2]) {
      const noSocialPayload = wsNoSocial.frames[idx].payload as Record<string, unknown>;
      expect(noSocialPayload.id).toBe(first.alert.id);
      expect(noSocialPayload.title).toBe("Blocked site");
      expect(noSocialPayload.dedupeKey).toBeNull();
      expect((noSocialPayload.metadata as Record<string, unknown>).domain).toBeUndefined();
      expect((noSocialPayload.metadata as Record<string, unknown>).reason).toBe("blocked_domain");
      expect((noSocialPayload.metadata as Record<string, unknown>).siteNameWithheld).toBe(true);
      expect((noSocialPayload.metadata as Record<string, unknown>).siteNameDeleted).toBeUndefined();
      expect(JSON.stringify(noSocialPayload)).not.toContain(HOST1);

      for (const permitted of [wsWithSocial, wsCoParent, wsOwner]) {
        expect(JSON.stringify(permitted.frames[idx].payload)).toContain(HOST1);
        expect(((permitted.frames[idx].payload as Record<string, unknown>).metadata as Record<string, unknown>).siteNameWithheld).toBeUndefined();
      }
    }
    expect(((wsNoSocial.frames[2].payload as any).metadata.blockGroup.attempts as unknown[]).length).toBe(2);
    expect(((wsOwner.frames[2].payload as any).metadata.blockGroup.attempts as Array<{ site?: string }>)[1].site).toBe(HOST1);

    // 2. GET /v1/alerts: same split across all four roles.
    for (const [parentId, expectSite] of [
      [ids.guardianNoSocial, false],
      [ids.guardianWithSocial, true],
      [ids.coParent, true],
      [ids.owner, true],
    ] as const) {
      const listRes = await app.inject({
        method: "GET",
        url: "/v1/alerts",
        headers: { authorization: `Bearer ${tokenFor(parentId)}` },
      });
      expect(listRes.statusCode).toBe(200);
      const item = listRes.json().items[0];
      expect(item.id).toBe(first.alert.id);
      expect(item.attemptCount).toBe(2);
      if (expectSite) {
        expect(JSON.stringify(item)).toContain(HOST1);
        expect(item.metadata.siteNameWithheld).toBeUndefined();
        expect(item.metadata.blockGroup.attempts).toHaveLength(2);
        expect(item.metadata.blockGroup.attempts[1].site).toBe(HOST1);
      } else {
        expect(item.dedupeKey).toBeNull();
        expect(item.metadata.domain).toBeUndefined();
        expect(item.metadata.reason).toBe("blocked_domain");
        expect(item.metadata.siteNameWithheld).toBe(true);
        expect(item.metadata.siteNameDeleted).toBeUndefined();
        expect(item.metadata.blockGroup.attempts).toHaveLength(2);
        expect(JSON.stringify(item)).not.toContain(HOST1);
      }
    }

    // 3. POST /v1/alerts/:id/ack: guardian without social receives the acknowledged alert without site names;
    // idempotent replay by guardian with social still sees the stored site names.
    const ackNoSocial = await app.inject({
      method: "POST",
      url: `/v1/alerts/${first.alert.id}/ack`,
      headers: { authorization: `Bearer ${tokenFor(ids.guardianNoSocial)}` },
    });
    expect(ackNoSocial.statusCode).toBe(200);
    expect(ackNoSocial.json().alert.acknowledged).toBe(true);
    expect(ackNoSocial.json().alert.dedupeKey).toBeNull();
    expect(ackNoSocial.json().alert.metadata.siteNameWithheld).toBe(true);
    expect(ackNoSocial.json().alert.metadata.siteNameDeleted).toBeUndefined();
    expect(JSON.stringify(ackNoSocial.json().alert)).not.toContain(HOST1);

    const replayWithSocial = await app.inject({
      method: "POST",
      url: `/v1/alerts/${first.alert.id}/ack`,
      headers: { authorization: `Bearer ${tokenFor(ids.guardianWithSocial)}` },
    });
    expect(replayWithSocial.statusCode).toBe(200);
    expect(replayWithSocial.json().alert.metadata.siteNameWithheld).toBeUndefined();
    expect(JSON.stringify(replayWithSocial.json().alert)).toContain(HOST1);

    // 4. Revoking `social` while the helper's WebSocket stays open: next live event has no site name.
    await prisma.parent.update({ where: { id: ids.guardianWithSocial }, data: { permissions: ["alerts"] } });
    const t3 = new Date("2026-12-25T11:30:00Z");
    const afterRevoke = await recordBlockedAttempt({
      childId: ids.child,
      familyId: ids.family,
      deviceId: ids.device,
      timeZone: "UTC",
      category: "web_threat",
      severity: "info",
      title: "Blocked site",
      body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
      metadata: { domain: HOST2, reason: `blocked_domain:${HOST2}` },
      siteNames: true,
      now: t3,
    });
    await Promise.all([
      wsWithSocial.waitFor(() => wsWithSocial.frames.some((f) => (f.payload as any)?.id === afterRevoke.alert.id)),
      wsOwner.waitFor(() => wsOwner.frames.some((f) => (f.payload as any)?.id === afterRevoke.alert.id)),
    ]);

    const revokedFrame = wsWithSocial.frames.find((f) => (f.payload as any)?.id === afterRevoke.alert.id)!;
    const ownerFrame = wsOwner.frames.find((f) => (f.payload as any)?.id === afterRevoke.alert.id)!;
    expect(JSON.stringify(revokedFrame.payload)).not.toContain(HOST2);
    expect((revokedFrame.payload as any).dedupeKey).toBeNull();
    expect((revokedFrame.payload as any).metadata.reason).toBe("blocked_domain");
    expect((revokedFrame.payload as any).metadata.siteNameWithheld).toBe(true);
    expect((revokedFrame.payload as any).metadata.siteNameDeleted).toBeUndefined();
    expect(JSON.stringify(ownerFrame.payload)).toContain(HOST2);
    expect((ownerFrame.payload as any).metadata.siteNameWithheld).toBeUndefined();

    wsNoSocial.ws.close();
    wsWithSocial.ws.close();
    wsCoParent.ws.close();
    wsOwner.ws.close();
  });
});
