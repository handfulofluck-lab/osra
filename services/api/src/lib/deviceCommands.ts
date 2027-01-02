import { Prisma, type DeviceCommand } from "@prisma/client";
import { prisma } from "../db.js";
import { publishJson } from "../redis.js";
import { wakeDeviceDetached } from "./push/notify.js";
import { lockStateOf, writeLockDecision } from "./lockDecision.js";

/**
 * Durable device command queue (Phase 2b, ADR-0012).
 *
 * Before: a command was an LPUSH onto a Redis list capped at 100 and a pub/sub message. A Redis
 * restart dropped pending locks, nothing recorded delivery, and the parent app said "reaches the
 * device within ~1 minute" with nothing behind it.
 *
 * Now: every command is a `DeviceCommand` row. The device's drain atomically claims pending rows
 * (`pending → delivered`), an ack-capable agent reports `acked`/`failed`, and rows that were never
 * claimed before `expiresAt` become `expired`. Redis pub/sub is kept purely as the wake-up signal
 * for agents holding a socket; the list is gone.
 */

export type CommandStatus = "pending" | "delivered" | "acked" | "failed" | "expired";
export type EffectiveCommandStatus = CommandStatus | "unconfirmed";

/**
 * #969 A1: one read-time status mapping for every reader. Stored rows are never rewritten.
 * At and after `expiresAt`, a pending command reads `expired` and a delivered one reads `unconfirmed`;
 * every other status is reported as stored. A command that a computer took back was confirmed once, so it never runs
 * out: it stays `delivered`, and the Parent app goes on offering Unlock.
 */
export function effectiveCommandStatus(status: string, expiresAt: Date, now: number, result?: unknown): EffectiveCommandStatus {
  const expired = expiresAt.getTime() <= now;
  if (status === "pending" && expired) return "expired";
  if (status === "delivered" && expired && !isTakenBack(result)) return "unconfirmed";
  return status as EffectiveCommandStatus;
}

/** The wire shape agents receive. `type` and `payload` are the original contract; the rest is additive. */
export interface DeviceCommandMessage {
  id: string;
  deviceId: string;
  type: string;
  payload: Record<string, unknown>;
  ts: string;
  expiresAt: string;
  attempt: number;
}

/** How long a command stays claimable. Ringing a phone an hour late is worse than not ringing it. */
export const COMMAND_TTL_SECONDS: Record<string, number> = {
  ring: 10 * 60,
  stop_ring: 10 * 60,
  // Issue #221 (D1): a phone without the background location grant is polled only by WorkManager,
  // which Android clamps to a 15-minute floor plus its 5-minute flex. 10 minutes could expire
  // before the single remaining poll ran; 20 covers the worst-case gap between two ticks.
  locate_now: 20 * 60,
  sos_clear: 60 * 60,
  // ADR-0031: the row carries the plaintext 8-digit code, so the row's life is the code's life (10
  // minutes). The expiry sweep clears the payload when it ends (src/jobs/mfaResetExpiry.ts).
  show_reset_code: 10 * 60,
  // #1108 (Ahmed's R3, condition 2): the row carries a PIN hash, and a PIN that lands an hour later is a
  // surprise. An offline phone never gets it late; the parent sees "not delivered" and sends it again.
  reset_pin: 15 * 60,
  rules_updated: 24 * 3600,
  consent_granted: 7 * 24 * 3600,
  consent_revoked: 7 * 24 * 3600,
};
export const DEFAULT_COMMAND_TTL_SECONDS = 24 * 3600;

/** Delivered-but-unacked commands are offered again to ack-capable agents after this long. */
export const REDELIVER_AFTER_SECONDS = 120;
export const MAX_ATTEMPTS = 3;

/**
 * Command types whose payload is a credential and which no parent surface may read back.
 *
 * #305 review (Claude): `GET /v1/devices/:id/commands/history` returned the plaintext 8-digit
 * `show_reset_code`, so any family parent — the guardian, or the parent being reset — could read the
 * witness code straight out of the history and the whole step proved nothing. He demonstrated it by
 * passing the witness live with a code a guardian read. The payload is a device credential: the API
 * writes it, the child's phone displays it, and the parent-facing view shows only that the command
 * existed. #1108: a `reset_pin` payload is the new PIN's hash, which is as good as the PIN offline.
 */
const DEVICE_ONLY_PAYLOAD_TYPES = new Set(["show_reset_code", "reset_pin"]);

/** Commands for which a second pending copy adds nothing; the existing pending row is returned instead. */
const COALESCED_TYPES = new Set(["rules_updated"]);

/** The command that ends a held state, and the one it ends. */
export const ENDS: Readonly<Record<string, string>> = { unlock: "lock", resume: "pause", resume_internet: "pause_internet" };

/** Same screen, distinct effects. Preserve the exact name. These also end the PIN opening (#2248). */
const SCREEN_HOLDS = ["lock", "pause"];
const SCREEN_RELEASES = ["unlock", "resume"];
const SCREEN_COMMANDS: ReadonlySet<string> = new Set([...SCREEN_HOLDS, ...SCREEN_RELEASES]);

function conflictingScreenTypes(type: string) {
  return [type, ...(SCREEN_HOLDS.includes(type) ? SCREEN_RELEASES : SCREEN_HOLDS)];
}

/** Both commands of the pair a type belongs to, or null for a command without a counterpart. */
function pairOf(type: string): [string, string] | null {
  const pair = Object.entries(ENDS).find((entry) => entry.includes(type));
  return pair ?? null;
}

/** `result.reason` of a command that a later one ended before the phone confirmed it. */
export const SUPERSEDED = "superseded";

