/**
 * ADR-0060 (#1683): the team's way to ask which build a device runs, and how many devices run each build.
 *
 * Run as a one-off ECS task from the API image, with the API's own task role (who may run it = AWS IAM: Claude and
 * Codex only). There is no HTTP surface. Examples (container command override):
 *
 *   node dist/ops/client-versions-cli.js --device <deviceId>
 *   node dist/ops/client-versions-cli.js --child <childId>
 *   node dist/ops/client-versions-cli.js --family <familyId>
 *   node dist/ops/client-versions-cli.js --census
 *
 * Prints one JSON document to stdout (the task's log stream). Ids, build facts and counts only; every read is
 * inside a READ ONLY transaction. Runbook: docs/TESTING.md, "Which build is a device on".
 */
import { prisma } from "../db.js";
import { census, lookupDevices, type LookupTarget } from "./clientVersions.js";

export type CliRequest = { mode: "census" } | { mode: "lookup"; target: LookupTarget };

const ID = /^[A-Za-z0-9_-]{1,64}$/;

/** Exactly one mode; an id must look like an id, so a pasted name or email is refused before any query. */
export function parseArgs(argv: string[]): CliRequest | { error: string } {
  const [flag, value, ...rest] = argv;
  if (rest.length > 0) return { error: "one mode at a time" };
  if (flag === "--census" && value === undefined) return { mode: "census" };
  const key = flag === "--device" ? "deviceId" : flag === "--child" ? "childId" : flag === "--family" ? "familyId" : null;
  if (key === null) return { error: "usage: --device <id> | --child <id> | --family <id> | --census" };
  if (value === undefined || !ID.test(value)) return { error: `${flag} needs an id` };
  return { mode: "lookup", target: { [key]: value } as LookupTarget };
}

async function main(): Promise<number> {
  const request = parseArgs(process.argv.slice(2));
  if ("error" in request) {
    console.error(request.error);
    return 2;
  }
  try {
    const result =
      request.mode === "census" ? await census(prisma) : { devices: await lookupDevices(prisma, request.target) };
    console.log(JSON.stringify({ msg: request.mode === "census" ? "client_version_census" : "client_version_lookup", ...result }));
    return 0;
  } finally {
    await prisma.$disconnect();
  }
}

// Run only as a script, never on import (tests import `parseArgs`).
if (process.argv[1] && /client-versions-cli\.(js|ts)$/.test(process.argv[1])) {
  main().then(
    (code) => process.exit(code),
    (err) => {
      console.error("client-versions failed", err instanceof Error ? err.message : err);
      process.exit(1);
    },
  );
}
