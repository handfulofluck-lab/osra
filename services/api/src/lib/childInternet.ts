import { randomUUID } from "node:crypto";
import { z } from "zod";
import { prisma } from "../db.js";
import { effectiveCommandStatus, endUnconfirmed, toMessage, ttlFor, wakeForDeviceCommand } from "./deviceCommands.js";

const targetsSchema = z.array(z.object({
  deviceId: z.string(),
  commandId: z.string(),
}));

const retryOfSchema = z.object({
  requestId: z.string().trim().min(1),
  generation: z.number().int().min(1),
}).strict();

export interface RetryOf {
  requestId: string;
  generation: number;
}

export type ParsedRetryOf = { ok: true; retryOf?: RetryOf } | { ok: false };

/**
 * #969 conditional retry request validation: only a missing `retryOf` key means a fresh action.
 * Anything present at `retryOf` must be an exact `{ requestId: non-blank string, generation: integer >= 1 }`;
 * every malformed shape is a 400 and writes nothing.
 */
export function parseRetryOf(body: unknown): ParsedRetryOf {
  if (body === null || body === undefined || typeof body !== "object" || Array.isArray(body)) {
    return { ok: true };
  }
  if (!Object.prototype.hasOwnProperty.call(body, "retryOf")) return { ok: true };
  const parsed = retryOfSchema.safeParse((body as { retryOf?: unknown }).retryOf);
  if (!parsed.success) return { ok: false };
  return { ok: true, retryOf: parsed.data };
}

export type RequestChildInternetOutcome =
  | { kind: "child_not_found" }
  | { kind: "stale" }
  | { kind: "created"; operationId: string; generation: number; retryChecked: boolean };

export interface RequestChildInternetOptions {
  retryOf?: RetryOf;
  now?: () => number;
}

function internetCommandType(paused: boolean): string {
  return paused ? "pause_internet" : "resume_internet";
}

export function internetConditionalRetryAdvertised(): boolean {
  return process.env.INTERNET_CONDITIONAL_RETRY_ADVERTISE === "1";
}

export function internetConditionalRetryRejectAll(): boolean {
  return process.env.INTERNET_CONDITIONAL_RETRY_REJECT_ALL === "1";
}

/**
 * Persist the child-wide request and its exact target commands together.
 * The child row lock serializes the group writer, per-device internet writers and pairing changes.
 * With `retryOf`, the retry is checked inside the same transaction against the current operation,
 * action, paired roster, receipt state and newer per-device commands; stale retries return
 * `{ kind: "stale" }` with no rows and no wakeups.
 */