/** `result.reason` of a Lock or Pause that a computer had confirmed and then took back. */
export const TAKEN_BACK = "taken_back";
export const isTakenBack = (result: unknown): boolean => (result as { reason?: unknown } | null | undefined)?.reason === TAKEN_BACK;

/** What a computer can take back. Their endings can't be: a computer that is open stays open. */
const CAN_BE_TAKEN_BACK = new Set(["lock", "pause"]);

/**
 * A Windows computer takes back its confirmation of a Lock or Pause: it reads as not confirmed until the next `ok`.
 * Only the newest of its pair, so nothing that was sent later, nor an opening with the PIN, is touched. It has no tries
 * left, so it is never offered a second time. Returns null when there is nothing to take back.
 */
export async function takeBackConfirmation(deviceId: string, commandId: string) {
  return prisma.$transaction(async (tx) => {
    // The lock of `enqueueDeviceCommand`: an Unlock sent now is either before or after this.
    await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${deviceLifecycleLockKey(deviceId)}))`;
    const row = await tx.deviceCommand.findUnique({
      where: { id: commandId }, include: { device: { select: { platform: true } } },
    });
    if (!row || row.deviceId !== deviceId || row.device.platform !== "windows" || !CAN_BE_TAKEN_BACK.has(row.type)) return null;
    // A Windows receipt withdrawal concerns its own confirmed pair, not a queued phone action.
    const newer = await tx.deviceCommand.findFirst({
      where: { deviceId, type: { in: pairOf(row.type) ?? [row.type] }, createdAt: { gt: row.createdAt } }, select: { id: true },
    });
    if (newer) return null;
    // The answer to the first report got lost.
    const again = row.status === "delivered" && isTakenBack(row.result);
    if (row.status !== "acked" && !again) return null;
    return tx.deviceCommand.update({
      where: { id: commandId },
      data: { status: "delivered", ackedAt: null, attempts: MAX_ATTEMPTS, result: { reason: TAKEN_BACK } },
    });
  });
}

/**
 * Retire repeated and opposing screen requests under the device lock before enqueue.
 * Older clients still need both distinct pending actions in the same direction, e.g.
 * Unlock and Resume at protection end. Once a later action is acknowledged, delivery
 * also excludes all earlier screen requests. Internet commands keep their own pair.
 */
export async function endUnconfirmed(tx: Prisma.TransactionClient, deviceIds: string[], type: string): Promise<void> {
  const ended = SCREEN_COMMANDS.has(type)
    ? { in: conflictingScreenTypes(type) }
    : ENDS[type] ?? Object.keys(ENDS).find((ending) => ENDS[ending] === type);
  if (!ended || deviceIds.length === 0) return;
  await tx.deviceCommand.updateMany({
    where: { deviceId: { in: deviceIds }, type: ended, status: { in: ["pending", "delivered"] } },
    data: { status: "expired", result: { reason: SUPERSEDED } },
  });
}

export function ttlFor(type: string): number {
  return COMMAND_TTL_SECONDS[type] ?? DEFAULT_COMMAND_TTL_SECONDS;
}

/** The ring command is only useful while it is still ringing. Expire any open ring rows for this device. */
export async function expireOpenRingCommands(deviceId: string): Promise<number> {
  const result = await prisma.deviceCommand.updateMany({
    where: { deviceId, type: "ring", status: { in: ["pending", "delivered"] } },
    data: { status: "expired" },
  });
  return result.count;
}

/**
 * Device-side ring report (dismissal, PIN stop, timeout, etc.). Marks the matching ring command as
 * acked so the re-push job stops; the parent still receives the per-state alert that carried the
 * report. Idempotent: a second report for the same command is ignored.
 */
export async function ackRingCommandOnReport(
  deviceId: string,
  ringId: string,
  state: string,
): Promise<void> {
  await prisma.deviceCommand.updateMany({
    where: { id: ringId, deviceId, type: "ring", status: { in: ["pending", "delivered"] } },
    data: { status: "acked", ackedAt: new Date(), result: { state } },
  });
}

type Row = {
  id: string;
  deviceId: string;
  type: string;
  payload: unknown;
  status: string;
  createdAt: Date;
  expiresAt: Date;
  attempts: number;
};

export function toMessage(row: Row): DeviceCommandMessage {
  return {
    id: row.id,
    deviceId: row.deviceId,
    type: row.type,
    payload: (row.payload ?? {}) as Record<string, unknown>,
    ts: row.createdAt.toISOString(),
    expiresAt: row.expiresAt.toISOString(),
    attempt: row.attempts,
  };
}

/** Notify agents about a command that has already committed to the durable queue. */
export async function wakeForDeviceCommand(message: DeviceCommandMessage): Promise<void> {
  // #1108 (Ahmed's R3, condition 2): pub/sub is a wake-up, not a carrier, so a credential payload never
  // rides it. The agent reads the row over its own authenticated drain.
  const published = DEVICE_ONLY_PAYLOAD_TYPES.has(message.type) ? { ...message, payload: {} } : message;
  await publishJson(`device:${message.deviceId}:commands`, published).catch(() => undefined);
  // The push wake is detached so a slow provider cannot hold the request open. The type travels with
  // it: an iOS `ring` has to arrive as a visible alert, not the silent generic wake (#750).
  wakeDeviceDetached(message.deviceId, message.id, message.type);
}

export interface EnqueueOptions {
  /** Parent id, or "system" for server-originated commands. */
  requestedBy?: string;
  ttlSeconds?: number;
  /** Wall clock override for tests. */
  now?: () => number;
}

function revisionOf(payload: unknown): number | null {
  const v = payload && typeof payload === "object" ? (payload as Record<string, unknown>).rulesVersion : undefined;
  return typeof v === "number" && Number.isSafeInteger(v) ? v : null;
}

/** Advisory-lock key for coalesced enqueues of one (device, type). */
export function coalesceLockKey(deviceId: string, type: string): string {
  return `device-command:${deviceId}:${type}`;
}

/**
 * #1647 follow-up (osra-security#139 point 1): per-device advisory lock shared by
 * `enqueueDeviceCommand` and `retireSupersededDevices` so parent command creation and
 * same-phone re-pair retirement serialize cleanly. Always acquired BEFORE `coalesceLockKey`
 * to maintain a strict lock order.
 */
export function deviceLifecycleLockKey(deviceId: string): string {
  return `device-lifecycle:${deviceId}`;
}

/**
 * C-04 (#1179): a coalesced row stands for the LATEST change, so it carries the latest actor. If a second adult
 * (or a routine, with no name) changes the rules before the phone drains, the pending row takes the newer payload;
 * it is still pending, so nothing delivered is rewritten.
 * Codex (#1237 [Sat] 1): saves can arrive out of order. Under the lock:
 *  - a save whose committed revision is lower than the newest row of this type (pending, or already drained by the
 *    phone) is the older edit and never adds or rewrites a row, so the phone's last word stays the newest adult;
 *  - otherwise the pending row is replaced by a compare-and-set on (still pending, same revision as read);
 *  - if the phone drained it in between, the newer change is queued as its own row.
 */
async function coalesceInLock(
  tx: Prisma.TransactionClient,
  deviceId: string,
  type: string,
  input: Record<string, unknown>,
  opts: EnqueueOptions,
): Promise<Row> {
  await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${deviceLifecycleLockKey(deviceId)}))`;
  await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${coalesceLockKey(deviceId, type)}))`;
  const now = new Date();
  const ttl = opts.ttlSeconds ?? ttlFor(type);
  const pending = await tx.deviceCommand.findFirst({
    where: { deviceId, type, status: "pending", expiresAt: { gt: now } },
    orderBy: { createdAt: "desc" },
  });
  const newest = await tx.deviceCommand.findFirst({
    where: { deviceId, type, createdAt: { gt: new Date(now.getTime() - ttl * 1000) } },
    orderBy: { createdAt: "desc" },
  });
  const known = [revisionOf(pending?.payload), revisionOf(newest?.payload)].filter((v): v is number => v !== null);
  const greatest = known.length ? Math.max(...known) : null;
  // Codex (#1237 round 3, ruleSync.ts:84): a change without a revision (a routine refresh) still stands for the
  // newest committed rules, so it carries the greatest revision already queued. Otherwise it would erase the
  // revision on the pending row and an older adult save could take the actor back.
  const payload = revisionOf(input) === null && greatest !== null ? { ...input, rulesVersion: greatest } : input;
  const nextRevision = revisionOf(payload);
  if (nextRevision !== null && greatest !== null && nextRevision < greatest) return pending ?? (newest as Row);
  if (pending) {
    const prev = (pending.payload ?? {}) as Record<string, unknown>;
    const prevRevision = revisionOf(prev);
    if (prevRevision !== null && nextRevision !== null && nextRevision < prevRevision) return pending;
    if (prev.byName === payload.byName && prevRevision === nextRevision) return pending;
    const { count } = await tx.deviceCommand.updateMany({
      where: {
        id: pending.id,
        status: "pending",
        ...(prevRevision !== null ? { payload: { path: ["rulesVersion"], equals: prevRevision } } : {}),
      },
      data: { payload: payload as Prisma.InputJsonValue },
    });
    if (count > 0) return { ...pending, payload: payload as Prisma.JsonValue };
    // The phone claimed the row between our read and this write: queue the newer change as its own row.
  }
  return tx.deviceCommand.create({
    data: {
      deviceId,
      type,
      payload: payload as Prisma.InputJsonValue,
      requestedBy: opts.requestedBy ?? "system",
      expiresAt: new Date(now.getTime() + ttl * 1000),
    },
  });
}

/** Persist a command for a device, then wake any connected agent over Redis pub/sub. */
export async function enqueueDeviceCommand(
  deviceId: string,
  type: string,
  payload: Record<string, unknown> = {},
  opts: EnqueueOptions = {},
): Promise<DeviceCommandMessage> {
  if (COALESCED_TYPES.has(type)) {
    // Codex (#1237 [Sat] 1, round 2): the decision and the write happen in one transaction that holds a
    // per-(device, type) advisory lock, so two overlapping saves can no longer compare against the same
    // earlier read. The phone's drain does not take the lock; the UPDATE's own guard (still pending, same
    // revision) covers it. The wake runs after commit. Wake again even when no row is added: the pending row
    // may come from a wake FCM delayed or dropped (Flip4, 29 Oct); duplicates are free (collapse key "wake").
    const row = await prisma.$transaction((tx) => coalesceInLock(tx, deviceId, type, payload, opts), {
      maxWait: 10_000,
      timeout: 10_000,
    });
    const message = toMessage(row);
    await wakeForDeviceCommand(message);
    return message;
  }
  const ttl = opts.ttlSeconds ?? ttlFor(type);
  const isInternetCommand = type === "pause_internet" || type === "resume_internet";
  const group = SCREEN_COMMANDS.has(type) ? [...SCREEN_COMMANDS] : pairOf(type);
  const nowFn = opts.now ?? Date.now;
  // #1647 follow-up: serialize non-coalesced command enqueue with `retireSupersededDevices`
  // under the shared per-device lifecycle advisory lock so a Lock/Ring cannot be created on
  // a superseded row mid-retirement without being accounted for.
  const row = await prisma.$transaction(async (tx) => {
    if (typeof tx.$executeRaw === "function") {
      await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${deviceLifecycleLockKey(deviceId)}))`;
    }
    let createdAt: Date | undefined;
    if (isInternetCommand) {
      // #969: internet commands take the shared child lock and re-read the device's paired state after the lock.
      const initial = await tx.device.findUnique({ where: { id: deviceId }, select: { childId: true } });
      if (initial) {
        await tx.$queryRaw`SELECT id FROM "Child" WHERE id = ${initial.childId} FOR UPDATE`;
        const current = await tx.device.findUnique({
          where: { id: deviceId },
          select: { childId: true, pairedAt: true },
        });
        if (!current || current.childId !== initial.childId || current.pairedAt === null) {
          const err = new Error("device_not_paired") as Error & { statusCode?: number; code?: string };
          err.statusCode = 409;
          err.code = "device_not_paired";
          throw err;
        }
      }
    }
    if (group) {
      // #969, #2249: a time of its own for each command of a group. Everybody reads "newest wins" from `createdAt`, and
      // a Lock and an Unlock written in the same millisecond had no order: the older one could come out on top.
      const latest = await tx.deviceCommand.findFirst({
        where: { deviceId, type: { in: group } },
        orderBy: { createdAt: "desc" },
        select: { createdAt: true },
      });
      // #287 (Codex 8247791370 point 2): the revision of the Lock decision must also be later than the durable
      // decision already stored — after a restore or pruning the surviving command rows can sit behind it. The
      // Device row is under the same lifecycle lock, so the floor and the new revision cannot race each other.
      const decisionFloor = lockStateOf(type)
        ? (await tx.device.findUnique({ where: { id: deviceId }, select: { lockDecidedAt: true } }))?.lockDecidedAt?.getTime() ?? 0
        : 0;
      const timestamp = Math.max(nowFn(), latest ? latest.createdAt.getTime() + 1 : 0, decisionFloor ? decisionFloor + 1 : 0);
      createdAt = new Date(timestamp);
    }
    if (type === "stop_ring" || type === "consent_revoked") {
      await tx.deviceCommand.updateMany({
        where: { deviceId, type: "ring", status: { in: ["pending", "delivered"] } },
        data: { status: "expired" },
      });
    }
    await endUnconfirmed(tx, [deviceId], type);
    const created = await tx.deviceCommand.create({
      data: {
        deviceId,
        type,
        payload: payload as Prisma.InputJsonValue,
        requestedBy: opts.requestedBy ?? "system",
        ...(createdAt ? { createdAt } : {}),
        expiresAt: createdAt ? new Date(createdAt.getTime() + ttl * 1000) : new Date(nowFn() + ttl * 1000),
      },
    });
    // #287: the parent's Lock/Unlock writes the decision for this pairing in the same transaction; its revision
    // is the command's own server time (createdAt, ordered against the pair above), shared by the command and
    // the poll's answer.
    const lockState = lockStateOf(type);
    if (lockState) await writeLockDecision(tx, deviceId, lockState, created?.createdAt ?? createdAt ?? new Date(nowFn()));
    return created;
  });
  const message = toMessage(row);
  // Wake-up only: an agent that misses this still finds the row on its next drain.
  await wakeForDeviceCommand(message);
  return message;
}

