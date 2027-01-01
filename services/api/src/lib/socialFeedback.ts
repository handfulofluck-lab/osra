import { randomUUID } from "node:crypto";
import type { PrismaClient, SocialEventFeedback } from "@prisma/client";
import { prisma } from "../db.js";
import { checkActiveConsent } from "./consent.js";
import { voteCountCountryOpen, voteCountsReleased, type MarketSignals } from "./marketGate.js";
import { mayCountVotes } from "./trainingIntakeGate.js";

export const SOCIAL_FEEDBACK_MIN_BUCKET = 5;

export type VoteBucket = {
  /** The Monday (UTC) of the week in which the parents last chose. */
  week: string;
  topCategory: string | null;
  modelVersion: string | null;
  concerning: number;
  notConcerning: number;
  total: number;
};

type CountedVotes = Omit<VoteBucket, "concerning" | "notConcerning" | "total"> & MarketSignals & {
  parentId: string; childId: string; sameFamily: boolean; verdict: string; votes: number;
};

/**
 * How parents judged OSRA's alerts (#1065): numbers by week, topic and AI version, from five votes up. No message, no
 * name, no family, no language. Empty until the count has its release; then only for the open countries.
 */
export async function aggregateSocialEventFeedback(): Promise<VoteBucket[]> {
  if (!voteCountsReleased()) return [];
  // This query only finds candidates; it makes no consent decision of its own. Every parent and child go through the
  // same gates as processing, evaluated now: the country, the consent for the child, and the separate approval for AI model
  // learning of the parent who voted (#1373). A parent without it is not counted, whatever another parent chose.
  const rows = await prisma.$queryRaw<CountedVotes[]>`
    SELECT feedback."parentId", event."childId", family."region"::text AS "region", family."timezone", family."timezoneSource",
      (voter."familyId" = child."familyId") AS "sameFamily",
      to_char(date_trunc('week', feedback."lastChangedAt"), 'YYYY-MM-DD') AS "week",
      feedback."topCategory", feedback."modelVersion", feedback."verdict", count(*)::int AS "votes"
    FROM "SocialEventFeedback" AS feedback
    JOIN "SocialEvent" AS event ON event."id" = feedback."socialEventId"
    JOIN "Child" AS child ON child."id" = event."childId"
    JOIN "Family" AS family ON family."id" = child."familyId"
    JOIN "Parent" AS voter ON voter."id" = feedback."parentId"
    GROUP BY 1, 2, 3, 4, 5, 6, 7, 8, 9, 10
  `;
  const allowed = new Map<string, boolean>();
  const buckets = new Map<string, VoteBucket>();
  for (const row of rows) {
    if (row.verdict !== "concerning" && row.verdict !== "not_concerning") continue;
    const pair = JSON.stringify([row.parentId, row.childId]);
    if (!allowed.has(pair)) allowed.set(pair, await mayCount(row));
    if (!allowed.get(pair)) continue;
    const dimensions = { week: row.week, topCategory: row.topCategory, modelVersion: row.modelVersion };
    const key = JSON.stringify(dimensions);
    const bucket = buckets.get(key) ?? { ...dimensions, concerning: 0, notConcerning: 0, total: 0 };
    if (row.verdict === "concerning") bucket.concerning += row.votes;
    else bucket.notConcerning += row.votes;
    bucket.total += row.votes;
    buckets.set(key, bucket);
  }
  return [...buckets.values()]
    .filter((bucket) => bucket.total >= SOCIAL_FEEDBACK_MIN_BUCKET)
    .sort((a, b) => JSON.stringify(a).localeCompare(JSON.stringify(b)));
}

async function mayCount(row: CountedVotes): Promise<boolean> {
  if (!voteCountCountryOpen(row)) return false;
  const consent = await checkActiveConsent(row.childId, row.region ?? undefined);
  if (!voteCountCountryOpen(row, [consent.jurisdiction ?? consent.consent?.jurisdiction])) return false;
  return mayCountVotes({
    parentId: row.parentId, childId: row.childId, region: row.region ?? "",
    childInParentsFamily: row.sameFamily, childConsentActive: consent.active,
  });
}

/**
 * What a vote stores (Karim's ruling D6, #1375): the vote, the category and the model version, nothing else about
 * the message. The table's `lang`, `topScore`, `cutoff`, `path` and `severity` columns are no longer written.
 */
export type SocialEventFeedbackWrite = {
  socialEventId: string;
  parentId: string;
  verdict: "concerning" | "not_concerning";
  modelVersion: string | null;
  topCategory: string | null;
};

export async function writeSocialEventFeedback(
  data: SocialEventFeedbackWrite,
  client: Pick<PrismaClient, "$queryRaw" | "socialEventFeedback"> = prisma,
  now: Date = new Date(),
): Promise<SocialEventFeedback> {
  const rows = await client.$queryRaw<SocialEventFeedback[]>`
    INSERT INTO "SocialEventFeedback" (
      "id", "socialEventId", "parentId", "verdict", "firstVotedAt", "lastChangedAt", "changeCount",
      "modelVersion", "topCategory"
    ) VALUES (
      ${randomUUID()}, ${data.socialEventId}, ${data.parentId}, ${data.verdict}, ${now}, ${now}, 0,
      ${data.modelVersion}, ${data.topCategory}
    )
    ON CONFLICT ("socialEventId", "parentId") DO UPDATE SET
      "verdict" = EXCLUDED."verdict",
      "lastChangedAt" = EXCLUDED."lastChangedAt",
      "changeCount" = "SocialEventFeedback"."changeCount" + 1
    WHERE "SocialEventFeedback"."verdict" <> EXCLUDED."verdict"
    RETURNING *
  `;
  if (rows[0]) return rows[0];
  return client.socialEventFeedback.findUniqueOrThrow({
    where: { socialEventId_parentId: { socialEventId: data.socialEventId, parentId: data.parentId } },
  });
}
