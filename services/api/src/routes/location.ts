import type { Geofence, LocationPing, Prisma } from "@prisma/client";
import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import { prisma } from "../db.js";
import { storeAlertOnce, type StoredAlert } from "../lib/alerts.js";
import { crossingsToTell, pingsInOrder, type GeofencePoint } from "../lib/geo.js";
import { publishChildRules } from "../lib/ruleSync.js";
import { refreshOpenSosLocation } from "../lib/sosLocation.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { registerRawBodyParser, authenticateInternalRequest } from "../lib/internalAuth.js";
import { requireFamily, requireGuardianRead, requireParent, requirePermission } from "../middleware/requireFamily.js";
import { requireConsent } from "../middleware/requireConsent.js";
import { assertProcessingAllowed } from "../lib/consent.js";
import { storeOneUploadAtATime, withoutStoredPings } from "../lib/repeatedUpload.js";
import { CONSENT_PERIOD_ENDED, CONSENT_PERIOD_MAX_CHARS, fromEndedPeriod, loadConsentPeriod } from "../lib/consentPeriod.js";
import { deviceVerdict } from "../lib/deviceRevocation.js";
import { isTransientDbError } from "../lib/errorHandler.js";
import { touchLastSeen } from "../lib/pollCadence.js";
import { isPaused } from "../lib/servicePause.js";

const SinglePingItemSchema = z.object({
  childId: z.string().min(1).optional(),
  deviceId: z.string().min(1).optional(),
  lat: z.number().min(-90).max(90),
  lng: z.number().min(-180).max(180),
  accuracyM: z.number().min(0).default(0),
  timestamp: z.string().datetime().optional(),
  /** The settings period the ping was taken in, as the phone got it with its rules. */
  consentPeriod: z.string().max(CONSENT_PERIOD_MAX_CHARS).nullish(),
});

const PingBatchEnvelopeSchema = z.object({
  childId: z.string().min(1).optional(),
  deviceId: z.string().min(1).optional(),
  pings: z.array(SinglePingItemSchema).min(1).max(500),
});

const PingPayloadSchema = z.union([
  PingBatchEnvelopeSchema,
  z.array(SinglePingItemSchema).min(1).max(500),
  SinglePingItemSchema,
]);

const GeofenceCreateSchema = z.object({
  childId: z.string().min(1),
  label: z.string().min(1),
  lat: z.number().min(-90).max(90),
  lng: z.number().min(-180).max(180),
  radiusM: z.number().int().min(10).max(100000),
  notifyOnEnter: z.boolean().default(true),
  notifyOnExit: z.boolean().default(true),
  // Feature #23: routine bound to this fence; entering it auto-applies the routine rules.
  routineId: z.string().min(1).optional(),
});

const HistoryQuerySchema = z.object({
  from: z.string().datetime().optional(),
  to: z.string().datetime().optional(),
});

type AuthedUser = { familyId: string; sub?: string; role?: string; deviceId?: string; childId?: string };

/**
 * preHandler for POST /ping: accepts only a device JWT (`role: "device"` with its device/child claims,
 * revocation-checked) or a valid HMAC request. A verified signature alone proves who signed the token,
 * not that the bearer may write location data: a password-reset token or a token with no role must be
 * 401, not fall through to the ping handler (where a missing familyId used to skip the family check).
 *
 * Plan 2.7 F4 (Claude, #329, 2026-10-23): a parent JWT is refused with `403 device_role_required`,
 * the refusal the other device-only routes send. A parent ping could move a child into a geofence
 * whose routine applies rules (bypassing the `rules` permission) and falsify the location history;
 * no client sends one (the parent app never calls this route, and e2e signs with HMAC).
 */