/** #1108 / #894 P6: resets of one device in a rolling hour. Agreed on #1108 (7151514667, condition 4). */
export const RESET_PIN_MAX_PER_HOUR = 5;
export const RESET_PIN_WINDOW_MS = 60 * 60 * 1000;

export type ResetPinEnqueue =
  | { ok: true; message: DeviceCommandMessage }
  | { ok: false; error: "device_not_paired" }
  | { ok: false; error: "pin_reset_limit"; retryAfterSeconds: number };

/**
 * #1108: queue a new PIN hash for a child's phone, replacing any earlier one.
 *
 * The limit, the replacement and the new row are one transaction under the device's lifecycle lock, so two
 * parents pressing at once cannot both pass the limit or leave two live resets, and a device that is being
 * retired or unpaired cannot be given one (P9). A replaced row keeps its status and gets `supersededAt`:
 * no drain hands it out again, its hash is cleared here, and a late acknowledgement stays its own. A row
 * whose hash is already gone (acknowledged, expired) is not touched.
 */
export async function enqueueResetPin(
  deviceId: string,
  pinHash: string,
  opts: { requestedBy: string; nowMs?: number },
): Promise<ResetPinEnqueue> {
  const result = await prisma.$transaction(async (tx) => {
    await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${deviceLifecycleLockKey(deviceId)}))`;
    // Read the clock after the lock: a request that waited must not be stamped older than the one it waited for.
    const nowMs = opts.nowMs ?? Date.now();
    const now = new Date(nowMs);
    const device = await tx.device.findUnique({
      where: { id: deviceId },
      select: { pairedAt: true, protectionRemovedReason: true },
    });
    // The phone reports its own PIN-approved disconnect just before it drops its credentials.
    if (!device?.pairedAt || device.protectionRemovedReason === "unpaired_by_parent_pin") return { ok: false as const, error: "device_not_paired" as const };
    const recent = await tx.deviceCommand.findMany({
      where: { deviceId, type: "reset_pin", createdAt: { gt: new Date(nowMs - RESET_PIN_WINDOW_MS) } },
      orderBy: { createdAt: "desc" },
      take: RESET_PIN_MAX_PER_HOUR,
      select: { createdAt: true },
    });
    if (recent.length >= RESET_PIN_MAX_PER_HOUR) {
      const oldest = recent[recent.length - 1].createdAt.getTime();
      const retryAfterSeconds = Math.max(1, Math.ceil((oldest + RESET_PIN_WINDOW_MS - nowMs) / 1000));
      return { ok: false as const, error: "pin_reset_limit" as const, retryAfterSeconds };
    }
    await tx.deviceCommand.updateMany({
      where: { deviceId, type: "reset_pin", status: { in: ["pending", "delivered"] }, supersededAt: null, expiresAt: { gt: now } },
      data: { supersededAt: now, payload: {} },
    });
    // Strictly later than every earlier reset: the phone orders resets by this instant and refuses an older one.
    const createdAt = new Date(Math.max(nowMs, recent.length ? recent[0].createdAt.getTime() + 1 : 0));
    const row = await tx.deviceCommand.create({
      data: {
        deviceId,
        type: "reset_pin",
        payload: { pinHash },
        requestedBy: opts.requestedBy,
        createdAt,
        expiresAt: new Date(createdAt.getTime() + ttlFor("reset_pin") * 1000),
      },
    });
    return { ok: true as const, row };
  });
  if (!result.ok) return result;
  const message = toMessage(result.row);
  await wakeForDeviceCommand(message);
  return { ok: true, message };
}

/**
 * #1108: clear the hash of every reset past its 15 minutes, **whatever its status**, and leave the status
 * alone: a delivered row nobody acknowledged must go on reading `unconfirmed`. Run by the device's own drain
 * and by the expiry job (all devices). `payload ? 'pinHash'` keeps it from rewriting rows already clear.
 */
export async function scrubExpiredPinHashes(now: Date, deviceId?: string): Promise<number> {
  const count = deviceId === undefined
    ? await prisma.$executeRaw`
        UPDATE "DeviceCommand" SET "payload" = '{}'::jsonb
        WHERE "type" = 'reset_pin' AND "expiresAt" <= ${now} AND "payload" ? 'pinHash'`
    : await prisma.$executeRaw`
        UPDATE "DeviceCommand" SET "payload" = '{}'::jsonb
        WHERE "deviceId" = ${deviceId} AND "type" = 'reset_pin' AND "expiresAt" <= ${now} AND "payload" ? 'pinHash'`;
  return Number(count);
}

/**
 * Record a command the server already knows cannot run, without queueing or waking the device.
 *
 * Issue #221 (D1): `locate_now` against a handset whose last telemetry says the background location
 * grant is missing would otherwise sit `pending` until the next 15-minute WorkManager tick and then
 * turn `expired` without ever reaching the phone. The row is born `failed` with the reason in
 * `result`, so `/commands/history` and the POST response tell the parent immediately. There is
 * deliberately no Redis publish: no device round trip is attempted.
 */
export async function enqueueFailedDeviceCommand(
  deviceId: string,
  type: string,
  reason: string,
  opts: EnqueueOptions = {},
): Promise<DeviceCommandMessage> {
  const now = new Date();
  const ttl = opts.ttlSeconds ?? ttlFor(type);
  const row = await prisma.deviceCommand.create({
    data: {
      deviceId,
      type,
      payload: {},
      requestedBy: opts.requestedBy ?? "system",
      status: "failed",
      ackedAt: now,
      result: { reason } as Prisma.InputJsonValue,
      expiresAt: new Date(now.getTime() + ttl * 1000),
    },
  });
  return toMessage(row);
}

/**
 * Earlier writers may have left conflicting requests open. A later repeat or opposing
 * action blocks replay even after expiry, as does any later screen acknowledgement.
 * Conflicting timestamps tied on the old clock have no reliable winner. New writes
 * are strictly ordered under the device lock.
 */
const currentScreenRequest = Prisma.sql`(
  "type" <> ALL(${[...SCREEN_COMMANDS]}) OR NOT EXISTS (
    SELECT 1 FROM "DeviceCommand" AS later
    WHERE later."deviceId" = "DeviceCommand"."deviceId"
      AND NOT (later."status" = 'failed' AND later."deliveredAt" IS NULL)
      AND ((later."status" = 'acked' AND later."type" = ANY(${[...SCREEN_COMMANDS]}))
        OR later."type" = "DeviceCommand"."type"
        OR ("DeviceCommand"."type" = ANY(${SCREEN_HOLDS}) AND later."type" = ANY(${SCREEN_RELEASES}))
        OR ("DeviceCommand"."type" = ANY(${SCREEN_RELEASES}) AND later."type" = ANY(${SCREEN_HOLDS})))
      AND later."createdAt" >= "DeviceCommand"."createdAt"
      AND later."id" <> "DeviceCommand"."id"
  )
)`;

// A refusal recorded before dispatch belongs in the parent's history but
// cannot cancel an accepted request. A device-reported failure still counts.
const serverRefusal = { status: "failed", deliveredAt: null };

/** Prisma equivalent of the SQL check for a known candidate, including any tie. */
function laterScreenRequest(row: Pick<Row, "id" | "createdAt" | "type">) {
  return {
    NOT: serverRefusal,
    OR: [
      { type: { in: conflictingScreenTypes(row.type) } },
      { status: "acked", type: { in: [...SCREEN_COMMANDS] } },
    ],
    createdAt: { gte: row.createdAt }, id: { not: row.id },
  };
}

/**
 * Read pending rows without changing status or attempts.
 *
 * #760 device row: the notification service extension peeks before it tries AlarmKit, so a failed
 * schedule leaves the row `pending` for the app's full drain instead of stuck in the 120 s redelivery
 * window of a `delivered` row.
 */
export async function peekPendingCommands(deviceId: string): Promise<DeviceCommandMessage[]> {
  const now = new Date();
  const rows = await prisma.deviceCommand.findMany({
    where: { deviceId, status: "pending", supersededAt: null, expiresAt: { gt: now } },
    orderBy: { createdAt: "asc" },
  });
  const candidates = new Map(rows.filter(row => SCREEN_COMMANDS.has(row.type)).map(row => [row.type, row]));
  const eligible = new Set<string>();
  for (const row of candidates.values()) {
    const later = await prisma.deviceCommand.findFirst({
      where: { deviceId, ...laterScreenRequest(row) }, select: { id: true },
    });
    if (!later) eligible.add(row.id);
  }
  return rows.filter(row => !SCREEN_COMMANDS.has(row.type) || eligible.has(row.id)).map(toMessage);
}

/**
 * Commands a parent may issue that reduce restriction on the child, so they never require active consent. They also
 * reach the phone while protection is off.
 *
 * `show_reset_code` is not in this set because it is not parent-issueable. It is safe-direction by ADR-0031 decision
 * 2.3 (it restricts nothing), but that classification belongs to the internal producer, not to a set that answers
 * "may this parent send it".
 */
export const SAFE_DIRECTION_COMMANDS: ReadonlySet<string> = new Set(["unlock", "resume", "resume_internet", "sos_clear", "stop_ring"]);

/** What a parent sent for a protection that has ended. None of it may act later, also not after a new start. */
const ENDED_COMMANDS = ["lock", "pause", "pause_internet", "ring", "locate_now", "bonus_time", "wind_down"];

/**
 * The safe commands that wait for a phone whose protection is off, claimed as usual. Each is handed out once and not
 * offered again: an old Unlock must not open a phone that was locked again after a new start.
 */
export async function claimReleaseCommands(deviceId: string): Promise<DeviceCommandMessage[]> {
  const now = new Date();
  const rows = await prisma.$queryRaw<Row[]>`
    UPDATE "DeviceCommand"
    SET "status" = 'delivered', "deliveredAt" = ${now}, "attempts" = "attempts" + 1
    WHERE "deviceId" = ${deviceId} AND "expiresAt" > ${now} AND "status" = 'pending'
      AND "type" = ANY(${[...SAFE_DIRECTION_COMMANDS]})
      AND ${currentScreenRequest}
    RETURNING "id", "deviceId", "type", "payload", "status", "createdAt", "expiresAt", "attempts"`;
  return rows.sort((a, b) => a.createdAt.getTime() - b.createdAt.getTime()).map(toMessage);
}

/** [claimReleaseCommands] for `?peek=1`: shown, not claimed. */
export async function peekReleaseCommands(deviceId: string): Promise<DeviceCommandMessage[]> {
  return (await peekPendingCommands(deviceId)).filter((command) => SAFE_DIRECTION_COMMANDS.has(command.type));
}

/** Whether this row is a safe command of this device, which may be claimed while protection is off. */
export async function isReleaseCommand(deviceId: string, commandId: string): Promise<boolean> {
  const row = await prisma.deviceCommand.findUnique({ where: { id: commandId }, select: { deviceId: true, type: true } });
  return row?.deviceId === deviceId && SAFE_DIRECTION_COMMANDS.has(row.type);
}

/** The rows `expireEndedCommands` ends, without the wake — so a caller inside a transaction can wake after commit. */
async function expireEndedRows(childId: string, db: Prisma.TransactionClient): Promise<void> {
  await db.deviceCommand.updateMany({
    where: { device: { childId }, type: { in: ENDED_COMMANDS }, status: { in: ["pending", "delivered"] } },
    data: { status: "expired" },
  });
  // #1108: a PIN reset ends too, and its hash goes. The status stays, only the time runs out: one the phone already
  // took must read "unconfirmed", because the PIN may have changed.
  const now = new Date();
  await db.deviceCommand.updateMany({
    where: { device: { childId }, type: "reset_pin", status: { in: ["pending", "delivered"] }, expiresAt: { gt: now } },
    data: { expiresAt: now, payload: {} },
  });
  // #2248: with the protection gone, nothing locks the phone again.
  await db.pinOpening.deleteMany({ where: { device: { childId } } });
  // #1133: a computer that starts again takes its zone anew.
  await db.computerZone.deleteMany({ where: { device: { childId } } });
}

/**
 * Expire every waiting command of an ended protection, delivered but unconfirmed ones too. [db] is the
 * transaction that confirms the end, so the commands and the decisions they end go together (#287). Called
 * without a transaction (a plain call) it also wakes waiting computers after the writes; called inside one it
 * does not — the caller calls [endCommandWaits] after its commit (Ahmed 8247984993 point 2).
 */
export async function expireEndedCommands(
  childId: string,
  db?: Prisma.TransactionClient,
): Promise<void> {
  await expireEndedRows(childId, db ?? prisma);
  if (!db) await endWaitsOf(childId);
}

/**
 * #287 (Ahmed 8247984993 point 2): the "protection changed" wake to waiting computers only after the transaction
 * that ended the commands has committed — a wake sent inside the transaction would be used up on the old state.
 * Call it after the commit of the caller's transaction, never inside it.
 */
export async function endCommandWaits(childId: string): Promise<void> {
  await endWaitsOf(childId);
}

/**
 * #287 (Ahmed 8247984993 point 3): take the per-device lifecycle advisory locks for a child's devices, in device id
 * order, at the start of a protection-end transaction. Always before any Child row lock — the same order as
 * `enqueueDeviceCommand` and `recordPinUnlock` — so a Lock/Unlock cannot be written beside the end. SQLite-free
 * tests have no transactions here; the statements are harmless when the delegate is a mock.
 */
export async function lockDeviceLifecycles(tx: Prisma.TransactionClient, childId: string): Promise<void> {
  const devices = (await tx.device.findMany({ where: { childId }, select: { id: true }, orderBy: { id: "asc" } })) ?? [];
  for (const { id } of devices) {
    await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${deviceLifecycleLockKey(id)}))`;
  }
}