/** `byName`: the acting adult's server-stamped display name for the child's C-04 feed (#1179), if any. */
export async function requestChildInternet(
  childId: string,
  paused: boolean,
  byName?: string,
  opts: RequestChildInternetOptions = {},
): Promise<RequestChildInternetOutcome> {
  const type = internetCommandType(paused);
  const nowFn = opts.now ?? Date.now;
  const txResult = await prisma.$transaction(async (tx) => {
    const [child] = await tx.$queryRaw<{ id: string }[]>`
      SELECT id FROM "Child" WHERE id = ${childId} FOR UPDATE
    `;
    if (!child) return { kind: "child_not_found" as const };

    const nowMs = nowFn();
    const previous = await tx.childInternetOperation.findUnique({ where: { childId } });
    const devices = await tx.device.findMany({
      where: { childId, pairedAt: { not: null } },
      select: { id: true },
    });
    const currentTargetIds = devices.map(({ id }) => id);

    if (opts.retryOf && internetConditionalRetryRejectAll()) {
      return { kind: "stale" as const };
    }

    if (opts.retryOf) {
      const retryOf = opts.retryOf;
      if (!previous || previous.id !== retryOf.requestId || previous.generation !== retryOf.generation) {
        return { kind: "stale" as const };
      }
      if (previous.desiredPaused !== paused) return { kind: "stale" as const };

      const parsedTargets = targetsSchema.safeParse(previous.targets);
      if (!parsedTargets.success) return { kind: "stale" as const };
      const checkedTargetIds = parsedTargets.data.map((t) => t.deviceId);
      const checkedTargetSet = new Set(checkedTargetIds);
      const currentTargetSet = new Set(currentTargetIds);
      if (
        checkedTargetSet.size !== parsedTargets.data.length ||
        currentTargetSet.size !== checkedTargetIds.length ||
        currentTargetIds.some((id) => !checkedTargetSet.has(id)) ||
        checkedTargetIds.some((id) => !currentTargetSet.has(id))
      ) {
        return { kind: "stale" as const };
      }

      const commandIds = parsedTargets.data.map((t) => t.commandId);
      const targetCommands = commandIds.length === 0 ? [] : await tx.deviceCommand.findMany({
        where: {
          id: { in: commandIds },
          type,
          device: { childId, pairedAt: { not: null } },
        },
        select: { id: true, deviceId: true, type: true, status: true, expiresAt: true, createdAt: true },
      });
      const byId = new Map(targetCommands.map((c) => [c.id, c]));
      const mappedStatuses: string[] = [];
      const targetByDevice = new Map<string, (typeof targetCommands)[number]>();
      for (const target of parsedTargets.data) {
        const command = byId.get(target.commandId);
        if (!command || command.deviceId !== target.deviceId || command.type !== type || !(command.createdAt instanceof Date)) {
          return { kind: "stale" as const };
        }
        mappedStatuses.push(effectiveCommandStatus(command.status, command.expiresAt, nowMs));
        targetByDevice.set(target.deviceId, command);
      }
      // d. Receipt state: no pending, no delivered before expiry, at least one failed/expired/unconfirmed.
      if (mappedStatuses.some((s) => s === "pending" || s === "delivered")) return { kind: "stale" as const };
      if (!mappedStatuses.some((s) => s === "failed" || s === "expired" || s === "unconfirmed")) {
        return { kind: "stale" as const };
      }
      // e. A2 rule: no target has a strictly newer internet command.
      const newer = await tx.deviceCommand.findMany({
        where: {
          OR: parsedTargets.data.map((target) => {
            const command = targetByDevice.get(target.deviceId)!;
            return {
              deviceId: target.deviceId,
              type: { in: ["pause_internet", "resume_internet"] },
              createdAt: { gt: command.createdAt },
            };
          }),
        },
        select: { id: true, deviceId: true, type: true, createdAt: true },
      });
      const newerThanTarget = newer.some((candidate) => {
        const targetCommand = targetByDevice.get(candidate.deviceId);
        return (
          targetCommand !== undefined &&
          (candidate.type === "pause_internet" || candidate.type === "resume_internet") &&
          candidate.createdAt instanceof Date &&
          candidate.createdAt.getTime() > targetCommand.createdAt.getTime()
        );
      });
      if (newerThanTarget) return { kind: "stale" as const };
    }

    const generation = (previous?.generation ?? 0) + 1;
    let latestCommandMs = 0;
    if (currentTargetIds.length > 0) {
      const latest = await tx.deviceCommand.findMany({
        where: { deviceId: { in: currentTargetIds }, type: { in: ["pause_internet", "resume_internet"] } },
        select: { createdAt: true },
        orderBy: { createdAt: "desc" },
      });
      for (const row of latest) {
        if (row.createdAt instanceof Date && row.createdAt.getTime() > latestCommandMs) {
          latestCommandMs = row.createdAt.getTime();
        }
      }
    }
    const timestamp = Math.max(
      nowMs,
      previous ? previous.requestedAt.getTime() + 1 : 0,
      latestCommandMs > 0 ? latestCommandMs + 1 : 0,
    );
    const requestedAt = new Date(timestamp);
    const expiresAt = new Date(timestamp + ttlFor(type) * 1000);
    await endUnconfirmed(tx, currentTargetIds, type);
    const rows = currentTargetIds.length === 0 ? [] : await tx.deviceCommand.createManyAndReturn({
      data: currentTargetIds.map((deviceId) => ({
        deviceId,
        type,
        payload: byName ? { byName } : {},
        requestedBy: "system",
        createdAt: requestedAt,
        expiresAt,
      })),
    });
    const operation = {
      id: randomUUID(),
      generation,
      desiredPaused: paused,
      requestedAt,
      targets: rows.map(({ deviceId, id: commandId }) => ({ deviceId, commandId })),
    };
    await tx.childInternetOperation.upsert({
      where: { childId },
      create: { childId, ...operation },
      update: operation,
    });
    return { kind: "created" as const, operationId: operation.id, generation, rows };
  // Prisma's default 2 s wait for a connection failed ~15% of pause/resume calls under load (29 Nov 2026
  // load test); a parent's pause is worth waiting a little longer for. A miss still ends as a retryable 503.
  }, { maxWait: 5000, timeout: 10000 });
  if (txResult.kind !== "created") return txResult;
  for (const row of txResult.rows) void wakeForDeviceCommand(toMessage(row)).catch(() => undefined);
  return {
    kind: "created",
    operationId: txResult.operationId,
    generation: txResult.generation,
    retryChecked: opts.retryOf !== undefined,
  };
}

