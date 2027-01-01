import { prisma } from "../db.js";
import { aggregateSocialEventFeedback } from "../lib/socialFeedback.js";
import { voteCountsReleased } from "../lib/marketGate.js";
import { requireOpenRestoreRecord } from "../lib/restoreRecord.js";

/**
 * Prints how parents judged OSRA's alerts, as one small table for the dashboard. Only numbers, by week, topic and AI
 * version, from five votes up.
 */
try {
  if (voteCountsReleased()) {
    await requireOpenRestoreRecord(); // after a restore, a "no" must be written again first
    console.log("week\ttopic\tai_version\tconcerning\tnot_concerning");
    for (const b of await aggregateSocialEventFeedback()) {
      console.log([b.week, b.topCategory ?? "-", b.modelVersion ?? "-", b.concerning, b.notConcerning].join("\t"));
    }
  } else {
    console.log("Counting parents' answers is not released on this server.");
  }
} finally {
  await prisma.$disconnect();
}