/** #2354: a computer that waits for a command learns at once that its protection changed, not when the wait is over. */
async function endWaitsOf(childId: string): Promise<void> {
  try {
    const devices = await prisma.device.findMany({ where: { childId, platform: { in: ["windows", "macos"] } }, select: { id: true } });
    for (const { id } of devices) await publishJson(`device:${id}:commands`, { type: "protection_changed", deviceId: id });
  } catch {
    // The wait ends by itself within a minute, and the next question is answered with what holds then.
  }
}

/**
 * Before protection starts again: [expireEndedCommands] once more, because a Lock sent in the same moment as the end
 * can be stored after it. A safe command that was already handed out is closed as well, so it is not offered a second
 * time after a new Lock. One that still waits stays: the parent wants that phone open.
 */
export async function expireCommandsBeforeNewStart(childId: string): Promise<void> {
  await expireEndedRows(childId, prisma);
  await prisma.deviceCommand.updateMany({
    where: { device: { childId }, type: { in: [...SAFE_DIRECTION_COMMANDS] }, status: "delivered" },
    data: { status: "expired" },
  });
  // The waiting computers are woken once, after every row above is written.
  await endWaitsOf(childId);
}

/**
 * Atomically claim one specific pending row for a device. Returns the row when the UPDATE matched,
 * or `null` when the row is missing, expired, already claimed, or belongs to another device.
 */
