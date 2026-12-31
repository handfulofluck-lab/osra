import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";

/**
 * #287 (osra-security#287): the parent's current Lock decision for a pairing, carried in the device's poll
 * answer so an Unlock that expired before the phone came back is not lost.
 *
 * The decision lives on the Device row (a new row on re-pair, so it is keyed to the pairing) as two nullable
 * columns: `lockState` (NULL = unknown, "locked", "unlocked") and `lockDecidedAt` (timestamptz(3), the server
 * time of the decision = the revision). The revision is the `createdAt` of the lock/unlock command that made the
 * decision (#969/#2249 make it strictly later for each command of a phone's pair), so it never goes backwards —
 * also not after a restore: the replay of the record applies an act only when it is later than what is stored,
 * and the next Lock/Unlock after a restore is later than every old value.
 *
 * Written in the same transaction as the command rows: the parent's Lock/Unlock in `enqueueDeviceCommand`, the
 * parent PIN's in `pinUnlock.ts`'s `writeDone`, and the end of protection in the transaction that confirms it.
 * `expireEndedCommands` itself does not write it; the payment-pause settle does write "unlocked" when it enqueues
 * its release Unlock through `enqueueDeviceCommand`, like any other server-sent Unlock.
 */
export const LOCK_DECISION_HEADER = "X-Lock-Decision";

export type LockState = "locked" | "unlocked";

/** The decision a command of the lock pair writes, or null for every other type. */
export function lockStateOf(type: string): LockState | null {
  return type === "lock" ? "locked" : type === "unlock" ? "unlocked" : null;
}

/**
 * Writes the parent's decision for [deviceIds] at server time [at]. Only a strictly later time wins, so an
 * older report (a late PIN opening, an older end replay) can never overwrite a newer decision.
 */
export async function writeLockDecision(
  db: Prisma.TransactionClient,
  deviceIds: string | readonly string[],
  state: LockState,
  at: Date,
): Promise<number> {
  const ids = [...(Array.isArray(deviceIds) ? deviceIds : [deviceIds])];
  if (ids.length === 0) return 0;
  const result = await db.device.updateMany({
    where: { id: { in: ids }, OR: [{ lockDecidedAt: null }, { lockDecidedAt: { lt: at } }] },
    data: { lockState: state, lockDecidedAt: at },
  });
  return typeof result?.count === "number" ? result.count : 0;
}

/**
 * The end of protection lifts the parent's Lock: each device of the child gets an `unlocked` decision at a
 * server time strictly later than every Lock/Unlock command and decision it already has, so a Lock sent in the
 * same moment as the end cannot come back and a later replay of an older Lock cannot beat it.
 */
export async function writeEndOfProtectionLockDecision(
  db: Prisma.TransactionClient,
  childId: string,
  now: Date,
): Promise<void> {
  const devices = (await db.device.findMany({ where: { childId }, select: { id: true, lockDecidedAt: true } })) ?? [];
  for (const device of devices) {
    const latest = await db.deviceCommand.findFirst({
      where: { deviceId: device.id, type: { in: ["lock", "unlock"] } },
      orderBy: { createdAt: "desc" },
      select: { createdAt: true },
    });
    const floor = Math.max(
      latest?.createdAt.getTime() ?? 0,
      device.lockDecidedAt?.getTime() ?? 0,
    );
    const at = new Date(Math.max(now.getTime(), floor + 1));
    await writeLockDecision(db, device.id, "unlocked", at);
  }
}

/**
 * Writes a recorded decision at its recorded server time for a child's devices — the replay path. Unlike
 * [writeEndOfProtectionLockDecision] it never invents a later time: only a device whose stored decision is older
 * takes the recorded one, a later restored/recorded decision is preserved and a tie is left conservative
 * (Codex 8249668239).
 */
export async function writeLockDecisionForChild(
  db: Prisma.TransactionClient,
  childId: string,
  state: LockState,
  at: Date,
): Promise<void> {
  const devices = (await db.device.findMany({ where: { childId }, select: { id: true } })) ?? [];
  await writeLockDecision(db, devices.map((device) => device.id), state, at);
}

/**
 * #287 F5 (Antigravity 8254170552): whether the replay should fall back to an end-of-protection act's own time for
 * [deviceId]. It does only when the record has no recorded `lock_decided` act for that device at or after the act —
 * so a database clock ahead of the API clock can never drop a later recorded parent Lock.
 */
export function shouldWriteEndFallback(
  acts: readonly { kind: string; subjectId: string; at: string }[],
  deviceId: string,
  atIso: string,
): boolean {
  return !acts.some((a) => a.kind === "lock_decided" && a.subjectId === deviceId && a.at >= atIso);
}

/**
 * The poll answer's header value: {"state":"locked","revision":1767…,"decidedAt":"2026-…Z"}, where revision is
 * the epoch milliseconds of decidedAt. Null when the decision is unknown (never decided, or dropped by a restore)
 * — the header is then left out and the phone behaves as today.
 */
export function formatLockDecision(
  device: { lockState?: string | null; lockDecidedAt?: Date | null } | null | undefined,
): string | null {
  const state = device?.lockState;
  const decidedAt = device?.lockDecidedAt;
  if (!state || !decidedAt) return null;
  if (state !== "locked" && state !== "unlocked") return null;
  return JSON.stringify({ state, revision: decidedAt.getTime(), decidedAt: decidedAt.toISOString() });
}

/** Reads a header value back (tests, tools). Null on anything malformed — doubt means unknown. */
export function parseLockDecision(
  value: string | null | undefined,
): { state: LockState; revision: number; decidedAt: string } | null {
  if (!value) return null;
  try {
    const parsed = JSON.parse(value) as { state?: unknown; revision?: unknown; decidedAt?: unknown };
    if ((parsed.state !== "locked" && parsed.state !== "unlocked") || typeof parsed.revision !== "number" || typeof parsed.decidedAt !== "string") {
      return null;
    }
    return { state: parsed.state, revision: parsed.revision, decidedAt: parsed.decidedAt };
  } catch {
    return null;
  }
}