async function pingAuth(req: FastifyRequest, reply: FastifyReply): Promise<void> {
  let jwtVerified = false;
  try {
    await req.jwtVerify();
    jwtVerified = true;
  } catch {
    /* fall through to HMAC */
  }
  if (jwtVerified) {
    const user = req.user as AuthedUser | undefined;
    if (user?.role === "parent") {
      await reply.code(403).send({ error: "device_role_required", hint: "location pings come from the child's device" });
      return;
    }
    if (user?.role === "device" && user.deviceId && user.childId && user.familyId) {
      // #351: the revoked-device answer comes from the global sessionGuard hook (server.ts), which runs
      // before this route. A local copy here was a second Redis GET per request that the hook had
      // already answered.
      return;
    }
    await reply.code(401).send({ error: "unauthorized" });
    return;
  }
  const rawBody = (req as { rawBody?: string }).rawBody;
  const auth = await authenticateInternalRequest(
    rawBody,
    req.headers["x-familyshield-signature"],
    req.headers as Record<string, string | string[] | undefined>,
  );
  if (auth.valid) {
    if (auth.device) {
      (req as unknown as { authDevice: unknown }).authDevice = auth.device;
    }
    return;
  }
  await reply.code(401).send({ error: "unauthorized", reason: auth.reason });
}

/** "14 h" for a whole number of hours, "7 h 13 min" otherwise — the old-position age in an alert. */
function formatStaleGap(minutes: number): string {
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  if (hours === 0) return `${rest} min`;
  return rest === 0 ? `${hours} h` : `${hours} h ${rest} min`;
}

/** From this delay on, a notice says when the arrival or departure was. */
const LATE_CROSSING_MINUTES = 10;

type GeofenceContext = { fences: Geofence[]; previous: LocationPing | null };

/** What a crossing is judged against. Read before the upload is saved: afterwards the newest row is the upload itself. */
async function loadGeofenceContext(tx: Prisma.TransactionClient, childId: string, deviceId: string): Promise<GeofenceContext | null> {
  const fences = await tx.geofence.findMany({ where: { childId } });
  if (fences.length === 0) return null;
  // Review API-9: scope the previous ping to THIS device — with multiple devices a
  // cross-device latest ping would misfire enter/exit transitions.
  const previous = await tx.locationPing.findFirst({
    where: { childId, deviceId },
    orderBy: { timestamp: "desc" },
  });
  return { fences, previous };
}

/**
 * The name a parent knows this device by, when the child has more than one; null with a single device. A tablet that
 * leaves school in somebody's bag must not read as the child leaving (#2230). A pending pairing doesn't count.
 */
async function nameAmongSeveral(tx: Prisma.TransactionClient, childId: string, deviceId: string): Promise<string | null> {
  const devices = await tx.device.findMany({
    where: { childId, pairedAt: { not: null } },
    select: { id: true, displayName: true, model: true },
  });
  if (devices.length < 2) return null;
  const own = devices.find((device) => device.id === deviceId);
  return own?.displayName?.trim() || own?.model.trim() || null;
}

/**
 * Would the same row be refused again? PostgreSQL's classes 22 (value), 23 (constraint) and 42 (table or right) say so;
 * a deadlock, a full disk or a shutdown is over at some time. Prisma has no code of its own for most of them and only
 * quotes PostgreSQL's in the message.
 */