export async function claimDeviceCommand(deviceId: string, commandId: string): Promise<DeviceCommandMessage | null> {
  const now = new Date();
  const row = await prisma.deviceCommand.findUnique({ where: { id: commandId } });
  if (!row || row.deviceId !== deviceId || row.status !== "pending" || row.supersededAt || row.expiresAt <= now) {
    return null;
  }
  // Check in the claim itself so a slow reader cannot claim a row replaced after the read.
  const guard = SCREEN_COMMANDS.has(row.type)
    ? { device: { commands: { none: laterScreenRequest(row) } } }
    : {};
  const result = await prisma.deviceCommand.updateMany({
    where: { id: commandId, deviceId, status: "pending", supersededAt: null, expiresAt: { gt: now }, ...guard },
    data: { status: "delivered", deliveredAt: now, attempts: { increment: 1 } },
  });
  if (result.count === 0) return null;
  return toMessage(row as Row);
}

/**
 * Atomically claim everything the device should act on now, oldest first:
 *  - every `pending` row that has not expired (→ `delivered`, attempts+1);
 *  - for ack-capable agents only, `delivered` rows older than `REDELIVER_AFTER_SECONDS` that were
 *    never acked, up to `MAX_ATTEMPTS` (a crash between drain and action must not lose a lock).
 * Expired `pending` rows are marked `expired` on the way through so history tells the truth.
 * Single statements with RETURNING, so two concurrent drains never hand out the same row twice.
 */
