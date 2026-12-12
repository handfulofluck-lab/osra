import { runMonthlyTrainingBatch } from "../src/jobs/trainingFeedbackBatch.js";

/**
 * One-shot CLI entrypoint for the monthly real-user feedback training batch (#1305 item 8).
 *
 * Intended for Codex's AWS Frankfurt monthly scheduled task (EventBridge -> ECS RunTask) or local
 * dry-run verification:
 *   pnpm --filter @familyshield/api exec tsx scripts/run-training-batch.ts [--month YYYY-MM] [--dry-run]
 *
 * Prints a single JSON summary line (counts + status + artifact URI/SHA-256 only; zero PII).
 */
function parseArgs(argv: string[]): { monthKey?: string; dryRun: boolean } {
  let monthKey: string | undefined;
  let dryRun = false;
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--dry-run") {
      dryRun = true;
    } else if (arg === "--month" && argv[i + 1]) {
      const value = argv[i + 1];
      if (!/^\d{4}-(0[1-9]|1[0-2])$/.test(value)) {
        throw new Error(`invalid --month value (expected YYYY-MM): ${value}`);
      }
      monthKey = value;
      i += 1;
    }
  }
  return { monthKey, dryRun };
}

async function main(): Promise<void> {
  const { monthKey, dryRun } = parseArgs(process.argv.slice(2));
  const result = await runMonthlyTrainingBatch({ monthKey, dryRun });
  console.log(JSON.stringify(result));
}

main().catch((err) => {
  console.error("[run-training-batch] failed:", err instanceof Error ? err.message : String(err));
  process.exit(1);
});
