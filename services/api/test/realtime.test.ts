import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createRequire } from "node:module";
import Fastify, { type FastifyInstance } from "fastify";
import fastifyJwt from "@fastify/jwt";
import fastifyWebsocket from "@fastify/websocket";
import { registerRealtime, WEBSOCKET_OPTIONS } from "../src/realtime/gateway.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

// The `ws` client is a transitive dependency of @fastify/websocket; resolve it from there so the
// test needs no extra devDependency and does not depend on Node 20's flagged global WebSocket.
const require = createRequire(import.meta.url);
const WebSocket = require(require.resolve("ws", { paths: [require.resolve("@fastify/websocket")] })) as typeof import("ws");

/** Real sockets need a listening server; `app.inject` cannot upgrade a connection. */
async function listen(): Promise<{ app: FastifyInstance; base: string }> {
  const app = Fastify({ logger: false });
  await app.register(fastifyJwt, { secret: "test-secret" });
  await app.register(fastifyWebsocket, WEBSOCKET_OPTIONS);
  registerRealtime(app);
  await app.listen({ port: 0, host: "127.0.0.1" });
  const addr = app.server.address() as { port: number };
  return { app, base: `127.0.0.1:${addr.port}` };
}

/** Collect frames (and the close event) from a client socket, in arrival order. */
function connect(url: string) {
  const ws = new WebSocket(url);
  const frames: Array<Record<string, unknown>> = [];
  let closeCode: number | null = null;
  ws.on("message", (data) => frames.push(JSON.parse(data.toString())));
  ws.on("close", (code) => { closeCode = code; });
  ws.on("error", () => {});
  const waitFor = (pred: () => boolean, ms = 3000) =>
    new Promise<void>((resolve, reject) => {
      const t0 = Date.now();
      const tick = () => {
        if (pred()) return resolve();
        if (Date.now() - t0 > ms) return reject(new Error(`timeout; frames=${JSON.stringify(frames)} close=${closeCode}`));
        setTimeout(tick, 10);
      };
      tick();
    });
  return { ws, frames, close: () => closeCode, waitFor };
}

/** The gateway's dedicated subscriber is the MockRedis on which psubscribe was called. */
function subscriberPmessageHandler(): (pattern: string, channel: string, message: string) => void {
  const sub = MockRedis.instances.find((r) => r.psubscribe.mock.calls.length > 0);
  if (!sub) throw new Error("gateway subscriber not found");
  const call = sub.on.mock.calls.find((c) => c[0] === "pmessage");
  if (!call) throw new Error("pmessage handler not registered");
  return call[1] as (pattern: string, channel: string, message: string) => void;
}

