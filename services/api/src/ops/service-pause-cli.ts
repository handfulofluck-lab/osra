/**
 * #2024: the team's four actions on the payment pause. Run as a one-off ECS task from the API image, like
 * `client-versions-cli.ts`; AWS IAM decides who may. Examples (container command override):
 *
 *   node dist/ops/service-pause-cli.js --status
 *   node dist/ops/service-pause-cli.js --release            the job stopped itself, a person has looked, it may go on
 *   node dist/ops/service-pause-cli.js --resume <familyId>  this family's pause is wrong: protection starts again
 *   node dist/ops/service-pause-cli.js --after-restore      the database was restored: counts only, changes nothing
 *   node dist/ops/service-pause-cli.js --after-restore --apply <families>  the same number again: raises them all
 *
 * Prints one JSON line. Counts and ids only.
 */
import { prisma } from "../db.js";
import { serializable } from "../lib/entitlement.js";
import { announceService } from "../lib/pausedDevices.js";
import { endingOf, holdOf, resumeService } from "../lib/servicePause.js";

/** Above every number a device can have heard before the restore: each pause and each end of one adds only 1. */
const RESTORE_STEP = 1_000_000;

/**
 * A restore brings old numbers back, and a device throws away a "paused" that is not above every "running" it heard.
 * A family without a row counts as 0, so it gets one. Run again by mistake, the numbers only go higher.
 */
async function raiseAfterRestore(expected: number | null, now: Date): Promise<Record<string, unknown>> {
  return prisma.$transaction(async (tx) => {
    const families = await tx.family.findMany({ select: { id: true } });
    const rows = await tx.servicePause.count();
    const found = { families: families.length, rows, missing: families.length - rows };
    if (expected === null) return { event: "service_pause.after_restore", dryRun: true, ...found };
    if (expected !== families.length) throw new Error(`nothing changed: ${families.length} families, not ${expected}`);
    const created = await tx.servicePause.createMany({ data: families.map(({ id }) => ({ familyId: id, since: now })), skipDuplicates: true });
    const raised = await tx.servicePause.updateMany({ data: { version: { increment: RESTORE_STEP } } });
    if (raised.count !== families.length) throw new Error(`nothing changed: ${raised.count} rows for ${families.length} families`);
    return { event: "service_pause.after_restore", dryRun: false, ...found, created: created.count, raised: raised.count };
  }, { timeout: 120_000 });
}

export async function servicePauseCommand(argv: string[], now = new Date()): Promise<Record<string, unknown>> {
  const [action, familyId, ...rest] = argv;
  if (action === "--status" && !familyId) {
    const control = await prisma.pauseControl.findUniqueOrThrow({ where: { id: 1 } });
    const [paused, announced] = await Promise.all([
      prisma.servicePause.findMany({ where: { state: "paused" }, select: { familyId: true, since: true } }),
      prisma.servicePause.findMany({ where: { pausesAt: { not: null } }, select: { familyId: true, pausesAt: true, warnedAt: true } }),
    ]);
    return { event: "service_pause.status", stoppedAt: control.stoppedAt, releasedAt: control.releasedAt, paused, announced };
  }
  if (action === "--release" && !familyId) {
    const { count } = await prisma.pauseControl.updateMany({ where: { id: 1, stoppedAt: { not: null } }, data: { stoppedAt: null, releasedAt: now } });
    return { event: "service_pause.released", released: count === 1 };
  }
  if (action === "--resume" && familyId && /^[A-Za-z0-9_-]{1,64}$/.test(familyId) && rest.length === 0) {
    const resumed = await serializable(async (tx) => {
      const rows = await tx.familyPurchase.findMany({ where: { familyId } });
      const hold = holdOf(rows, now) ?? endingOf(rows, now);
      // The same hold does not pause the family again. The next payment clears this.
      return resumeService(tx, familyId, now, hold?.row.storeRefHash ?? null);
    });
    if (resumed) await announceService(familyId);
    return { event: "service_pause.ended", familyId, reason: "team", resumed };
  }
  if (action === "--after-restore" && argv.length === 1) return raiseAfterRestore(null, now);
  if (action === "--after-restore" && argv[1] === "--apply" && /^\d{1,9}$/.test(argv[2] ?? "") && argv.length === 3) {
    return raiseAfterRestore(Number(argv[2]), now);
  }
  throw new Error("usage: --status | --release | --resume <familyId> | --after-restore [--apply <families>]");
}

// Run only as a script, never on import.
if (process.argv[1] && /service-pause-cli\.(js|ts)$/.test(process.argv[1])) {
  servicePauseCommand(process.argv.slice(2))
    .then((result) => console.log(JSON.stringify(result)))
    .catch((err: unknown) => {
      console.error("service-pause failed", err instanceof Error ? err.message : err);
      process.exitCode = 1;
    })
    .finally(() => prisma.$disconnect());
}
