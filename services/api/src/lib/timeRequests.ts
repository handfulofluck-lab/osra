import { z } from "zod";
import { prisma } from "../db.js";
import { publishJson } from "../redis.js";
import { familyLocalDay } from "./blockedAttemptWindow.js";
import { checkActiveConsent } from "./consent.js";
import { defaultRuleSetRow } from "./defaultRules.js";
import { toMessage, ttlFor, wakeForDeviceCommand } from "./deviceCommands.js";
import { filterAgentRules, notifyDevicesForRequestDecision, toApiRuleSet } from "./ruleSync.js";

/** #1577 (Karim 6 Dec): child time requests accept 15, 30, or 60 minutes (1 h); 45 and others stay rejected. */
export const timeDecisionSchema = z.discriminatedUnion("action", [
  z.object({ action: z.literal("grant"), minutes: z.union([z.literal(15), z.literal(30), z.literal(60)]) }).strict(),
  z.object({ action: z.literal("decline") }).strict(),
]);

type TimeDecision = z.infer<typeof timeDecisionSchema>;

export function timeRequestMinutes(alert: { category: string; metadata: unknown }): 15 | 30 | 60 | null {
  if (alert.category !== "app_blocked" || typeof alert.metadata !== "object" || alert.metadata === null) return null;
  const metadata = alert.metadata as Record<string, unknown>;
  if (metadata.requestType !== "time" || metadata.reason !== "daily_limit") return null;
  if (metadata.minutes === 15 || metadata.minutes === "15") return 15;
  if (metadata.minutes === 30 || metadata.minutes === "30") return 30;
  if (metadata.minutes === 60 || metadata.minutes === "60") return 60;
  return null;
}

export type TimeRequestDayState = {
  /** Family-local calendar day (`yyyy-mm-dd`) the extra-time request applies to. */
  timeRequestDay: string;
  /** True once the request's family-local day is strictly before today's family-local day. */
  timeRequestExpired: boolean;
};

/**
 * Single server-owned expiry decision for daily-limit extra-time requests (#1602).
 * Compares the request's `createdAt` against `now` in `Family.timezone` via `familyLocalDay`
 * so clients perform no clock math and traveling parents follow the child's family day.
 */
export function timeRequestDayState(
  alert: { category: string; metadata: unknown; createdAt?: Date | string | null },
  timeZone: string | null | undefined,
  now: Date = new Date(),
): TimeRequestDayState | null {
  if (timeRequestMinutes(alert) === null) return null;
  const createdAt = alert.createdAt instanceof Date
    ? alert.createdAt
    : typeof alert.createdAt === "string"
      ? new Date(alert.createdAt)
      : null;
  if (!createdAt || !Number.isFinite(createdAt.getTime())) return null;
  const timeRequestDay = familyLocalDay(createdAt, timeZone);
  const today = familyLocalDay(now, timeZone);
  return { timeRequestDay, timeRequestExpired: timeRequestDay < today };
}

export function withTimeRequestDayState<T>(
  alert: T,
  timeZone: string | null | undefined,
  now: Date = new Date(),
): T {
  const row = alert && typeof alert === "object" ? (alert as Record<string, unknown>) : null;
  if (!row || typeof row.category !== "string") return alert;
  const state = timeRequestDayState(
    {
      category: row.category,
      metadata: row.metadata,
      createdAt: row.createdAt as Date | string | null | undefined,
    },
    timeZone,
    now,
  );
  return state ? ({ ...row, ...state } as T) : alert;
}