export async function claimPendingCommands(
  deviceId: string,
  opts: { ackCapable?: boolean; bonusAckCapable?: boolean } = {},
): Promise<DeviceCommandMessage[]> {
  // Issue #53: never use the server's NOW() here. The first version compared a naive TIMESTAMP(3)
  // column to NOW() (timestamptz); on a non-UTC session (the testers' Asia/Dubai hosts) Postgres
  // read the naive UTC value as local wall-clock and every fresh command was already "expired",
  // so ring/lock/unlock never reached a device. Columns are now timestamptz (migration 0012) AND
  // the instant is bound from JS, so the comparison is independent of the session time zone.
  const now = new Date();
  await prisma.$executeRaw`
    UPDATE "DeviceCommand" SET "status" = 'expired'
    WHERE "deviceId" = ${deviceId} AND "status" = 'pending' AND "expiresAt" <= ${now}`;
  await scrubExpiredPinHashes(now, deviceId);
  const redeliverCutoff = new Date(now.getTime() - REDELIVER_AFTER_SECONDS * 1000);
  const rows = opts.ackCapable || opts.bonusAckCapable
    ? await prisma.$queryRaw<Row[]>`
        UPDATE "DeviceCommand"
        SET "status" = 'delivered', "deliveredAt" = ${now}, "attempts" = "attempts" + 1
        WHERE "deviceId" = ${deviceId} AND "supersededAt" IS NULL AND "expiresAt" > ${now} AND (
          "status" = 'pending'
          OR ((${opts.ackCapable === true} OR "type" = 'bonus_time')
              AND "status" = 'delivered' AND "ackedAt" IS NULL
              AND "deliveredAt" < ${redeliverCutoff} AND "attempts" < ${MAX_ATTEMPTS})
        ) AND ${currentScreenRequest}
        RETURNING "id", "deviceId", "type", "payload", "status", "createdAt", "expiresAt", "attempts"`
    : await prisma.$queryRaw<Row[]>`
        UPDATE "DeviceCommand"
        SET "status" = 'delivered', "deliveredAt" = ${now}, "attempts" = "attempts" + 1
        WHERE "deviceId" = ${deviceId} AND "supersededAt" IS NULL AND "expiresAt" > ${now} AND "status" = 'pending'
          AND ${currentScreenRequest}
        RETURNING "id", "deviceId", "type", "payload", "status", "createdAt", "expiresAt", "attempts"`;
  return rows
    .sort((a, b) => a.createdAt.getTime() - b.createdAt.getTime())
    .map(toMessage);
}

