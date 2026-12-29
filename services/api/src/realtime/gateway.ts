import { randomUUID } from "node:crypto";
import type { FastifyBaseLogger, FastifyInstance } from "fastify";
import { Redis } from "ioredis";
import { getRedis } from "../redis.js";
import { prisma } from "../db.js";
import { isBearerSession, isParentSessionLive } from "../lib/sessions.js";
import { withoutAlertLocation } from "../lib/alertLocation.js";
import { scrubRealtimeEvent } from "../lib/searchAlertPublic.js";

// The gateway needs a DEDICATED subscriber connection (psubscribe switches a connection
// into subscriber mode); publishing reuses the shared lazy publisher via getRedis().
const subscriber = new Redis(process.env.REDIS_URL ?? "redis://localhost:6379");
const socketsByFamily = new Map<string, Set<any>>();

/**
 * The permission each family event type needs from a **guardian** (ADR-0014 amendment, decision 3).
 * Owners and co-parents are unaffected, so only these are listed; an event type absent here is
 * never withheld. `alert_acknowledged`, `sos_reminder`, and `sos_dismissed` are alert-family
 * lifecycle events and require `alerts` (osra-security#99, #1515).
 */
const EVENT_PERMISSION: Record<string, "alerts" | "location" | "social"> = {
  alert: "alerts",
  alert_acknowledged: "alerts",
  sos_reminder: "alerts",
  sos_dismissed: "alerts",
  location: "location",
  live_activity: "social",
};

/**
 * Who one socket belongs to, settled at connect. `open` means an owner or co-parent: their reads are
 * not gated, so no frame is ever withheld from them. Everyone else (a guardian, a ticket from before
 * this change, a parent the database could not answer for) is checked again on every gated frame.
 */
type SocketReader = {
  parentId: string | null;
  /** From the ticket: what `isParentSessionLive` needs, and the family the socket subscribed to. */
  familyId: string;
  jti: string | null;
  sv: number | null;
  /** A token from before the session counter has no `sv`; its revocation is judged by `iat` instead. */
  iat: number | null;
  open: boolean;
  /** When the session was last confirmed, for the short per-socket cache (osra-security#4). */
  checkedAt: number;
  /**
   * The check in flight, shared by every frame that arrives while it runs. Without it each frame of a burst
   * reads the database again, and two reads can settle out of order, so frames would reach the client out
   * of order. Awaiting one promise keeps them in publish order.
   */
  inflight: Promise<boolean> | null;
};

const socketReaders = new WeakMap<object, SocketReader>();

async function readerFor(ticket: { familyId: string; parentId: string | null; jti: string | null; sv: number | null; iat: number | null }): Promise<SocketReader> {
  const base = { parentId: ticket.parentId, familyId: ticket.familyId, jti: ticket.jti, sv: ticket.sv, iat: ticket.iat, checkedAt: 0, inflight: null };
  if (!ticket.parentId) return { ...base, open: false };
  try {
    const row = await prisma.parent.findUnique({ where: { id: ticket.parentId }, select: { role: true } });
    if (row && row.role !== "guardian") return { ...base, open: true };
  } catch {
    // Unknown is not open: the frame-time check below decides, and it fails closed.
  }
  return { ...base, open: false };
}

/** How long a confirmed session is trusted before it is read again (osra-security#4). */
const SESSION_RECHECK_MS = 5_000;

/**
 * osra-security#4: a socket re-checks its session **before every frame**, for every role.
 *
 * The ticket is authorised once at mint time, so `logout-all`, a password reset, an MFA change or an invite
 * move used to leave an already-open socket subscribed — a stolen session kept receiving the family's live
 * alerts, title and body, until the attacker closed it. Two facts are re-read here, cached for a few seconds
 * so the cost is bounded: the session is still live (`jti`/`sv`), and the parent still belongs to the family
 * the socket subscribed to.
 *
 * Fails closed: no reader, a dead session, a moved parent or a database error all mean no frame, and a socket
 * whose session is gone is closed with 4001.
 */