export async function resolveTimeRequest(
  alertId: string,
  parentId: string,
  familyId: string,
  decision: TimeDecision,
) {
  const result = await prisma.$transaction(async (tx) => {
    // The child before its alert, the order its deletion takes them in: a grant may create the child's rules row,
    // which needs the child, and the two would wait for each other. KEY SHARE, so ordinary changes go on.
    const owner = await tx.alert.findUnique({ where: { id: alertId }, select: { childId: true } });
    if (!owner?.childId) return { status: "not_found" } as const;
    await tx.$queryRaw`SELECT id FROM "Child" WHERE id = ${owner.childId} FOR KEY SHARE`;
    // Serialize all decisions for this alert, including retries. Keep the grant, command
    // rows, server-owned receipt and acknowledgement together until commit.
    const [locked] = await tx.$queryRaw<{ id: string }[]>`
      SELECT id FROM "Alert" WHERE id = ${alertId} FOR UPDATE
    `;
    if (!locked) return { status: "not_found" } as const;

    const alert = await tx.alert.findUnique({
      where: { id: alertId },
      include: {
        child: { select: { familyId: true, family: { select: { region: true, timezone: true } } } },
        timeRequestResolution: true,
      },
    });
    if (!alert || !alert.childId || !alert.child || alert.heldDuringSetup || timeRequestMinutes(alert) === null) {
      return { status: "not_found" } as const;
    }
    const parent = await tx.parent.findUnique({
      where: { id: parentId },
      select: { familyId: true, displayName: true },
    });
    if (alert.child.familyId !== familyId || parent?.familyId !== familyId) {
      return { status: "forbidden" } as const;
    }
    const consent = await checkActiveConsent(alert.childId, alert.child.family.region, tx);
    if (!consent.active) {
      return { status: "consent_required", reason: consent.reason, jurisdiction: consent.jurisdiction } as const;
    }
    if (alert.acknowledged || alert.timeRequestResolution) {
      return { status: "already_resolved", resolution: alert.timeRequestResolution } as const;
    }

    const resolvedAt = new Date();
    const dayState = timeRequestDayState(alert, alert.child.family.timezone, resolvedAt);
    if (dayState?.timeRequestExpired) {
      return {
        status: "expired",
        timeRequestDay: dayState.timeRequestDay,
        timeRequestExpired: true as const,
      } as const;
    }
    const minutes = decision.action === "grant" ? decision.minutes : null;
    const ruleSet = minutes === null
      ? null
      : await tx.ruleSet.upsert({
          where: { childId: alert.childId },
          create: { ...defaultRuleSetRow(alert.childId), bonusMinutesToday: minutes },
          update: { bonusMinutesToday: { increment: minutes }, rulesVersion: { increment: 1 } },
        });
    const devices = minutes === null ? [] : await tx.device.findMany({
      where: { childId: alert.childId, pairedAt: { not: null } },
      select: { id: true },
    });
    const commands = devices.length === 0 ? [] : await tx.deviceCommand.createManyAndReturn({
      data: devices.map(({ id: deviceId }) => ({
        deviceId,
        type: "bonus_time",
        payload: { minutes },
        requestedBy: parentId,
        createdAt: resolvedAt,
        expiresAt: new Date(resolvedAt.getTime() + ttlFor("bonus_time") * 1000),
      })),
    });
    const resolution = await tx.timeRequestResolution.create({
      data: { alertId, action: decision.action, minutes, actorName: parent.displayName, resolvedAt },
    });
    await tx.alert.update({ where: { id: alertId }, data: { acknowledged: true } });
    return { status: "resolved", resolution, commands, ruleSet, childId: alert.childId } as const;
  });

  if (result.status !== "resolved") return result;
  for (const command of result.commands) {
    void wakeForDeviceCommand(toMessage(command)).catch(() => undefined);
  }
  if (result.ruleSet) {
    const rules = toApiRuleSet(result.ruleSet as unknown as Record<string, unknown>);
    void filterAgentRules(result.childId, rules)
      .then((filtered) => publishJson(`child:${result.childId}:rules`, filtered))
      .catch(() => undefined);
  } else {
    // #1295: wake paired devices on explicit decline ("Not today") so an open C-03 screen clears
    // "Waiting for a reply" without waiting for the 2-hour pending window.
    void notifyDevicesForRequestDecision(result.childId, "time_request_declined").catch(() => undefined);
  }
  return { status: result.status, resolution: result.resolution } as const;
}
