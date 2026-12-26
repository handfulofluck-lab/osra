import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

// #1305: the monthly training batch is a one-shot command. If anything it loads opens a connection (the realtime
// gateway opens Redis when it is loaded), the command prints its answer and then never exits.
// Mutant: lib/incomingPreviews.ts takes normalizeSocialMonitoring from ruleSync.js again. Fails here after 30 s.
describe("training batch command", () => {
  it("ends by itself after --help", () => {
    const run = spawnSync(process.execPath, ["--import", "tsx", "src/scripts/run-training-batch.ts", "--help"], {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      encoding: "utf8",
      timeout: 30_000,
    });
    expect(run.stdout).toContain("Usage: node dist/scripts/run-training-batch.js");
    expect(run.error).toBeUndefined();
    expect(run.status).toBe(0);
  }, 40_000);
});
