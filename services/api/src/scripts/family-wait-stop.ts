import { createHash } from "node:crypto";
import { prisma } from "../db.js";
import { stopFamilyWait } from "../lib/familyDeletionWait.js";
import { getRedis } from "../redis.js";

/**
 * #2400: support stops the deletion a family is waiting for. It can only stop one: nothing here starts, shortens or
 * finishes a deletion.
 *
 *   node dist/scripts/family-wait-stop.js <SHA-256 of the parent's email address in lower case, in hex> <who runs it>
 *
 * Any parent of the family counts, the owner or the one who wrote to us. It takes the hash because the words of a command
 * stay in the cloud's logs, and an email address doesn't belong there. What it prints
 * is the trace of its use: the time, who ran it and what happened, but no address or id of a parent.
 */
const wanted = (process.argv[2] ?? "").trim().toLowerCase();
const by = (process.argv[3] ?? "").trim();
try {
  if (!/^[0-9a-f]{64}$/.test(wanted) || !/^[\p{L}\p{N} .-]{2,40}$/u.test(by)) throw new Error("usage: family-wait-stop <sha256 of the email address in lower case> <who runs it>");
  let stopped = false;
  for (const { id, familyId } of await prisma.familyDeletionRequest.findMany({ where: { state: "waiting" }, select: { id: true, familyId: true } })) {
    const parents = await prisma.parent.findMany({ where: { familyId }, select: { email: true } });
    if (!parents.some((p) => createHash("sha256").update(p.email.trim().toLowerCase()).digest("hex") === wanted)) continue;
    stopped = await stopFamilyWait(id, { error: (...said: unknown[]) => console.error(...said) } as Parameters<typeof stopFamilyWait>[1]);
  }
  console.log(`[family-wait] support stop at ${new Date().toISOString()} by ${by}:`, stopped ? "stopped: nothing will be deleted, and every parent gets an email" : "no deletion is waiting for this address");
} catch (err) {
  console.error(err instanceof Error ? err.message : err);
  process.exitCode = 1;
} finally {
  await prisma.$disconnect();
  getRedis().disconnect();
}
