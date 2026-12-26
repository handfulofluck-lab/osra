import { prisma } from "../db.js";

/** ADR-0097: the child's name goes with the child. The alert says who removed a child, never which one. */
export const CHILD_REMOVED_TITLE = "Child removed";
export const CHILD_REMOVED_BODY_KEY = "alertBodyChildDeletedNoName";

/** English for a Parent app that doesn't know the key: the same sentence as in `app_en.arb`. */
export function childRemovedBody(who: string): string {
  return `${who} removed a child from your family on OSRA. The child's data was deleted, and their devices are no longer protected. Your family list shows who is still there. If this was a mistake, ${who} can add the child again and pair their devices.`;
}

/** At most `take` of these alerts after the id `after` that were stored with the name, of any age. */
export function alertsNamingARemovedChild(after: string, take: number) {
  return prisma.$queryRaw<{ id: string; who: string | null }[]>`
    SELECT id, NULLIF(metadata->'bodyParams'->>'who', '') AS who FROM "Alert"
    WHERE id > ${after} AND category = 'child_deleted'
      AND (metadata->>'bodyKey') IS DISTINCT FROM ${CHILD_REMOVED_BODY_KEY}
    ORDER BY id LIMIT ${take}`;
}

/** Writes the alert as it is written today. An alert without the parent's name keeps "A parent" in the English text only. */
export function removeChildName({ id, who }: { id: string; who: string | null }) {
  const metadata = { bodyKey: CHILD_REMOVED_BODY_KEY, bodyParams: who ? { who } : {} };
  return prisma.$executeRaw`
    UPDATE "Alert" SET title = ${CHILD_REMOVED_TITLE}, body = ${childRemovedBody(who ?? "A parent")},
      metadata = CASE WHEN jsonb_typeof(metadata) = 'object' THEN metadata ELSE '{}' END || ${JSON.stringify(metadata)}::jsonb
    WHERE id = ${id} AND (metadata->>'bodyKey') IS DISTINCT FROM ${CHILD_REMOVED_BODY_KEY}`;
}