async function sessionLive(ws: { close: (code: number, reason: string) => void }, reader: SocketReader | undefined): Promise<boolean> {
  if (!reader?.parentId) return false;
  if (Date.now() - reader.checkedAt < SESSION_RECHECK_MS) return true;
  if (!reader.inflight) {
    reader.inflight = checkSession(ws, reader, reader.parentId).finally(() => {
      reader.inflight = null;
    });
  }
  return reader.inflight;
}

async function checkSession(ws: { close: (code: number, reason: string) => void }, reader: SocketReader, parentId: string): Promise<boolean> {
  try {
    const claims = { sub: parentId, jti: reader.jti ?? undefined, sv: reader.sv ?? undefined, iat: reader.iat ?? undefined };
    if (!(await isParentSessionLive(claims))) {
      ws.close(4001, "unauthorized");
      return false;
    }
    const row = await prisma.parent.findUnique({
      where: { id: parentId }, select: { familyId: true, emailVerifiedAt: true, emailVerificationRequiredAt: true },
    });
    // The ticket route refuses an account whose required address isn't confirmed. A socket from before doesn't go on either.
    if (!row || row.familyId !== reader.familyId || (row.emailVerificationRequiredAt && !row.emailVerifiedAt)) {
      ws.close(4001, "unauthorized");
      return false;
    }
    reader.checkedAt = Date.now();
    return true;
  } catch {
    return false;
  }
}

/**
 * The delivery-time check for a socket that is not `open` (#402 ruling): the parent row is read for
 * each gated frame, so removing a guardian's permission stops frames on a socket that is already open.
 * It fails closed: no parent id, a database error or a missing permission withholds the frame, and a
 * parent row that no longer exists also closes the socket.
 */
async function mayRead(ws: { close: (code: number, reason: string) => void }, reader: SocketReader | undefined, permission: string): Promise<boolean> {
  if (!reader?.parentId) return false;
  try {
    const row = await prisma.parent.findUnique({ where: { id: reader.parentId }, select: { role: true, permissions: true } });
    if (!row) {
      ws.close(4001, "unauthorized");
      return false;
    }
    return row.role !== "guardian" || row.permissions.includes(permission);
  } catch {
    return false;
  }
}

/**
 * Issue #350: a delivery miss on this path used to leave no evidence at all — the publish was a bare
 * `redis.publish` with its return value dropped, and the subscriber installed `on("error", () => {})`,
 * so a reconnect window (the likeliest way a frame is dropped) was silent by construction. A reviewer
 * could not tell "never published" from "published with nobody listening" from "delivered, the client
 * missed it". The two lines below and the error handler close that gap.
 *
 * The logger is Fastify's own, handed in by `registerRealtime` — the same pino instance, at the same
 * `LOG_LEVEL`, that writes the request lines. No second logging stack. Until a process calls
 * `registerRealtime` there is no logger and nothing is written; that window is boot only, because
 * `src/server.ts` calls it before `listen()`.
 *
 * Every field here is `familyId`, the event `type` and a count. Never the payload, a ticket, an id or
 * an address — those lines reach the same sink as the access log.
 */
let gatewayLog: FastifyBaseLogger | null = null;

let subscriberErrors = 0;

/**
 * Issue #350: this handler used to be `() => {}`. A reconnect is logged at `warn` with the error and a
 * running count, and the subscriber is left alone — ioredis retries by itself, and throwing from here
 * would only kill the process that is holding every family's socket.
 */
subscriber.on("error", (err) => {
  subscriberErrors += 1;
  gatewayLog?.warn({ err, subscriberErrors }, "realtime subscriber error (ioredis reconnects; sockets unchanged)");
});

/** In-memory count of subscriber `error` events since boot (#350); a restart resets it to 0. */
export function subscriberErrorCount(): number {
  return subscriberErrors;
}

/** The event `type` every producer sets (`{ type: "alert", payload, ts }` — src/lib/alerts.ts:80). */
export function eventType(event: unknown): string {
  const type = (event as { type?: unknown } | null | undefined)?.type;
  return typeof type === "string" && type.length > 0 ? type : "unknown";
}

