import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";

/**
 * #1704: clears open `update_blocked` and `update_overdue` alerts for a Child Full Android device once
 * authenticated telemetry reports a running build >= the alert's `targetBuild`. Both say the phone still
 * needs the update, and they share one row per build, so either wording is untrue after the update.
 *
 * Only `category: "update_declined"` rows of those two types with `targetBuild <= reportedBuild` are cleared (never `update_declined` user declines or tamper
 * alerts). Stamps `metadata.resolvedByBuild` and `metadata.resolvedAt` alongside `acknowledged: true`
 * so the parent no longer sees an actionable "Update needed" alert after the phone has updated.
 */
export function parsePositiveTargetBuild(raw: unknown): number | null {
  if (typeof raw === "number" && Number.isInteger(raw) && raw > 0) return raw;
  if (typeof raw === "string" && /^[1-9]\d*$/.test(raw.trim())) {
    const parsed = Number.parseInt(raw.trim(), 10);
    return Number.isInteger(parsed) && parsed > 0 ? parsed : null;
  }
  return null;
}

export async function clearOpenUpdateBlockedAlertsForBuild(
  deviceId: string,
  reportedBuild: number,
  now: Date = new Date(),
): Promise<number> {
  if (!deviceId || !Number.isInteger(reportedBuild) || reportedBuild <= 0) return 0;
  const openRows = await prisma.alert.findMany({
    where: {
      deviceId,
      category: "update_declined",
      acknowledged: false,
    },
    select: {
      id: true,
      metadata: true,
    },
  });
  if (!Array.isArray(openRows) || openRows.length === 0) return 0;

  let cleared = 0;
  for (const row of openRows) {
    const meta =
      row.metadata && typeof row.metadata === "object" && !Array.isArray(row.metadata)
        ? (row.metadata as Record<string, unknown>)
        : null;
    if (!meta || (meta.type !== "update_blocked" && meta.type !== "update_overdue")) continue;
    const targetBuild = parsePositiveTargetBuild(meta.targetBuild);
    // Clear when targetBuild is known and reached. Without a readable target only `update_blocked`
    // clears (legacy rows). The server writes the target on every overdue row, so one without it proves nothing.
    if (targetBuild === null ? meta.type === "update_overdue" : reportedBuild < targetBuild) continue;
    await prisma.alert.update({
      where: { id: row.id },
      data: {
        acknowledged: true,
        metadata: {
          ...meta,
          resolvedByBuild: reportedBuild,
          resolvedAt: now.toISOString(),
        } as Prisma.InputJsonValue,
      },
    });
    cleared += 1;
  }
  return cleared;
}