/**
 * Acknowledgements are receipts for this request. They do not measure current connectivity.
 */
export async function latestChildInternet(childId: string) {
  const operation = await prisma.childInternetOperation.findUnique({ where: { childId } });
  if (!operation) return null;

  const targets = targetsSchema.safeParse(operation.targets);
  const targetIds = new Map((targets.success ? targets.data : []).map(({ deviceId, commandId }) =>
    [deviceId, commandId] as const));
  const type = internetCommandType(operation.desiredPaused);
  const [devices, commands] = await Promise.all([
    prisma.device.findMany({ where: { childId, pairedAt: { not: null } }, select: { id: true } }),
    targetIds.size === 0 ? [] : prisma.deviceCommand.findMany({
      where: {
        id: { in: [...targetIds.values()] },
        type,
        device: { childId, pairedAt: { not: null } },
      },
      select: { id: true, deviceId: true, type: true, status: true, expiresAt: true, createdAt: true },
    }),
  ]);
  const deviceIds = new Set([...targetIds.keys(), ...devices.map(({ id }) => id)]);
  const connectedIds = new Set(devices.map(({ id }) => id));
  const byId = new Map(commands.map((command) => [command.id, command]));

  // #969 A2: superseding is computed at read time, never written. One extra read covers only this
  // child's still-paired target devices; "newer" means strictly later createdAt (no UUID ordering).
  const pairedTargets = [...targetIds.entries()].flatMap(([deviceId, commandId]) => {
    const command = connectedIds.has(deviceId) ? byId.get(commandId) : undefined;
    if (!command || command.deviceId !== deviceId || command.type !== type || !(command.createdAt instanceof Date)) return [];
    return [{ deviceId, command }];
  });
  const newerByDevice = new Map<string, (typeof commands)[number]>();
  if (pairedTargets.length > 0) {
    const newerRows = await prisma.deviceCommand.findMany({
      where: {
        device: { childId, pairedAt: { not: null } },
        OR: pairedTargets.map(({ deviceId, command }) => ({
          deviceId,
          type: { in: ["pause_internet", "resume_internet"] },
          createdAt: { gt: command.createdAt },
        })),
      },
      select: { id: true, deviceId: true, type: true, status: true, expiresAt: true, createdAt: true },
      orderBy: { createdAt: "desc" },
    });
    const targetByDevice = new Map(pairedTargets.map(({ deviceId, command }) => [deviceId, command] as const));
    for (const candidate of newerRows) {
      const target = targetByDevice.get(candidate.deviceId);
      if (!target || !(candidate.createdAt instanceof Date)) continue;
      if (candidate.createdAt.getTime() <= target.createdAt.getTime()) continue;
      if (candidate.type !== "pause_internet" && candidate.type !== "resume_internet") continue;
      const existing = newerByDevice.get(candidate.deviceId);
      if (!existing || candidate.createdAt.getTime() > existing.createdAt.getTime()) {
        newerByDevice.set(candidate.deviceId, candidate);
      }
    }
  }

  // Single shared timestamp taken after the last awaited read, immediately before mapping.
  const now = Date.now();
  const advertise = internetConditionalRetryAdvertised();
  return {
    paused: operation.desiredPaused,
    internetRequest: {
      id: operation.id,
      generation: operation.generation,
      action: operation.desiredPaused ? "pause" : "resume",
      requestedAt: operation.requestedAt.toISOString(),
      ...(advertise ? { conditionalRetry: 1 as const } : {}),
      devices: [...deviceIds].map((deviceId) => {
        const commandId = targetIds.get(deviceId) ?? null;
        const command = commandId && connectedIds.has(deviceId) ? byId.get(commandId) : undefined;
        if (!command || command.deviceId !== deviceId || command.type !== type) {
          return { deviceId, commandId, status: "unknown" };
        }
        const status = effectiveCommandStatus(command.status, command.expiresAt, now);
        const newer = newerByDevice.get(deviceId);
        if (!newer) return { deviceId, commandId, status };
        return {
          deviceId,
          commandId,
          status,
          supersededBy: {
            commandId: newer.id,
            type: newer.type,
            status: effectiveCommandStatus(newer.status, newer.expiresAt, now),
          },
        };
      }),
    },
  };
}
