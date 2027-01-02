/**
 * #2484: gives families the plan without a store purchase, up to a fixed day: the families that test today, and the
 * stores' reviewers. Run as a one-off ECS task from the API image, like `client-versions-cli.ts`; AWS IAM decides who
 * may. Examples (container command override):
 *
 *   node dist/ops/plan-grant-cli.js --family <familyId> --until 2027-03-31
 *   node dist/ops/plan-grant-cli.js --connected --until 2027-03-31                     counts only, changes nothing
 *   node dist/ops/plan-grant-cli.js --connected --until 2027-03-31 --apply <families>  the same number again: grants
 *
 * `--connected` means every family that has a connected device and no plan now. The plan ends at the end of that day,
 * UTC. Run again, it moves the day. Prints one JSON line. Counts and ids only.
 */
import { prisma } from "../db.js";
import { entitlement, grantEntitlement } from "../lib/entitlement.js";

const ID = /^[A-Za-z0-9_-]{1,64}$/;
const USAGE = "usage: --family <familyId> --until <YYYY-MM-DD> | --connected --until <YYYY-MM-DD> [--apply <families>]";

function endOfDay(day: string | undefined, now: Date): string {
  const end = new Date(`${day}T23:59:59.000Z`);
  // `toISOString` again: "2027-02-31" would otherwise quietly become 3 March.
  if (!/^\d{4}-\d{2}-\d{2}$/.test(day ?? "") || Number.isNaN(end.getTime()) || !end.toISOString().startsWith(day!)) throw new Error(USAGE);
  if (end <= now) throw new Error("the day has passed");
  return end.toISOString();
}

async function grant(familyId: string, until: string, now: Date): Promise<void> {
  await grantEntitlement({
    familyId, source: "grant", state: "active", productId: "team_grant", expiresAt: until, autoRenews: false,
    storeRef: `team_grant:${familyId}`, effectiveAt: now.toISOString(), cause: "team_grant",
  });
}

export async function planGrantCommand(argv: string[], now = new Date()): Promise<Record<string, unknown>> {
  if (argv[0] === "--family" && ID.test(argv[1] ?? "") && argv[2] === "--until" && argv.length === 4) {
    const until = endOfDay(argv[3], now);
    if (!(await prisma.family.findUnique({ where: { id: argv[1] }, select: { id: true } }))) throw new Error("no such family");
    await grant(argv[1], until, now);
    return { event: "plan_grant.family", familyId: argv[1], until };
  }
  const apply = argv.length === 5 && argv[3] === "--apply" && /^\d{1,9}$/.test(argv[4]) ? Number(argv[4]) : null;
  if (argv[0] !== "--connected" || argv[1] !== "--until" || (argv.length !== 3 && apply === null)) throw new Error(USAGE);
  const until = endOfDay(argv[2], now);
  const connected = await prisma.family.findMany({
    where: { children: { some: { devices: { some: { pairedAt: { not: null } } } } } },
    select: { id: true },
  });
  const without: string[] = [];
  for (const { id } of connected) if (!(await entitlement(id, now)).plan) without.push(id);
  const found = { connected: connected.length, withoutPlan: without.length, until };
  if (apply === null) return { event: "plan_grant.connected", dryRun: true, ...found };
  if (apply !== without.length) throw new Error(`nothing changed: ${without.length} families, not ${apply}`);
  for (const id of without) await grant(id, until, now);
  return { event: "plan_grant.connected", dryRun: false, ...found, granted: without.length };
}

// Run only as a script, never on import.
if (process.argv[1] && /plan-grant-cli\.(js|ts)$/.test(process.argv[1])) {
  planGrantCommand(process.argv.slice(2))
    .then((result) => console.log(JSON.stringify(result)))
    .catch((err: unknown) => {
      console.error("plan-grant failed", err instanceof Error ? err.message : err);
      process.exitCode = 1;
    })
    .finally(() => prisma.$disconnect());
}
