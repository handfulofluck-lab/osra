import { parseArgs } from "node:util";
import { prisma } from "../db.js";
import { countRestoreMessages, sendRestoreMessages } from "../lib/restoreMessage.js";
import { restoreIdFromEnv } from "../lib/restoreRecord.js";

/**
 * The one email to every parent and the one notice per family after a restore, when `restore-replay` is finished and the server is open again:
 *
 *   node dist/scripts/restore-message.js check --backup-at 2026-12-31T07:40:00Z                          # sends nothing
 *   node dist/scripts/restore-message.js send  --backup-at 2026-12-31T07:40:00Z --parents 12 --by <who>
 *
 * `--backup-at` is the moment the database was brought back to. `--parents` is the number from `check`, after a person
 * agreed to it. Whoever got the email never gets it again, so an interrupted run can simply be repeated.
 */
async function main(args: string[]): Promise<void> {
  const text = { type: "string" } as const;
  const { positionals: [word], values } = parseArgs({ args, allowPositionals: true, options: { "backup-at": text, parents: text, by: text } });
  const at = values["backup-at"] ?? "";
  const from = new Date(at);
  if ((word !== "check" && word !== "send") || Number.isNaN(from.getTime()) || !/(Z|[+-]\d\d:\d\d)$/.test(at)) {
    throw new Error("usage: restore-message check | send --backup-at <time with its zone, such as 2026-12-31T07:40:00Z>");
  }
  const opts = { restoreId: restoreIdFromEnv(), from };
  if (word === "check") return console.log(`[restore-message] ${await countRestoreMessages(opts)} parents are waiting`);
  if (!values.by) throw new Error("usage: --by <who runs this>");
  if (!/^\d+$/.test(values.parents ?? "")) throw new Error("usage: --parents <number>");
  const log = (line: string) => console.log(`[restore-message] ${line}`);
  log(`${new Date().toISOString()} send by ${values.by}`);
  const result = await sendRestoreMessages({ ...opts, parents: Number(values.parents), log });
  log(JSON.stringify(result));
  if (result.failed > 0) throw new Error(`${result.failed} emails didn't go out. Run "check" and "send" again`);
}

try {
  await main(process.argv.slice(2));
} catch (err) {
  console.error("[restore-message] NOT finished:", err);
  process.exitCode = 1;
} finally {
  await prisma.$disconnect();
}
process.exit(); // the modules above keep timers of the server open