/** Device reports the outcome of a delivered command. Returns null when no such delivered row exists. */
export async function ackDeviceCommand(
  deviceId: string,
  commandId: string,
  outcome: "ok" | "failed",
  detail?: Record<string, unknown>,
) {
  const data = {
    status: outcome === "ok" ? "acked" : "failed",
    ackedAt: new Date(),
    result: (detail ?? {}) as Prisma.InputJsonValue,
  };
  let result = await prisma.deviceCommand.updateMany({ where: { id: commandId, deviceId, status: "delivered" }, data });
  if (result.count === 0) {
    // The phone ran a Lock while the parent already sent the Unlock: until it runs that one too, it is locked.
    result = await prisma.deviceCommand.updateMany({
      where: { id: commandId, deviceId, status: "expired", result: { path: ["reason"], equals: SUPERSEDED } },
      data,
    });
  }
  if (result.count === 0) {
    // #760 review: a ring report may mark the command acked before the agent's own /ack arrives.
    // The agent's ack must be idempotent so the route does not return `no_delivered_command`.
    const existing = await prisma.deviceCommand.findUnique({ where: { id: commandId } });
    if (existing && existing.deviceId === deviceId && existing.type === "ring" && existing.status === "acked") {
      return existing;
    }
    // Windows saves the local grant and receipt atomically. If the HTTP response
    // was lost after saving the receipt here, a repeat with the same outcome succeeds.
    if (existing && existing.deviceId === deviceId && existing.type === "bonus_time" &&
        existing.status === (outcome === "ok" ? "acked" : "failed")) {
      return existing;
    }
    return null;
  }
  // ADR-0031 claim 6: a `show_reset_code` row holds the plaintext 8-digit code, and the acknowledgement
  // is one of the two moments it must stop existing (the other is expiry, swept by the job). Clearing
  // is unconditional on the outcome and leaves the status/ack fields above untouched.
  // #1108: the same rule for a `reset_pin` row's hash, whatever the outcome.
  await prisma.deviceCommand.updateMany({
    where: { id: commandId, type: { in: [...DEVICE_ONLY_PAYLOAD_TYPES] } },
    data: { payload: {} },
  });
  const row = await prisma.deviceCommand.findUnique({ where: { id: commandId } });
  // Only a command sent after the PIN: the late answer to an older one says nothing about the opening.
  if (row && outcome === "ok" && SCREEN_COMMANDS.has(row.type)) {
    await prisma.pinOpening.updateMany({
      where: { deviceId, closedAt: null, openedAt: { lt: row.createdAt } }, data: { closedAt: new Date() },
    });
  }
  return row;
}

