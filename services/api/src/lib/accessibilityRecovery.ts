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
 * #1706: clears any open (`acknowledged: false`) accessibility-off tamper alerts for [deviceId]
 * when the child phone reports that accessibility is bound and protecting again (via
 * `accessibility_restored` or an authenticated telemetry capabilities upload), and broadcasts the
 * updated alert state to connected parent clients so the parent's status clears immediately.
 *
 * Idempotent: calling twice for the same off/on pair clears 0 rows and publishes 0 events on the
 * second call.
 */
export async function clearOpenAccessibilityOffAlerts(input: {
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

  const matching = candidates.filter((row) =>
    isAccessibilityOffTamperAlert(row.category, row.metadata),
  );
  if (matching.length === 0) return 0;

  let cleared = 0;
  for (const row of matching) {
    const nextMetadata = {
      ...metadataRecord(row.metadata),
      restoredAt: restoredAt.toISOString(),
      restoredBy: input.source,
    } as Prisma.InputJsonValue;
    const transitioned = await prisma.alert.updateMany({
      where: { id: row.id, acknowledged: false },
      data: {
        acknowledged: true,
        metadata: nextMetadata,
      },
    });
    if (transitioned.count > 0) {
      cleared += transitioned.count;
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
  return cleared;
}