/**
 * Name the frame's type without changing it: the raw string is what the sockets receive, so a frame that
 * is not JSON still goes out as it always did and is logged as `unknown` rather than dropped here.
 */
function frameType(message: string): string {
  try {
    return eventType(JSON.parse(message));
  } catch {
    return "unknown";
  }
}

/** Serialise and send one frame if the socket is still open; a closed socket is not an error. */
function sendFrame(socket: { readyState: number; send: (data: string) => void }, frame: unknown) {
  if (socket.readyState === 1) socket.send(JSON.stringify(frame));
}

/**
 * Options for `@fastify/websocket`. Nothing a client sends on this connection is ever read, and the parent app
 * sends nothing, so a message may be at most 1 KB; the library's own default is 100 MB. A longer one closes the
 * connection with code 1009, and the app reconnects.
 */
export const WEBSOCKET_OPTIONS = { options: { maxPayload: 1024 } };

export function registerRealtime(app: FastifyInstance) {
  // #350: the module has no request, so the Fastify logger is the one thing that ties these lines to the
  // request lines a reviewer reads next to them — same pino instance, same level, same sink.
  gatewayLog = app.log;
  /**
   * Handoff item 6: issue a short-lived, single-use WS ticket so the JWT never travels
   * in the URL (proxy/access-log hygiene). The ticket maps to the caller's familyId.
   */
  app.post("/v1/ws-ticket", async (req, reply) => {
    try {
      await req.jwtVerify();
    } catch {
      return reply.code(401).send({ error: "unauthorized" });
    }
    const user = req.user as { role?: string; familyId?: string; deviceId?: string; purpose?: string };
    // Plan 2.7 Q4 (Claude, #329): a purpose-scoped token (password reset, MFA recovery/reset) is not a
    // bearer credential here either (#146) — 401 like every other route, not the 403 the role check gives.
    if (!isBearerSession(user)) {
      return reply.code(401).send({ error: "unauthorized" });
    }
    // #351: revocation is sessionGuard's answer (server.ts), which runs before every route. The copy
    // here was a second Redis GET for an answer the hook had already given.
    if (user.role !== "parent") {
      return reply.code(403).send({ error: "parent_role_required" });
    }
    // Plan 2.7 F5 (Claude, #329): the ticket opens the family's live socket, so a revoked parent session
    // is refused here too, not only by the global hook (probe Q2 with that branch removed: 200).
    if (!(await isParentSessionLive(user as { sub?: string; jti?: string; iat?: number; sv?: number }))) {
      return reply.code(401).send({ error: "session_revoked" });
    }
    const ticket = randomUUID();
    const familyId = user.familyId ?? "";
    // ADR-0014 amendment, decision 3 (second half, #402): the ticket carries WHO is subscribing, so the
    // fan-out can drop a frame this reader is not allowed to see. The app sends the same ticket either
    // way; only the stored value changed.
    // osra-security#4: the ticket carries the session identity as well, because the socket re-checks it on
    // every frame. Without `jti`/`sv` a socket could only be judged at connect, which is how a stolen
    // session kept receiving alerts after `logout-all`.
    const session = user as { sub?: string; jti?: string; sv?: number; iat?: number };
    await getRedis().set(
      `ws:ticket:${ticket}`,
      JSON.stringify({ familyId, parentId: session.sub ?? null, jti: session.jti ?? null, sv: session.sv ?? null, iat: session.iat ?? null }),
      "EX",
      60,
    );
    return { ticket, expiresIn: 60 };
  });

  // NOTE: @fastify/websocket passes the ws.WebSocket directly since v10 (older versions
  // passed a connection object with a `.socket` property).
  app.get(
    "/v1/ws",
    {
      websocket: true,
      // Issue #120: a single-use ticket is the only way in. The legacy `?token=<jwt>` handshake put
      // a bearer token in the URL (proxy/access logs, browser history) and bypassed parent-session
      // revocation. A stale client gets a JSON 401 that names the reason — the websocket plugin's
      // non-upgrade reply would be a 404 and look like a missing route.
      preValidation: async (req, reply) => {
        const query = (req.query ?? {}) as { ticket?: string; token?: string };
        if (query.token !== undefined || !query.ticket) {
          return reply.code(401).send({
            error: "ticket_required",
            message:
              "WebSocket connections require a single-use ticket: POST /v1/ws-ticket, then connect with ?ticket=<ticket>.",
          });
        }
      },
    },
    async (socket, req) => {
      try {
        const query = req.query as { ticket: string };
        // Single-use ticket: consumed on first presentment.
        const redis = getRedis();
        const raw = (await redis.get(`ws:ticket:${query.ticket}`).catch(() => null)) ?? "";
        // osra-security#4 decision 1: only the JSON ticket is accepted. The bare-familyId form carried no
        // session, so it could never pass the per-frame check anyway; a ticket lives 60 s and a deploy
        // restarts every socket, so nothing legitimate still holds one.
        if (!raw.startsWith("{")) throw new Error("invalid ticket");
        const parsed = JSON.parse(raw) as { familyId?: string; parentId?: string | null; jti?: string | null; sv?: number | null; iat?: number | null };
        const familyId = parsed.familyId ?? "";
        if (!familyId) throw new Error("invalid ticket");
        await redis.del(`ws:ticket:${query.ticket}`).catch(() => {});
        // Settled before the socket joins the set, so no frame can reach it while this is pending.
        socketReaders.set(socket, await readerFor({ familyId, parentId: parsed.parentId ?? null, jti: parsed.jti ?? null, sv: parsed.sv ?? null, iat: parsed.iat ?? null }));
        const set = socketsByFamily.get(familyId) ?? new Set();
        set.add(socket);
        socketsByFamily.set(familyId, set);
        socket.on("close", () => set.delete(socket));
        // TR-05: tell the client its subscription is live. Until this frame arrives the client has
        // no way to know whether a `family:*:events` message published after `open` reached it — the
        // registration above happens only after the ticket's Redis GET+DEL, so `open` fires early.
        // Contract: `ready` is the FIRST frame on every socket, it carries the familyId the socket is
        // bound to, and no event frame is sent before it. Harnesses wait for it; the parent app can
        // use it to end a reconnect spinner. Sent after the set add, so a message that races the
        // send is delivered on this socket (the subscriber iterates the set it was just added to).
        // `familyId` is deliberate (TR-05 review): the holder authenticated as that family's parent
        // and already has the id; it lets a client assert which family the stream is bound to. Add
        // NOTHING else — no child id, device id or ticket — this frame reaches devtools and proxy logs.
        sendFrame(socket, { type: "ready", familyId, ts: new Date().toISOString() });
      } catch {
        socket.close(4001, "unauthorized");
      }
    },
  );

  subscriber.psubscribe("family:*:events");
  subscriber.on("pmessage", async (_pattern, channel, message) => {
    const familyId = channel.split(":")[1];
    const type = frameType(message);
    const set = socketsByFamily.get(familyId);
    // #350: `listening: false` is "nobody is subscribed to this family" — a different fact from
    // `listening: true, written: 0, sockets: 2`, which is "two sockets were here and neither was open".
    if (!set) {
      gatewayLog?.info({ familyId, type, listening: false, written: 0, sockets: 0 }, "realtime fan-out");
      return;
    }
    // osra-security#4 item 3: a `session_revoked` signal closes that parent's sockets immediately and is
    // never forwarded — it is a control frame, not family data.
    if (type === "session_revoked") {
      let revokedParent: string | null = null;
      try {
        const parsed = JSON.parse(message) as { payload?: { parentId?: unknown } };
        revokedParent = typeof parsed.payload?.parentId === "string" ? parsed.payload.parentId : null;
      } catch {
        revokedParent = null;
      }
      let closed = 0;
      if (revokedParent) {
        for (const ws of set) {
          if (socketReaders.get(ws)?.parentId !== revokedParent) continue;
          if (ws.readyState === 1) ws.close(4001, "unauthorized");
          closed += 1;
        }
      }
      gatewayLog?.info({ familyId, type, listening: true, written: 0, closed, sockets: set.size }, "realtime fan-out");
      return;
    }

    let written = 0;
    // ADR-0014 amendment, decision 3 (second half, #402): a frame this socket may not read is not sent.
    // `type` is already parsed above for the log line; an unknown type is never withheld, so a new event
    // is open by default rather than silently dropped.
    const needed = EVENT_PERMISSION[type];
    // Issue #672 review (Fable B1): an `alert` frame needs `alerts` to read and `location` to keep the
    // child's place in it. A guardian with `alerts` and not `location` receives the same event with the
    // five keys removed — withholding the whole frame would hide an SOS from the person given the alerts.
    // Built once per frame, and only when the payload actually carries a location. Defense-in-depth:
    // `sos_reminder` publishes a minimal identifier-only payload, and is also stripped here if any
    // caller ever includes location metadata (osra-security#99).
    const withoutLocation = type === "alert" || type === "sos_reminder" ? strippedAlertFrame(message) : null;
    let checked = 0;
    for (const ws of set) {
      if (ws.readyState !== 1) continue;
      const reader = socketReaders.get(ws);
      // osra-security#4: the session is checked for EVERY socket and EVERY frame, not only gated ones.
      // This is the line that makes `logout-all` reach an already-open socket.
      if (!(await sessionLive(ws, reader))) {
        checked += 1;
        continue;
      }
      if (needed && !reader?.open) {
        checked += 1;
        // An `alert` frame is gated twice: `alerts` decides whether the frame is sent at all, `location`
        // whether the place travels with it (#672 Fable B1). The second check runs only for an alert that
        // has a place to remove, so every other frame and every placeless alert costs one lookup.
        const frame = withoutLocation
          ? mayRead(ws, reader, needed).then((ok) =>
              ok ? mayRead(ws, reader, "location").then((may) => (may ? message : withoutLocation)) : null,
            )
          : mayRead(ws, reader, needed).then((ok) => (ok ? message : null));
        void frame.then((text) => {
          if (text && ws.readyState === 1) ws.send(text);
        });
        continue;
      }
      ws.send(message);
      written += 1;
    }
    // `sockets` is the set's size and `written` what actually left; a CLOSING/CLOSED socket is counted
    // in the first and not the second, which is the gap that makes a miss look like a delivery.
    gatewayLog?.info({ familyId, type, listening: true, written, checked, sockets: set.size }, "realtime fan-out");
  });
}

/**
 * Issue #672 (Fable B1): the same alert frame with the location keys removed, or `null` when the payload
 * carries no location — then the original message is sent to every reader and no second lookup runs.
 */
function strippedAlertFrame(message: string): string | null {
  try {
    const parsed = JSON.parse(message) as { payload?: { metadata?: unknown } };
    if (!parsed?.payload) return null;
    const stripped = withoutAlertLocation(parsed.payload);
    if (stripped === parsed.payload) return null;
    return JSON.stringify({ ...parsed, payload: stripped });
  } catch {
    return null;
  }
}

export async function publishFamilyEvent(familyId: string, event: unknown) {
  // Review API-4: reuse the shared lazy publisher instead of opening a connection per event.
  // #350: `publish` resolves to the number of Redis clients that received the message, and that number is
  // the whole point of this line — `receivers: 0` says the event went nowhere while the route still
  // answered 201, which is the state the 2026-10-23 investigation could not read off the log.
  // osra-security#123: no realtime alert frame carries a search alert's full URL (old rows included).
  const receivers = await getRedis().publish(`family:${familyId}:events`, JSON.stringify(scrubRealtimeEvent(event)));
  gatewayLog?.info({ familyId, type: eventType(event), receivers }, "realtime publish");
  return receivers;
}