/** Read-only. Never burn a late acknowledgment, or change any delivery eligibility.
 * A single batched lookup includes collisions outside the visible history page.
 */
async function parentReadStatuses(deviceId: string, rows: Pick<DeviceCommand,
  "id" | "status" | "type" | "createdAt" | "attempts" | "deliveredAt" | "expiresAt" | "result">[], now: number) {
  const waiting = rows.filter(r => SCREEN_COMMANDS.has(r.type) && !isTakenBack(r.result) &&
    (r.status === "pending" || r.status === "delivered") && r.expiresAt.getTime() > now);
  const peers = waiting.length ? await prisma.deviceCommand.findMany({
    where: {
      deviceId, type: { in: [...SCREEN_COMMANDS] }, NOT: serverRefusal,
      createdAt: { in: waiting.map(r => r.createdAt) },
    },
    select: { id: true, type: true, createdAt: true },
  }) : [];
  const statuses = new Map(rows.map(r => [r.id, effectiveCommandStatus(r.status, r.expiresAt, now, r.result)]));
  for (const row of waiting) {
    const exhausted = row.status === "delivered" && row.attempts >= MAX_ATTEMPTS && row.deliveredAt &&
      row.deliveredAt.getTime() + REDELIVER_AFTER_SECONDS * 1000 <= now;
    const tied = peers.some(other => other.id !== row.id && other.createdAt.getTime() === row.createdAt.getTime() &&
      conflictingScreenTypes(row.type).includes(other.type));
    if (tied || exhausted) statuses.set(row.id, "unconfirmed");
  }
  return statuses;
}

/** Parent-facing, non-destructive view: newest first, with status so the UI can say delivered/pending/failed. */
export async function listDeviceCommands(deviceId: string, limit = 20) {
  const rows = await prisma.deviceCommand.findMany({
    where: { deviceId },
    orderBy: { createdAt: "desc" },
    take: Math.min(Math.max(limit, 1), 100),
  });
  const now = Date.now();
  const statuses = await parentReadStatuses(deviceId, rows, now);
  // Report expiry even before a drain has swept the row, through the same #969 mapping as the receipt.
  return rows.map((r) => ({
    ...r,
    // The row still proves the command was queued and what happened to it; the payload does not travel.
    payload: DEVICE_ONLY_PAYLOAD_TYPES.has(r.type) ? {} : r.payload,
    status: statuses.get(r.id)!,
  }));
}

/**
 * #1108: one command's receipt, for a parent following it by id. The recent list stops at 100 rows, so a row
 * missing from it proves nothing. Status and times only: never the payload, whatever the type.
 */
export async function commandReceipt(deviceId: string, commandId: string, nowMs: number = Date.now()) {
  const row = await prisma.deviceCommand.findUnique({ where: { id: commandId } });
  if (!row || row.deviceId !== deviceId) return null;
  const result = row.result && typeof row.result === "object" && !Array.isArray(row.result)
    ? (row.result as Record<string, unknown>)
    : {};
  return {
    id: row.id,
    type: row.type,
    status: (await parentReadStatuses(deviceId, [row], nowMs)).get(row.id)!,
    // The phone's own refusal word, bounded: the app maps the ones it knows and shows a general line otherwise.
    reason: typeof result.reason === "string" && /^[a-z0-9_]{1,64}$/.test(result.reason) ? result.reason : null,
    createdAt: row.createdAt.toISOString(),
    expiresAt: row.expiresAt.toISOString(),
    ackedAt: row.ackedAt?.toISOString() ?? null,
    supersededAt: row.supersededAt?.toISOString() ?? null,
  };
}
