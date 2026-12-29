import { prisma } from "../db.js";
import { formatSocialAlertBody, socialAlertContentKind, socialAlertDisplayApp } from "./socialAlertWindow.js";

/**
 * ADR-0097 (#2378): after 90 days the name or number of the sender or chat leaves an alert, together with the message
 * text. An alert about a flagged video loses the channel, the title and the video's id, which leads to both. The alert
 * itself stays: app, kind, level, time, count, read or not.
 */
export const MESSAGE_RETENTION_DAYS = 90;

/** Every kind of alert that names who wrote, or a video. `unknown_contact` is written by the phone, the others here. */
const NAMED_CATEGORIES = ["social_concern", "gaming_chat", "unknown_contact", "ai_concern"];

/** `contactKey` is a keyed digest of the name, so it goes with it. */
const NAME_KEYS = ["contact", "contactKey", "channel", "videoId"];
/** The names inside `metadata.bodyParams`. The update below removes exactly these. */
const PARAM_KEYS = ["contact", "channel"];

/** What the Parent app says for these alerts already (`alertBodyUnknownContact`, `alertTitleAiConcern` and so on). */
const UNKNOWN_CONTACT_BODY = "Your child was contacted by an unknown person.";
const VIDEO_TITLE = "Concerning content";
const VIDEO_BODY = "A flagged YouTube video was watched.";

/** What the text without a name needs. The name itself is never read. */
export interface NamedAlert {
  id: string;
  category: string;
  attemptCount: number;
  app: string | null;
  source: string | null;
  contentKind: string | null;
  videoId: string | null;
  secondCopy: boolean;
}

/** At most `take` alerts after this id whose last message is older than `cutoff` and that still name the sender. */
export function alertsNamingTheSender(cutoff: Date, after: string, take: number) {
  return prisma.$queryRaw<NamedAlert[]>`
    SELECT id, category, "attemptCount", metadata->>'app' AS app, metadata->>'source' AS source,
      metadata->>'contentKind' AS "contentKind", metadata->>'videoId' AS "videoId",
      COALESCE(metadata->'secondCopy' = 'true'::jsonb, false) AS "secondCopy"
    FROM "Alert"
    WHERE id > ${after}
      AND "lastActivityAt" < (${cutoff}::timestamptz AT TIME ZONE 'UTC')
      AND category = ANY(${NAMED_CATEGORIES}::text[])
      AND jsonb_typeof(metadata) = 'object'
      AND (metadata ?| ${NAME_KEYS}::text[] OR metadata->'bodyParams' ?| ${PARAM_KEYS}::text[])
    ORDER BY id LIMIT ${take}`;
}

function bodyWithoutName(alert: NamedAlert): string {
  if (alert.category === "unknown_contact") return UNKNOWN_CONTACT_BODY;
  if (alert.category === "ai_concern") return VIDEO_BODY;
  const appName = alert.app ?? "";
  return formatSocialAlertBody({
    count: alert.attemptCount,
    displayApp: socialAlertDisplayApp(appName, alert.secondCopy),
    contentKind: socialAlertContentKind({ ...alert, appName }),
    isInitial: alert.attemptCount === 1,
  });
}

/**
 * The body is written anew instead of searched for the name, so no older wording can keep it. The database removes the
 * keys itself, and only while the last message is still that old: an alert that gets a new one meanwhile keeps its name.
 */
export function removeSenderName(cutoff: Date, alert: NamedAlert) {
  return prisma.$executeRaw`
    UPDATE "Alert" SET body = ${bodyWithoutName(alert)},
      title = CASE WHEN category = 'ai_concern' THEN ${VIDEO_TITLE} ELSE title END,
      metadata = (metadata - ${NAME_KEYS}::text[]) #- '{bodyParams,contact}' #- '{bodyParams,channel}'
    WHERE id = ${alert.id}
      AND "lastActivityAt" < (${cutoff}::timestamptz AT TIME ZONE 'UTC')
      AND jsonb_typeof(metadata) = 'object'
      AND (metadata ?| ${NAME_KEYS}::text[] OR metadata->'bodyParams' ?| ${PARAM_KEYS}::text[])`;
}