describe("realtime gateway — `ready` frame contract (TR-05)", () => {
  let app: FastifyInstance;
  let base: string;
  const store = new Map<string, string>();

  beforeEach(async () => {
    store.clear();
    resetPrismaMock(); // the default caller is an owner, whose frames are never withheld
    const redis = getRedis() as unknown as MockRedis;
    redis.get.mockImplementation(async (k: string) => store.get(k) ?? null);
    redis.set.mockImplementation(async (k: string, v: string) => { store.set(k, String(v)); return "OK"; });
    redis.del.mockImplementation(async (...ks: string[]) => ks.reduce((n, k) => n + (store.delete(k) ? 1 : 0), 0));
    ({ app, base } = await listen());
  });
  afterEach(async () => { await app.close(); });

  it("sends {type:'ready', familyId, ts} as the FIRST frame right after the ticket is consumed", async () => {
    const token = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent" });
    const t = await app.inject({ method: "POST", url: "/v1/ws-ticket", headers: { authorization: `Bearer ${token}` } });
    expect(t.statusCode).toBe(200);
    const ticket = t.json().ticket as string;
    expect(JSON.parse(store.get(`ws:ticket:${ticket}`) ?? "{}")).toMatchObject({ familyId: "fam-1", parentId: "parent-1" });

    const c = connect(`ws://${base}/v1/ws?ticket=${encodeURIComponent(ticket)}`);
    await c.waitFor(() => c.frames.length >= 1);
    expect(c.frames[0]).toMatchObject({ type: "ready", familyId: "fam-1" });
    expect(typeof c.frames[0].ts).toBe("string");
    expect(Number.isNaN(Date.parse(c.frames[0].ts as string))).toBe(false);
    // Single use: the ticket is gone once the socket is registered.
    expect(store.has(`ws:ticket:${ticket}`)).toBe(false);
    c.ws.close();
  });

  it("delivers a family event AFTER ready, and only to that family's sockets", async () => {
    const token = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent" });
    const ticket = (await app.inject({ method: "POST", url: "/v1/ws-ticket", headers: { authorization: `Bearer ${token}` } })).json().ticket as string;
    const c = connect(`ws://${base}/v1/ws?ticket=${encodeURIComponent(ticket)}`);
    await c.waitFor(() => c.frames.length >= 1);

    const pmessage = subscriberPmessageHandler();
    pmessage("family:*:events", "family:fam-OTHER:events", JSON.stringify({ type: "alert", payload: { title: "not mine" } }));
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "mine" } }));
    await c.waitFor(() => c.frames.length >= 2);
    expect(c.frames.map((f) => f.type)).toEqual(["ready", "alert"]);
    expect((c.frames[1].payload as { title: string }).title).toBe("mine");
    c.ws.close();
  });

  // ADR-0051 §4: a ticket or a socket from before is worth nothing while the required address is unconfirmed.
  it("closes the live connection of an account that must confirm its address, and keeps a legacy one", async () => {
    const row = { role: "guardian", permissions: ["alerts"], familyId: "fam-1", emailVerifiedAt: null };
    const open = async () => {
      const token = app.jwt.sign({ sub: "guardian-1", familyId: "fam-1", role: "parent" });
      const ticket = (await app.inject({ method: "POST", url: "/v1/ws-ticket", headers: { authorization: `Bearer ${token}` } })).json().ticket as string;
      return connect(`ws://${base}/v1/ws?ticket=${encodeURIComponent(ticket)}`);
    };
    prismaMock.parent.findUnique.mockResolvedValue({ ...row, emailVerificationRequiredAt: new Date(0) });
    const refused = await open();
    await refused.waitFor(() => refused.frames.length >= 1);
    const event = JSON.stringify({ type: "alert", payload: { title: "a child's alert" } });
    subscriberPmessageHandler()("family:*:events", "family:fam-1:events", event);
    await refused.waitFor(() => refused.close() !== null);
    expect(refused.close()).toBe(4001);
    expect(refused.frames.map((f) => f.type)).toEqual(["ready"]); // which says nothing about a child

    prismaMock.parent.findUnique.mockResolvedValue({ ...row, emailVerificationRequiredAt: null });
    const legacy = await open();
    await legacy.waitFor(() => legacy.frames.length >= 1);
    subscriberPmessageHandler()("family:*:events", "family:fam-1:events", event);
    await legacy.waitFor(() => legacy.frames.length >= 2);
    expect(legacy.frames.map((f) => f.type)).toEqual(["ready", "alert"]);
    legacy.ws.close();
  });

  it("closes an invalid ticket with 4001 and never sends ready", async () => {
    const c = connect(`ws://${base}/v1/ws?ticket=${encodeURIComponent("nope-" + Date.now())}`);
    await c.waitFor(() => c.close() !== null);
    expect(c.close()).toBe(4001);
    expect(c.frames).toEqual([]);
  });

  // Issue #120: the legacy `?token=<jwt>` handshake is removed. A stale client must get a
  // JSON 401 that names the reason, not a silent 404 (the websocket plugin's non-upgrade reply).
  it("refuses a parent JWT in the query string with HTTP 401 ticket_required", async () => {
    const token = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent" });
    const res = await app.inject({ method: "GET", url: `/v1/ws?token=${encodeURIComponent(token)}` });
    expect(res.statusCode).toBe(401);
    expect(res.json()).toMatchObject({ error: "ticket_required" });
  });

  it("refuses a device JWT in the query string with HTTP 401 ticket_required", async () => {
    const token = app.jwt.sign({ sub: "dev-1", deviceId: "dev-1", childId: "child-1", familyId: "fam-1", role: "device" });
    const res = await app.inject({ method: "GET", url: `/v1/ws?token=${encodeURIComponent(token)}` });
    expect(res.statusCode).toBe(401);
    expect(res.json()).toMatchObject({ error: "ticket_required" });
  });

  // Plan 2.7 Q4 (Claude, #329, 2026-10-23): a purpose-scoped token is not a bearer credential (#146).
  // Before the fix it reached the role check and got 403 parent_role_required; now it is 401 like
  // every other route. A purpose token that also carries role "parent" is the case the role check
  // alone would have let through, so it is the one that proves the order of the checks.
  it("refuses a purpose-scoped token at /v1/ws-ticket with 401 unauthorized, and mints no ticket", async () => {
    for (const purpose of ["password_reset", "mfa_recovery", "mfa_reset_confirm", "mfa_reset_cancel"]) {
      for (const claims of [{ sub: "parent-1", purpose }, { sub: "parent-1", familyId: "fam-1", role: "parent", purpose }]) {
        const token = app.jwt.sign(claims);
        const res = await app.inject({ method: "POST", url: "/v1/ws-ticket", headers: { authorization: `Bearer ${token}` } });
        expect(res.statusCode).toBe(401);
        expect(res.json()).toEqual({ error: "unauthorized" });
      }
    }
    expect([...store.keys()].some((k) => k.startsWith("ws:ticket:"))).toBe(false);
  });

  // Plan 2.7 F5 (Claude, #329): the ticket opens the family's live socket, so ws-ticket checks the
  // parent's sessions version itself — this harness registers no global hook. Before F5 the stale token
  // got a ticket (200). Mutant: delete the isParentSessionLive check in gateway.ts -> 200.
  it("refuses a parent whose session was revoked (401 session_revoked) and mints no ticket", async () => {
    store.set("auth:session-version:parent-1", "2");
    const stale = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent", jti: "c".repeat(32), sv: 1 });
    const res = await app.inject({ method: "POST", url: "/v1/ws-ticket", headers: { authorization: `Bearer ${stale}` } });
    expect(res.statusCode).toBe(401);
    expect(res.json()).toEqual({ error: "session_revoked" });
    expect([...store.keys()].some((k) => k.startsWith("ws:ticket:"))).toBe(false);

    const current = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent", jti: "d".repeat(32), sv: 2 });
    const ok = await app.inject({ method: "POST", url: "/v1/ws-ticket", headers: { authorization: `Bearer ${current}` } });
    expect(ok.statusCode).toBe(200);
  });

  it("refuses a handshake with no ticket with HTTP 401 ticket_required", async () => {
    const res = await app.inject({ method: "GET", url: "/v1/ws" });
    expect(res.statusCode).toBe(401);
    expect(res.json()).toMatchObject({ error: "ticket_required" });
  });

  // ADR-0014 amendment, decision 3 second half (#402): the frame a guardian may not read is not sent.
  const subscribe = async (sub: string) => {
    const token = app.jwt.sign({ sub, familyId: "fam-1", role: "parent" });
    const ticket = (await app.inject({ method: "POST", url: "/v1/ws-ticket", headers: { authorization: `Bearer ${token}` } })).json().ticket as string;
    const c = connect(`ws://${base}/v1/ws?ticket=${encodeURIComponent(ticket)}`);
    await c.waitFor(() => c.frames.length >= 1);
    return c;
  };

  it("does not send an alert frame to a guardian without `alerts`, and still sends `ready`", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ role: "guardian", permissions: ["location"], familyId: "fam-1" });
    const c = await subscribe("guardian-1");

    const pmessage = subscriberPmessageHandler();
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "not for you" } }));
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "location", payload: { lat: 1 } }));
    await c.waitFor(() => c.frames.length >= 2);

    // The `location` frame arrives because this guardian holds `location`; the `alert` one never does.
    expect(c.frames.map((f) => f.type)).toEqual(["ready", "location"]);
    c.ws.close();
  });

  // Issue #672 review (Fable B1): `alerts` decides whether the frame is sent, `location` whether the
  // child's place travels in it. Withholding the frame would hide an SOS from the person given the alerts;
  // sending the place would hand a guardian data their invite never covered.
  it("sends an alert frame without the location keys to a guardian holding `alerts` but not `location`", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ role: "guardian", permissions: ["alerts"], familyId: "fam-1" });
    const guardian = await subscribe("guardian-5");

    const pmessage = subscriberPmessageHandler();
    pmessage(
      "family:*:events",
      "family:fam-1:events",
      JSON.stringify({
        type: "alert",
        payload: { id: "a-sos", category: "sos", metadata: { deviceId: "dev-1", lat: 25.2769, lng: 51.5211, accuracyM: 12, takenAt: "2026-11-13T19:11:00.000Z", ageSeconds: 300 } },
      }),
    );
    await guardian.waitFor(() => guardian.frames.length >= 2);

    expect(guardian.frames.map((f) => f.type)).toEqual(["ready", "alert"]);
    const payload = guardian.frames[1].payload as Record<string, unknown>;
    expect(payload.id).toBe("a-sos");
    expect(payload.metadata).toEqual({ deviceId: "dev-1" });
    guardian.ws.close();
  });

  it("sends nothing at all to a guardian with no permissions, even when the alert carries a place (Fable s17)", async () => {
    // The other half of B1. An alert that CARRIES a place takes the double-gate branch (alerts, then
    // location), and that branch is the one where a mistake shows up as data rather than as silence: if
    // the `alerts` check were dropped, a guardian invited to nothing would receive a child's coordinates.
    prismaMock.parent.findUnique.mockResolvedValue({ role: "guardian", permissions: [], familyId: "fam-1" });
    const guardian = await subscribe("guardian-7");

    const pmessage = subscriberPmessageHandler();
    pmessage(
      "family:*:events",
      "family:fam-1:events",
      JSON.stringify({
        type: "alert",
        payload: { id: "a-sos", category: "sos", metadata: { deviceId: "dev-1", lat: 25.2769, lng: 51.5211, accuracyM: 12 } },
      }),
    );
    // Give the frame's permission lookups time to settle, then assert the socket saw nothing but `ready`.
    await new Promise((resolve) => setTimeout(resolve, 150));

    expect(guardian.frames.map((f) => f.type)).toEqual(["ready"]);
    guardian.ws.close();
  });

  it("sends the place in an alert frame to a guardian holding `location` too", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ role: "guardian", permissions: ["alerts", "location"], familyId: "fam-1" });
    const guardian = await subscribe("guardian-6");

    const pmessage = subscriberPmessageHandler();
    pmessage(
      "family:*:events",
      "family:fam-1:events",
      JSON.stringify({ type: "alert", payload: { id: "a-sos", metadata: { deviceId: "dev-1", lat: 25.2769, lng: 51.5211 } } }),
    );
    await guardian.waitFor(() => guardian.frames.length >= 2);

    const payload = guardian.frames[1].payload as Record<string, unknown>;
    expect(payload.metadata).toMatchObject({ lat: 25.2769, lng: 51.5211 });
    guardian.ws.close();
  });

  it("sends which app is used right now only to a guardian who holds `social`", async () => {
    // Mutant: leave `live_activity` out of EVENT_PERMISSION; an unlisted type goes to everybody.
    const frame = JSON.stringify({ type: "live_activity", payload: { childId: "child-1", app: "YouTube" } });
    const next = JSON.stringify({ type: "consent_revoked", payload: { childId: "child-1" } });
    for (const [permissions, types] of [
      [["alerts", "location"], ["ready", "consent_revoked"]],
      [["social"], ["ready", "live_activity", "consent_revoked"]],
    ] as const) {
      prismaMock.parent.findUnique.mockResolvedValue({ role: "guardian", permissions, familyId: "fam-1" });
      const c = await subscribe(`guardian-${permissions[0]}`);
      subscriberPmessageHandler()("family:*:events", "family:fam-1:events", frame);
      subscriberPmessageHandler()("family:*:events", "family:fam-1:events", next);
      await c.waitFor(() => c.frames.length >= types.length);
      expect(c.frames.map((f) => f.type).sort()).toEqual([...types].sort());
      c.ws.close();
    }
  });

  it("sends an alert frame to a guardian that holds `alerts`, and to a co-parent with no permissions", async () => {
    prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) =>
      where.id === "guardian-2" ? { role: "guardian", permissions: ["alerts"], familyId: "fam-1" } : { role: "co-parent", permissions: [], familyId: "fam-1" },
    );
    const guardian = await subscribe("guardian-2");
    const coparent = await subscribe("coparent-1");

    const pmessage = subscriberPmessageHandler();
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "for you" } }));
    await guardian.waitFor(() => guardian.frames.length >= 2);
    await coparent.waitFor(() => coparent.frames.length >= 2);

    expect(guardian.frames.map((f) => f.type)).toEqual(["ready", "alert"]);
    expect(coparent.frames.map((f) => f.type)).toEqual(["ready", "alert"]);
    guardian.ws.close();
    coparent.ws.close();
  });

  // osra-security#99 (#1316): `sos_reminder` and `sos_dismissed` belong to the `alerts` permission class
  // (never delivered to a guardian lacking `alerts`, and `sos_reminder` also strips location metadata as
  // defense-in-depth for a guardian lacking `location`).
  // Mutant: delete `sos_reminder` or `sos_dismissed` from `EVENT_PERMISSION` in `realtime/gateway.ts`
  // -> `guardianNoAlerts` receives the SOS frame(s) and fails the assertion below.
  it("gates sos_reminder and sos_dismissed across guardian-no-alerts, guardian-alerts-only, and owner sockets", async () => {
    prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => {
      if (where.id === "guardian-no-alerts") return { role: "guardian", permissions: ["location"], familyId: "fam-1" };
      if (where.id === "guardian-alerts-only") return { role: "guardian", permissions: ["alerts"], familyId: "fam-1" };
      return { role: "owner", permissions: [], familyId: "fam-1" };
    });

    const guardianNoAlerts = await subscribe("guardian-no-alerts");
    const guardianAlertsOnly = await subscribe("guardian-alerts-only");
    const owner = await subscribe("owner-sos-1");

    const pmessage = subscriberPmessageHandler();
    // 1. Minimal typed reminder (plus a defense-in-depth frame carrying location metadata) and dismissal.
    pmessage(
      "family:*:events",
      "family:fam-1:events",
      JSON.stringify({
        type: "sos_reminder",
        payload: {
          alertId: "sos-1",
          childId: "child-1",
          seq: 2,
          sosDeliveryId: "22222222-2222-4222-8222-222222222222",
        },
      }),
    );
    pmessage(
      "family:*:events",
      "family:fam-1:events",
      JSON.stringify({
        type: "sos_reminder",
        payload: {
          alertId: "sos-1",
          childId: "child-1",
          seq: 3,
          sosDeliveryId: "33333333-3333-4333-8333-333333333333",
          metadata: { deviceId: "dev-1", lat: 25.2769, lng: 55.29624, accuracyM: 10 },
        },
      }),
    );
    pmessage(
      "family:*:events",
      "family:fam-1:events",
      JSON.stringify({ type: "sos_dismissed", payload: { alertId: "sos-1" } }),
    );
    // Sentinel `location` frame proves `guardianNoAlerts` is live and only SOS frames were withheld.
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "location", payload: { lat: 1 } }));

    await guardianNoAlerts.waitFor(() => guardianNoAlerts.frames.length >= 2);
    await guardianAlertsOnly.waitFor(() => guardianAlertsOnly.frames.length >= 4);
    await owner.waitFor(() => owner.frames.length >= 5);

    expect(guardianNoAlerts.frames.map((f) => f.type)).toEqual(["ready", "location"]);
    // `guardianAlertsOnly` receives both `sos_reminder` frames and `sos_dismissed` (the location-bearing
    // defense-in-depth frame runs an extra async `location` check so it may settle after `sos_dismissed`).
    expect(guardianAlertsOnly.frames[0].type).toBe("ready");
    expect(guardianAlertsOnly.frames.slice(1).map((f) => f.type).sort()).toEqual([
      "sos_dismissed",
      "sos_reminder",
      "sos_reminder",
    ]);
    // Defense-in-depth: even if a reminder carried metadata coordinates, the gateway strips them for alerts-only guardians.
    const locBearingReminder = guardianAlertsOnly.frames.find(
      (f) => f.type === "sos_reminder" && (f.payload as { seq?: number })?.seq === 3,
    )?.payload as { metadata?: Record<string, unknown> } | undefined;
    expect(locBearingReminder?.metadata).toEqual({ deviceId: "dev-1" });

    // Owner receives minimal reminder identifiers and dismissal untouched.
    expect(owner.frames.map((f) => f.type)).toEqual([
      "ready",
      "sos_reminder",
      "sos_reminder",
      "sos_dismissed",
      "location",
    ]);
    expect(owner.frames[1].payload).toEqual({
      alertId: "sos-1",
      childId: "child-1",
      seq: 2,
      sosDeliveryId: "22222222-2222-4222-8222-222222222222",
    });

    guardianNoAlerts.ws.close();
    guardianAlertsOnly.ws.close();
    owner.ws.close();
  });

  // #1515: `alert_acknowledged` belongs to the `alerts` permission class so a second parent's
  // Home card clears live without leaking alert lifecycles to guardians lacking `alerts`.
  // Mutant: delete `alert_acknowledged: "alerts"` from `EVENT_PERMISSION` in `realtime/gateway.ts`
  // -> `guardianNoAlerts` receives `alert_acknowledged` and fails the assertion below.
  it("gates alert_acknowledged behind the alerts permission (#1515)", async () => {
    prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => {
      if (where.id === "guardian-no-alerts-ack") return { role: "guardian", permissions: ["location"], familyId: "fam-1" };
      if (where.id === "guardian-alerts-only-ack") return { role: "guardian", permissions: ["alerts"], familyId: "fam-1" };
      return { role: "owner", permissions: [], familyId: "fam-1" };
    });

    const guardianNoAlerts = await subscribe("guardian-no-alerts-ack");
    const guardianAlertsOnly = await subscribe("guardian-alerts-only-ack");
    const owner = await subscribe("owner-ack-1");

    const pmessage = subscriberPmessageHandler();
    pmessage(
      "family:*:events",
      "family:fam-1:events",
      JSON.stringify({
        type: "alert_acknowledged",
        payload: { alertId: "tamper-1", childId: "child-1", category: "tamper" },
      }),
    );
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "location", payload: { lat: 1 } }));

    await guardianNoAlerts.waitFor(() => guardianNoAlerts.frames.length >= 2);
    await guardianAlertsOnly.waitFor(() => guardianAlertsOnly.frames.length >= 2);
    await owner.waitFor(() => owner.frames.length >= 3);

    expect(guardianNoAlerts.frames.map((f) => f.type)).toEqual(["ready", "location"]);
    expect(guardianAlertsOnly.frames.map((f) => f.type)).toEqual(["ready", "alert_acknowledged"]);
    expect(owner.frames.map((f) => f.type)).toEqual(["ready", "alert_acknowledged", "location"]);

    guardianNoAlerts.ws.close();
    guardianAlertsOnly.ws.close();
    owner.ws.close();
  });
  // #402 ruling: a guardian socket is checked on every gated frame, and the check fails closed.
  const settle = () => new Promise((r) => setTimeout(r, 50));

  it("stops alert frames on an open socket as soon as the guardian's `alerts` is removed", async () => {
    let permissions = ["alerts", "location"];
    prismaMock.parent.findUnique.mockImplementation(async () => ({ role: "guardian", permissions, familyId: "fam-1" }));
    const c = await subscribe("guardian-3");
    const pmessage = subscriberPmessageHandler();

    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "before" } }));
    await c.waitFor(() => c.frames.length >= 2);

    permissions = ["location"]; // the owner edits the invite; the socket stays open
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "after" } }));
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "location", payload: { childId: "c" } }));
    await c.waitFor(() => c.frames.length >= 3);
    await settle();

    expect(c.frames.map((f) => f.type)).toEqual(["ready", "alert", "location"]);
    c.ws.close();
  });

  it("withholds a gated frame when the database cannot answer, and still sends an ungated one", async () => {
    prismaMock.parent.findUnique.mockResolvedValueOnce({ role: "guardian", permissions: ["alerts"], familyId: "fam-1" });
    const c = await subscribe("guardian-4");
    prismaMock.parent.findUnique.mockRejectedValue(new Error("db down"));
    const pmessage = subscriberPmessageHandler();

    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "x" } }));
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "consent_revoked", payload: {} }));
    await settle();

    // osra-security#4 tightened this row: the session check runs for EVERY frame, so a database that
    // cannot answer withdraws everything, not only the gated types. Sending an ungated frame while the
    // session is unconfirmed is the hole this change closes — `consent_revoked` used to arrive here.
    expect(c.frames.map((f) => f.type)).toEqual(["ready"]);
    // Decision 3: an error withholds the frame but keeps the socket open, and the failure is not cached,
    // so the next frame after the database recovers is delivered.
    expect(c.close()).toBeNull();
    prismaMock.parent.findUnique.mockResolvedValue({ role: "guardian", permissions: ["alerts"], familyId: "fam-1" });
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "after recovery" } }));
    await c.waitFor(() => c.frames.length >= 2);
    expect(c.frames.map((f) => f.type)).toEqual(["ready", "alert"]);
    c.ws.close();
  });

  it("closes the socket with 4001 when the guardian's parent row no longer exists", async () => {
    prismaMock.parent.findUnique.mockResolvedValueOnce({ role: "guardian", permissions: ["alerts"], familyId: "fam-1" });
    const c = await subscribe("guardian-5");
    prismaMock.parent.findUnique.mockResolvedValue(null);
    const pmessage = subscriberPmessageHandler();

    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "x" } }));
    await c.waitFor(() => c.close() !== null);

    expect(c.close()).toBe(4001);
    expect(c.frames.map((f) => f.type)).toEqual(["ready"]);
  });

  // osra-security#4: the socket re-checks the session on every frame. This is the invite-move variant — a
  // parent re-homed to another family — which needs no session-internals mock and shows the same property:
  // a frame the socket is no longer entitled to is not sent, and the socket is closed with 4001.
  it("stops frames and closes 4001 when the parent no longer belongs to the socket's family", async () => {
    prismaMock.parent.findUnique.mockResolvedValueOnce({ role: "owner", familyId: "fam-1" });
    const c = await subscribe("parent-9");
    prismaMock.parent.findUnique.mockResolvedValue({ role: "owner", familyId: "fam-OTHER" });

    const pmessage = subscriberPmessageHandler();
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "must not arrive" } }));
    await settle();

    expect(c.frames.map((f) => f.type)).toEqual(["ready"]);
    expect(c.close()).toBe(4001);
    c.ws.close();
  });

  // osra-security#4 decision 6 (#414 review): the rows below pin the session half of the check, which the
  // family-move row above cannot see. Each one goes red when that half is removed or loosened.
  const subscribeWithSession = async (sub: string, claims: { jti: string; sv: number }) => {
    const token = app.jwt.sign({ sub, familyId: "fam-1", role: "parent", ...claims });
    const ticket = (await app.inject({ method: "POST", url: "/v1/ws-ticket", headers: { authorization: `Bearer ${token}` } })).json().ticket as string;
    const c = connect(`ws://${base}/v1/ws?ticket=${encodeURIComponent(ticket)}`);
    await c.waitFor(() => c.frames.length >= 1);
    return c;
  };

  it("an owner's open socket gets no frame and closes 4001 once its session is revoked (logout-all)", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ role: "owner", familyId: "fam-1" });
    store.set("auth:session-version:owner-1", "1");
    const c = await subscribeWithSession("owner-1", { jti: "e".repeat(32), sv: 1 });
    const pmessage = subscriberPmessageHandler();

    // Live session: the frame arrives (the control).
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "before" } }));
    await c.waitFor(() => c.frames.length >= 2);

    // logout-all bumps the counter. Past the cache window the next frame must not arrive.
    store.set("auth:session-version:owner-1", "2");
    const realNow = Date.now.bind(Date);
    const clock = vi.spyOn(Date, "now").mockImplementation(() => realNow() + 5_001);
    try {
      pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "must not arrive" } }));
      await c.waitFor(() => c.close() !== null);
    } finally {
      clock.mockRestore();
    }
    expect(c.frames.map((f) => f.type)).toEqual(["ready", "alert"]);
    expect(c.close()).toBe(4001);
  });

  it("re-reads the session once per 5 s window per socket, however many frames arrive", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ role: "owner", familyId: "fam-1" });
    store.set("auth:session-version:owner-2", "1");
    const c = await subscribeWithSession("owner-2", { jti: "f".repeat(32), sv: 1 });
    const pmessage = subscriberPmessageHandler();
    const familyReads = () => prismaMock.parent.findUnique.mock.calls.filter((a) => a[0]?.select?.familyId).length;

    // A burst of three frames: one read between them, and the frames arrive in publish order.
    for (const n of [1, 2, 3]) pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { n } }));
    await c.waitFor(() => c.frames.length >= 4);
    expect(familyReads()).toBe(1);
    expect(c.frames.slice(1).map((f) => (f.payload as { n: number }).n)).toEqual([1, 2, 3]);

    // Past the window: a second read.
    const realNow = Date.now.bind(Date);
    const clock = vi.spyOn(Date, "now").mockImplementation(() => realNow() + 5_001);
    try {
      pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { n: 4 } }));
      await c.waitFor(() => c.frames.length >= 5);
    } finally {
      clock.mockRestore();
    }
    expect(familyReads()).toBe(2);
    c.ws.close();
  });

  it("a token from before the session counter (no `sv`) is judged by its `iat`, so logout-all still closes it", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ role: "owner", familyId: "fam-1" });
    const token = app.jwt.sign({ sub: "owner-3", familyId: "fam-1", role: "parent" });
    const ticket = (await app.inject({ method: "POST", url: "/v1/ws-ticket", headers: { authorization: `Bearer ${token}` } })).json().ticket as string;
    const c = connect(`ws://${base}/v1/ws?ticket=${encodeURIComponent(ticket)}`);
    await c.waitFor(() => c.frames.length >= 1);
    const pmessage = subscriberPmessageHandler();

    // The legacy revocation epoch: every token issued at or before this second is dead.
    store.set("auth:invalid-before:owner-3", String(Math.floor(Date.now() / 1000) + 1));
    const realNow = Date.now.bind(Date);
    const clock = vi.spyOn(Date, "now").mockImplementation(() => realNow() + 5_001);
    try {
      pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "must not arrive" } }));
      await c.waitFor(() => c.close() !== null);
    } finally {
      clock.mockRestore();
    }
    expect(c.frames.map((f) => f.type)).toEqual(["ready"]);
    expect(c.close()).toBe(4001);
  });

  it("closes only the connection that sends more than 1 KB, and the server keeps serving the others", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ role: "owner", familyId: "fam-1" });
    const c = await subscribe("parent-7");
    const other = await subscribe("parent-8");

    c.ws.send("x".repeat(1024));
    await settle();
    expect(c.close()).toBeNull();
    c.ws.send("x".repeat(1025));
    await c.waitFor(() => c.close() !== null);
    expect(c.close()).toBe(1009);

    subscriberPmessageHandler()("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "after" } }));
    await other.waitFor(() => other.frames.length >= 2);
    expect(other.close()).toBeNull();
    other.ws.close();
  });

  it("refuses a bare familyId ticket (decision 1: the ticket must carry the session)", async () => {
    store.set("ws:ticket:legacy", "fam-1");
    const c = connect(`ws://${base}/v1/ws?ticket=legacy`);
    await c.waitFor(() => c.close() !== null);
    expect(c.close()).toBe(4001);
    expect(c.frames).toEqual([]);
  });

  // osra-security#4 item 3: the theft case should not get the five-second cache window. `logout-all`
  // publishes a `session_revoked` signal naming the parent; the gateway closes that parent's sockets at once
  // and forwards nothing (it is a control frame, not family data).
  it("closes the revoked parent's sockets immediately on a session_revoked signal, and forwards nothing", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ role: "owner", familyId: "fam-1" });
    const c = await subscribe("parent-7");
    const other = await subscribe("parent-8"); // same family, not revoked

    const pmessage = subscriberPmessageHandler();
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "session_revoked", payload: { parentId: "parent-7" } }));
    await settle();

    expect(c.frames.map((f) => f.type)).toEqual(["ready"]);
    expect(c.close()).toBe(4001);
    // The other parent's socket stays open, never sees the signal, and still gets the family's next frame.
    pmessage("family:*:events", "family:fam-1:events", JSON.stringify({ type: "alert", payload: { title: "after" } }));
    await other.waitFor(() => other.frames.length >= 2);
    expect(other.frames.map((f) => f.type)).toEqual(["ready", "alert"]);
    expect(other.close()).toBeNull();
    c.ws.close();
    other.ws.close();
  });
});
