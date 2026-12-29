import { prisma } from "../db.js";
import { HELPLINE_NO_NAME_BODY } from "./helplines.js";

/**
 * ADR-0097: after 90 days an alert about a help or crisis service no longer says which one. Name, topic and id go from
 * the text, the details and `dedupeKey` (`helpline:<id>:<day>`). It then reads like an alert whose service the server
 * doesn't know, which the Parent app shows already.
 */
const NAME_KEYS = ["serviceId", "serviceName", "topic"];
const NO_NAME = { bodyKey: "alertBodyHelplineVisitNoName", bodyParams: {} };

/** At most `take` of these alerts after the id `after` that are older than `cutoff` and can still name the service. */
export function alertsNamingAHelpline(cutoff: Date, after: string, take: number) {
  return prisma.$queryRaw<{ id: string }[]>`
    SELECT id FROM "Alert"
    WHERE id > ${after}
      AND "lastActivityAt" < (${cutoff}::timestamptz AT TIME ZONE 'UTC')
      AND category = 'helpline_visit'
      AND (metadata ?| ${NAME_KEYS}::text[] OR metadata->'bodyParams' ? 'service'
        OR "dedupeKey" NOT LIKE '%helpline:unknown:%' OR body <> ${HELPLINE_NO_NAME_BODY})
    ORDER BY id LIMIT ${take}`;
}

/** Removes the service from one alert. An alert that is counted again meanwhile keeps it. */
export function removeHelplineName(cutoff: Date, id: string) {
  return prisma.$executeRaw`
    UPDATE "Alert" SET body = ${HELPLINE_NO_NAME_BODY}, "dedupeKey" = NULL,
      metadata = CASE WHEN jsonb_typeof(metadata) = 'object' THEN metadata - ${NAME_KEYS}::text[] ELSE '{}' END
        || ${JSON.stringify(NO_NAME)}::jsonb
    WHERE id = ${id}
      AND "lastActivityAt" < (${cutoff}::timestamptz AT TIME ZONE 'UTC')`;
}