function isLastingFault(error: unknown): boolean {
  if (isTransientDbError(error)) return false;
  const { code, message } = (error ?? {}) as { code?: unknown; message?: unknown };
  if (code === "P2034") return false; // write conflict or deadlock
  const sqlState = /PostgresError \{ code: "(\w{5})"/.exec(String(message))?.[1];
  return sqlState === undefined || ["22", "23", "42"].includes(sqlState.slice(0, 2));
}

/**
 * A temporary fault is thrown: the phone sends the upload again and the alert comes with it. A lasting one would
 * meet every repeat too and stop all later positions of the phone, so then only this alert is given up.
 */
async function storeAlertOrGoOn(
  tx: Prisma.TransactionClient,
  log: FastifyRequest["log"],
  store: () => Promise<StoredAlert>,
): Promise<(() => Promise<void>) | null> {
  // PostgreSQL refuses everything after a failed statement until the transaction goes back to a savepoint.
  await tx.$executeRaw`SAVEPOINT place_alert`;
  try {
    const { dispatch } = await store();
    await tx.$executeRaw`RELEASE SAVEPOINT place_alert`;
    return dispatch;
  } catch (error) {
    if (!isLastingFault(error)) throw error;
    // Fails when the connection is gone, and then the whole upload is a temporary fault after all.
    await tx.$executeRaw`ROLLBACK TO SAVEPOINT place_alert`;
    // The code only: a database message can quote the row.
    log.error({ prismaCode: (error as { code?: unknown } | null)?.code }, "place alert given up, positions kept");
    return null;
  }
}

/**
 * Store geofence transitions in the same transaction as the new fixes.
 *
 * `upload` is the batch as received, in whatever order the agent sent it: `pingsInOrder` sorts it (issue #243
 * review, F2). Everything up to the newest stored ping was judged when it was stored, so that ping is the lasting
 * record of how far the places were judged (#2325).
 */
async function storeGeofenceTransitions(
  tx: Prisma.TransactionClient,
  { fences, previous }: GeofenceContext,
  childId: string,
  familyId: string,
  upload: GeofencePoint[],
  deviceId: string,
  receivedAt: Date,
  log: FastifyRequest["log"],
) {
  const dispatch: Array<() => Promise<void>> = [];
  const pings = pingsInOrder(previous, upload, receivedAt);
  let device: string | null | undefined;
  for (const fence of fences) for (const crossing of crossingsToTell(pings, fence, receivedAt)) {
    const entered = crossing.kind === "entered";
    // Feature #23: nudge rule sync for a routine entrance only after the ping commits. Only while the child is there,
    // and also when the parent wants no notice about the arrival.
    if (entered && crossing.newest && fence.routineId) {
      dispatch.push(() => publishChildRules(childId, "geofence_routine"));
    }
    const notifyEnter = entered && fence.notifyOnEnter;
    const notifyExit = !entered && fence.notifyOnExit;
    if (!notifyEnter && !notifyExit) continue;
    if (device === undefined) device = await nameAmongSeveral(tx, childId, deviceId);
    const title = `${entered ? "Entered" : "Left"} ${fence.label}${device ? ` · ${device}` : ""}`;
    const gapNote = crossing.gapMinutes === null
      ? ""
      : ` No location for ${formatStaleGap(crossing.gapMinutes)} before this.`;
    // #243: an old crossing is never told as if it were fresh.
    const lateMinutes = Math.floor((receivedAt.getTime() - crossing.ms) / 60000);
    const late = lateMinutes >= LATE_CROSSING_MINUTES;
    const lateNote = late ? ` This was ${formatStaleGap(lateMinutes)} before the phone could report it.` : "";
    const ages = {
      ...(crossing.gapMinutes === null ? {} : { gapMinutes: crossing.gapMinutes }),
      ...(late ? { crossedAt: new Date(crossing.ms).toISOString() } : {}),
    };
    const announce = await storeAlertOrGoOn(tx, log, () => storeAlertOnce({
      childId,
      familyId,
      deviceId,
      severity: "info",
      category: "geofence",
      title,
      body: `${title} (geofence "${fence.label}", ${fence.radiusM} m radius).${gapNote}${lateNote}`,
      bodyKey: entered ? "alertBodyGeofenceEnter" : "alertBodyGeofenceExit",
      params: {
        label: fence.label,
        radiusM: fence.radiusM,
        // An app that doesn't know this param goes on showing its sentence without the device.
        ...(device ? { device } : {}),
        ...ages,
      },
      // Privacy (Claude's #242 review): the alert names the fence, never the child's position. A
      // geofence crossing used to carry lat/lng in metadata, and Alert rows are not touched by the
      // retention job — so exact coordinates would have outlived the 30-day location window this PR
      // introduces, contradicting the consent copy. The fence's own position is in `Geofence`.
      // Issue #243 adds only the age of the previous position, in minutes, and #2325 the time of a
      // crossing that was reported late — still no coordinates.
      metadata: {
        geofenceId: fence.id,
        label: fence.label,
        ...ages,
      },
    }, tx));
    if (announce) dispatch.push(announce);
  }
  return dispatch;
}

/**
 * The answer when a position could not be saved. The body was valid, so it is never the phone's fault:
 * a temporary fault is `503` and the phone keeps its positions. `401 device_revoked` is said only when a
 * foreign key refused the row **and** [deviceVerdict] says the device is gone.
 */
async function replyToFailedSave(
  req: FastifyRequest,
  reply: FastifyReply,
  error: unknown,
  deviceId: string,
  childId: string,
) {
  // Known outages go through the shared handler: also a 503, and it resets a broken connection pool.
  if (isTransientDbError(error)) throw error;
  const prismaCode = (error as { code?: unknown } | null)?.code;
  // The code only: a database message can quote the row, and that row is the child's position.
  req.log.error({ prismaCode }, "location upload not stored");
  if (prismaCode === "P2003") {
    try {
      if ((await deviceVerdict(deviceId)) === "revoked") return reply.code(401).send({ error: "device_revoked" });
      const child = await prisma.child.findUnique({ where: { id: childId }, select: { id: true } });
      if (!child) return reply.code(404).send({ error: "child_not_found" });
    } catch {
      // The question itself failed, so nothing is known about the device: a temporary fault.
    }
  }
  return reply.code(503).send({ error: "temporarily_unavailable" });
}

export async function locationRoutes(app: FastifyInstance) {
  registerRawBodyParser(app);

  /** Ingest a device-authenticated location upload and evaluate geofences. */
  app.post("/ping", { preHandler: pingAuth }, async (req, reply) => {
    const receivedAt = new Date();
    const parsed = PingPayloadSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });

    let pingsList: z.infer<typeof SinglePingItemSchema>[] = [];
    let topChildId: string | undefined;
    let topDeviceId: string | undefined;

    if (Array.isArray(parsed.data)) {
      pingsList = parsed.data;
    } else if ("pings" in parsed.data && Array.isArray(parsed.data.pings)) {
      pingsList = parsed.data.pings;
      topChildId = parsed.data.childId;
      topDeviceId = parsed.data.deviceId;
    } else {
      const single = parsed.data as z.infer<typeof SinglePingItemSchema>;
      pingsList = [single];
      topChildId = single.childId;
      topDeviceId = single.deviceId;
    }

    if (pingsList.length === 0) {
      return reply.code(400).send({ error: "no_pings_in_payload" });
    }

    const user = req.user as AuthedUser | undefined;
    const authDevice = (req as unknown as { authDevice?: { id: string; childId: string } }).authDevice;

    // Resolve device and child identity from token/HMAC or top-level/ping items
    const effectiveDeviceId = (user?.role === "device" ? user.deviceId : undefined)
      ?? authDevice?.id
      ?? topDeviceId
      ?? pingsList[0]?.deviceId;

    const effectiveChildId = (user?.role === "device" ? user.childId : undefined)
      ?? authDevice?.childId
      ?? topChildId
      ?? pingsList[0]?.childId;

    if (!effectiveDeviceId || !effectiveChildId) {
      return reply.code(400).send({ error: "missing_device_or_child_identity" });
    }

    // Verify child exists
    const child = await prisma.child.findUnique({ where: { id: effectiveChildId } });
    if (!child) return reply.code(404).send({ error: "child_not_found" });

    // Verify family matching. pingAuth only lets a JWT reach here with a familyId, so for a JWT
    // caller this check is unconditional — an HMAC request has no `user` and is covered by the
    // device-identity checks below.
    if (user && child.familyId !== user.familyId) {
      return reply.code(403).send({ error: "forbidden" });
    }

    // Verify token identity claims vs body
    if (user?.role === "device") {
      if (user.deviceId && topDeviceId && user.deviceId !== topDeviceId) {
        return reply.code(403).send({ error: "device_mismatch" });
      }
      if (user.childId && topChildId && user.childId !== topChildId) {
        return reply.code(403).send({ error: "cross_child_forbidden" });
      }
    } else if (authDevice) {
      if (authDevice.id && topDeviceId && authDevice.id !== topDeviceId) {
        return reply.code(403).send({ error: "device_mismatch" });
      }
      if (authDevice.childId && topChildId && authDevice.childId !== topChildId) {
        return reply.code(403).send({ error: "cross_child_forbidden" });
      }
    }

    // ADR-0008 §2b: withdrawal of consent stops collection.
    if (!(await assertProcessingAllowed(effectiveChildId, reply))) return;
    // #2024: during a pause the check-in counts and the places are dropped. Only an SOS that is still open gets its
    // fresh place (#2027), on the alert alone: the phone sends it with the SOS as its last known one, maybe hours old.
    if (await isPaused({ familyId: child.familyId })) {
      await touchLastSeen({ id: effectiveDeviceId }, new Date(), { markOnline: false });
      const period = await loadConsentPeriod(effectiveChildId);
      const [freshest] = pingsList
        .filter((p) => !fromEndedPeriod(period, { reference: p.consentPeriod, capturedAt: p.timestamp }))
        .map((p) => ({ lat: p.lat, lng: p.lng, accuracyM: p.accuracyM, timestamp: p.timestamp ? new Date(p.timestamp) : receivedAt }))
        .sort((a, b) => b.timestamp.getTime() - a.timestamp.getTime());
      if (freshest) {
        await refreshOpenSosLocation({ familyId: child.familyId, childId: effectiveChildId, deviceId: effectiveDeviceId }, freshest);
      }
      return reply.code(201).send({ ping: null, pings: [], count: 0 });
    }

    // Pings from an earlier settings period are left out; the rest of the upload counts. The answer stays 2xx, so
    // the phone deletes what it sent and does not send it again.
    const period = await loadConsentPeriod(effectiveChildId);
    const uploaded = pingsList.length;
    pingsList = pingsList.filter((p) => !fromEndedPeriod(period, { reference: p.consentPeriod, capturedAt: p.timestamp }));
    const ended = uploaded - pingsList.length;
    const refusal = ended > 0 ? { refused: ended, refusedReasons: { [CONSENT_PERIOD_ENDED]: ended } } : {};

    let createdPings: LocationPing[];
    let announcements: Array<() => Promise<void>>;
    try {
      ({ createdPings, announcements } = await storeOneUploadAtATime(effectiveDeviceId, async (tx) => {
        const fresh = await withoutStoredPings(tx, effectiveChildId, effectiveDeviceId, pingsList);
        if (fresh.length === 0) return { createdPings: [], announcements: [] };
        const context = await loadGeofenceContext(tx, effectiveChildId, effectiveDeviceId);
        // One statement, so the upload is saved whole or not at all: after a 503 the phone sends all of it again.
        const created = await tx.locationPing.createManyAndReturn({
          data: fresh.map((p) => ({
            childId: effectiveChildId,
            deviceId: effectiveDeviceId,
            lat: p.lat,
            lng: p.lng,
            accuracyM: p.accuracyM,
            timestamp: p.timestamp ? new Date(p.timestamp) : receivedAt,
            receivedAt,
          })),
        });
        // In the same transaction: a repeated upload finds the positions stored and would never raise a lost alert.
        const alerts = context === null ? [] : await storeGeofenceTransitions(
          tx, context, effectiveChildId, child.familyId, created, effectiveDeviceId, receivedAt, req.log,
        );
        return { createdPings: created, announcements: alerts };
      }));
    } catch (error) {
      return replyToFailedSave(req, reply, error, effectiveDeviceId, effectiveChildId);
    }

    // A device that pings is alive — keep lastSeen fresh for the parent app while preserving
    // #1422's rule (osra-security#115): gate status -> "online" on `protectionRemovedAt: null`
    // at write time with no prior read that could go stale or fail open.
    try {
      const pingedAt = new Date();
      const online = await prisma.device.updateMany({
        where: { id: effectiveDeviceId, protectionRemovedAt: null },
        data: { lastSeen: pingedAt, status: "online" },
      });
      if (online?.count === 0) {
        await prisma.device.updateMany({
          where: { id: effectiveDeviceId },
          data: { lastSeen: pingedAt },
        });
      }
    } catch {
      // best-effort: never flip status when the write fails
    }

    for (const announce of announcements) {
      await announce().catch(() => req.log.warn("location transition dispatch failed after commit"));
    }

    // Every ping was refused or stored before: the phone is alive, but there is no position to announce or return.
    if (createdPings.length === 0) return reply.code(200).send({ ping: null, pings: [], count: 0, ...refusal });

    const last = createdPings[createdPings.length - 1];

    // Issue #253: an open map has no way to learn that a ping arrived — the parent app's `location`
    // branch was dead code. Publish one event per upload (not per ping: the app refetches the newest
    // position once) with the child id and the ping's timestamp only. Coordinates never travel on the
    // bus; the client reads them through the authorised `GET /:childId/latest` (#242). Best-effort:
    // the rows are already stored, so a Redis failure must not fail the upload.
    //
    // The payload timestamp is the FRESHEST ping in the upload, not the last one in the array: since
    // #243 we know the agent sends fresh in-memory pings first and the older buffered ones after, so
    // `last.timestamp` would advertise a stale time for a fresh position.
    const freshest = createdPings.reduce(
      (newest, ping) => (ping.timestamp > newest.timestamp ? ping : newest),
      createdPings[0],
    );
    await publishFamilyEvent(child.familyId, {
      type: "location",
      payload: { childId: effectiveChildId, ts: freshest.timestamp },
      ts: new Date().toISOString(),
    }).catch(() => undefined);

    // #2027: the phone sends a fresh position right after an SOS; put it on the open alert.
    await refreshOpenSosLocation(
      { familyId: child.familyId, childId: effectiveChildId, deviceId: effectiveDeviceId },
      freshest,
    );

    return reply.code(201).send({ ping: last, pings: createdPings, count: createdPings.length, ...refusal });
  });

  /** Return the child's most recent location ping. */
  app.get("/:childId/latest", { preHandler: [requireGuardianRead("location"), requireFamily({ param: "childId", model: "child", deviceAccess: "own-child" })] }, async (req, reply) => {
    reply.header("Cache-Control", "private, no-store");
    const { childId } = req.params as { childId: string };
    const latest = await prisma.locationPing.findFirst({
      where: { childId },
      orderBy: { timestamp: "desc" },
    });
    if (!latest) return reply.code(404).send({ error: "no_pings" });
    // #2230: the newest position of each device, for a parent only. A child's phone keeps the answer it had.
    if ((req.user as AuthedUser | undefined)?.role === "device") return { latest };
    const devices = await prisma.device.findMany({ where: { childId, pairedAt: { not: null } }, select: { id: true } });
    const newest = await Promise.all(
      devices.map(({ id }) => prisma.locationPing.findFirst({ where: { childId, deviceId: id }, orderBy: { timestamp: "desc" } })),
    );
    return { latest, latestByDevice: newest.filter((ping) => ping !== null) };
  });

  /** Return the child's ping history within an optional from/to window. */
  app.get("/:childId/history", { preHandler: [requireGuardianRead("location"), requireFamily({ param: "childId", model: "child", deviceAccess: "own-child" })] }, async (req, reply) => {
    const { childId } = req.params as { childId: string };
    const parsed = HistoryQuerySchema.safeParse(req.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const query = parsed.data;
    const pings = await prisma.locationPing.findMany({
      where: {
        childId,
        ...(query.from || query.to
          ? { timestamp: { ...(query.from ? { gte: new Date(query.from) } : {}), ...(query.to ? { lte: new Date(query.to) } : {}) } }
          : {}),
      },
      orderBy: { timestamp: "desc" },
      take: 500,
    });
    return {
      pings: pings.map((p) => ({
        ...p,
        ts: p.timestamp,
      })),
    };
  });

  /** List geofences for a child. */
  app.get("/geofences/:childId", { preHandler: [requireGuardianRead("location"), requireFamily({ param: "childId", model: "child", deviceAccess: "own-child" })] }, async (req) => {
    const { childId } = req.params as { childId: string };
    const geofences = await prisma.geofence.findMany({ where: { childId } });
    return { geofences };
  });

  /** Create a geofence for a child of the authenticated family. */
  app.post("/geofences", { preHandler: [requireParent, requirePermission("location"), requireFamily({ param: "childId", model: "child", source: "body" }), requireConsent({ param: "childId", source: "body" })] }, async (req, reply) => {
    const parsed = GeofenceCreateSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const { childId, ...data } = parsed.data;
    const geofence = await prisma.geofence.create({ data: { childId, ...data } });
    return reply.code(201).send({ geofence });
  });

  /** Delete a geofence. */
  app.delete("/geofences/:id", { preHandler: [requireParent, requirePermission("location"), requireFamily({ model: "geofence" })] }, async (req) => {
    const { id } = req.params as { id: string };
    await prisma.geofence.delete({ where: { id } });
    return { deleted: true, id };
  });
}
