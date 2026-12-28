import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { publishFamilyEvent } from "../realtime/gateway.js";

const ACCESSIBILITY_OFF_TYPES = new Set(["accessibility_off", "accessibility"]);

function metadataRecord(raw: unknown): Record<string, unknown> {
  return raw && typeof raw === "object" && !Array.isArray(raw)
    ? (raw as Record<string, unknown>)
    : {};
}

export function isAccessibilityOffTamperAlert(
  category: string,
  metadata: unknown,
): boolean {
  if (category !== "tamper") return false;
  const type = metadataRecord(metadata).type;
  return typeof type === "string" && ACCESSIBILITY_OFF_TYPES.has(type);
}

/**
 * #1706 (Claude ruling 7638064433): the child's phone NEVER marks an alert as reviewed
 * (`acknowledged` stays `false` until a parent reviews it). Instead, when accessibility comes
 * back on (via `accessibility_restored` or a healthy telemetry capabilities upload), stamp
 * `metadata.restoredAt` + `metadata.restoredBy` once on any open `accessibility_off` /
 * `accessibility` tamper alert that does not already carry `restoredAt`, and publish the updated
 * alert metadata. The device's protection status clears from the capability report.
 *
 * Idempotent: alerts already carrying `restoredAt` are skipped (0 updates, 0 extra broadcasts).
 */
export async function markOpenAccessibilityOffAlertsRestored(input: {
  deviceId: string;
  familyId: string;
  restoredAt?: Date;
  source: "accessibility_restored" | "telemetry";
}): Promise<number> {
  const restoredAt = input.restoredAt ?? new Date();
  const candidates = await prisma.alert.findMany({
    where: {
      deviceId: input.deviceId,
      category: "tamper",
      acknowledged: false,
    },
    select: {
      id: true,
      category: true,
      metadata: true,
    },
  });

  const matching = candidates.filter((row) => {
    if (!isAccessibilityOffTamperAlert(row.category, row.metadata)) return false;
    const meta = metadataRecord(row.metadata);
    return typeof meta.restoredAt !== "string" || meta.restoredAt.trim() === "";
  });
  if (matching.length === 0) return 0;

  let stamped = 0;
  for (const row of matching) {
    const nextMetadata = {
      ...metadataRecord(row.metadata),
      restoredAt: restoredAt.toISOString(),
      restoredBy: input.source,
    } as Prisma.InputJsonValue;
    const transitioned = await prisma.alert.updateMany({
      where: { id: row.id, acknowledged: false },
      data: {
        metadata: nextMetadata,
      },
    });
    if (transitioned.count > 0) {
      stamped += transitioned.count;
      const updated = await prisma.alert.findUnique({ where: { id: row.id } });
      if (updated) {
        await publishFamilyEvent(input.familyId, {
          type: "alert",
          payload: updated,
          ts: restoredAt.toISOString(),
        }).catch(() => {});
      }
    }
  }
  return stamped;
}
