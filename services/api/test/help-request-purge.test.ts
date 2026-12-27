// #2031: the job that keeps the 30 days, and the alarms that watch it (same pattern as #816 and #1377).
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", () => ({ prisma: prismaMock }));

import { runHelpRequestPurge, startHelpRequestPurgeScheduler, stopHelpRequestPurgeScheduler } from "../src/jobs/helpRequestPurge.js";

const read = (relative: string) => readFileSync(fileURLToPath(new URL(relative, import.meta.url)), "utf8");
let lines: string[];

beforeEach(() => {
  resetPrismaMock();
  lines = [];
  vi.spyOn(console, "log").mockImplementation((line) => void lines.push(String(line)));
  vi.spyOn(console, "error").mockImplementation((line) => void lines.push(String(line)));
});
afterEach(() => {
  stopHelpRequestPurgeScheduler();
  vi.useRealTimers();
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
});

describe("the clean-up of Ask for help messages", () => {
  it("deletes two hours before the 30 days are over and writes a count, also with the feature off", async () => {
    vi.stubEnv("HELP_REQUESTS_ENABLED", "0");
    prismaMock.helpRequest.deleteMany.mockResolvedValue({ count: 3 });
    await runHelpRequestPurge(new Date("2027-01-31T00:00:00Z"));
    expect(prismaMock.helpRequest.deleteMany).toHaveBeenCalledWith({ where: { createdAt: { lte: new Date("2027-01-01T02:00:00Z") } } });
    expect(lines.map((l) => JSON.parse(l))).toEqual([{ event: "help_request_purge_completed", deleted: 3 }]);
  });

  it("a failed run writes the failed line without the database's text, and does not throw", async () => {
    prismaMock.helpRequest.deleteMany.mockRejectedValue(Object.assign(new Error("secret row value"), { code: "P2024" }));
    await runHelpRequestPurge();
    expect(lines.map((l) => JSON.parse(l))).toEqual([{ event: "help_request_purge_failed", reason: "P2024" }]);
  });

  it("runs at start and every half hour, and a failure does not stop the next run", async () => {
    vi.useFakeTimers();
    prismaMock.helpRequest.deleteMany.mockRejectedValueOnce(new Error("down")).mockResolvedValue({ count: 0 });
    startHelpRequestPurgeScheduler({} as NodeJS.ProcessEnv);
    await vi.advanceTimersByTimeAsync(0);
    expect(prismaMock.helpRequest.deleteMany).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(60 * 60_000);
    expect(prismaMock.helpRequest.deleteMany).toHaveBeenCalledTimes(3);
  });

  it("the server starts it", () => {
    expect(read("../src/server.ts")).toMatch(/^startHelpRequestPurgeScheduler\(\);$/m);
  });

  it("each event the job writes has its CloudWatch filter, and no other name is filtered", () => {
    const names = (text: string, pattern: RegExp) => [...new Set([...text.matchAll(pattern)].map((m) => m[1]))].sort();
    const emitted = names(read("../src/jobs/helpRequestPurge.ts"), /event: "([a-z_]+)"/g);
    const filtered = names(read("../../../infra/terraform/env/help_request_alarms.tf"), /event\s*=\s*"([a-z_]+)"/g);
    expect(emitted).toEqual(["help_request_purge_completed", "help_request_purge_failed"]);
    expect(filtered).toEqual(emitted);
  });
});
