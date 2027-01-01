import { execFile } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #1373, ADR-0050 on a real Postgres and a real folder, with a moved clock: no raw message waits for training, and a
 * training set is gone within 30 days. Runs on the loopback, trust-only osra_test_* database CI provides, in its own
 * schema. Synthetic families and messages only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "training_retention_1373";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The training retention tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "training_retention_1373");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});
vi.mock("../src/redis.js", () => ({
  getRedis: () => ({ get: async () => null, set: async () => "OK", del: async () => 1 }),
  publishJson: vi.fn(async () => undefined), getJson: vi.fn(async () => null),
  setJson: vi.fn(async () => undefined), setJsonNx: vi.fn(async () => undefined),
}));

const { prisma } = await import("../src/db.js");
const { encryptSnippet } = await import("../src/lib/snippetVault.js");
const { syncTrainingFeedbackSample } = await import("../src/lib/trainingFeedback.js");
const { runMonthlyTrainingBatch } = await import("../src/jobs/trainingFeedbackBatch.js");
const { expireTrainingSets } = await import("../src/lib/trainingRetention.js");
const { runTrainingDataExpiry } = await import("../src/jobs/trainingDataExpiry.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const HOUR = 3_600_000;
const DAY = 24 * HOUR;
const VOTED = new Date("2026-11-20T12:00:00Z");
const RUN = new Date("2026-12-01T03:00:00Z");
const after = (from: Date, ms: number) => new Date(from.getTime() + ms);
const TEXT = "made up message, nobody wrote this";
let familyId: string;
let parentId: string;
let childId: string;
let dir: string;

async function vote(text = TEXT) {
  const previewCipher = encryptSnippet(text);
  const event = await prisma.socialEvent.create({ data: { childId, app: "whatsapp", previewCipher, createdAt: VOTED } });
  const result = await syncTrainingFeedbackSample({
    socialEventId: event.id, parentId, childId, familyId, verdict: "concerning", previewCipher, app: "whatsapp",
    concernTypes: ["bullying"], modelVersion: null, lang: "en", topCategory: null, topScore: null, cutoff: null,
    path: null, severity: "warning", now: VOTED,
  });
  expect(result.stored).toBe(true);
  return event.id;
}
const exportSet = (monthKey = "2026-11", now = RUN) =>
  runMonthlyTrainingBatch({ monthKey, now, minVotes: 1, outputDir: dir });
const manifestOf = (uri: string) => uri.replace(/\.jsonl$/, ".manifest.json");
const runRow = (id: string) => prisma.trainingBatchRun.findUniqueOrThrow({ where: { id } });

describeDatabase("how long AI training data is kept (real Postgres)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: target!.toString() }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);

  beforeEach(async () => {
    vi.spyOn(console, "log").mockImplementation(() => undefined);
    vi.spyOn(console, "error").mockImplementation(() => undefined);
    dir = mkdtempSync(join(tmpdir(), "osra-training-retention-"));
    vi.stubEnv("TRAINING_BATCH_OUTPUT_DIR", dir);
    familyId = (await prisma.family.create({ data: { name: "Training Test", region: "UAE", timezone: "Asia/Dubai" } })).id;
    parentId = (await prisma.parent.create({
      data: { familyId, role: "owner", displayName: "Owner", email: `owner-${familyId}@example.test`, passwordHash: "x" },
    })).id;
    childId = (await prisma.child.create({
      data: { familyId, displayName: "Test Child", birthYear: 2010, birthDate: new Date("2010-06-15T00:00:00Z") },
    })).id;
    await prisma.consentRecord.create({ data: { childId, parentId, method: "checkbox_attestation", jurisdiction: "UAE" } });
    await prisma.parentConsentEvent.create({
      data: { parentId, purpose: "ai_improvement", action: "granted", textVersion: "v1", textHash: "0".repeat(64), locale: "en", surface: "api" },
    });
  });
  afterEach(async () => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
    rmSync(dir, { recursive: true, force: true });
    await prisma.trainingBatchRun.deleteMany();
    await prisma.child.deleteMany();
    await prisma.parent.deleteMany();
    await prisma.family.deleteMany();
  });
  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  // Mutant: keep a copy of the message, encrypted or not, on the vote or on the skipped run.
  it("keeps no copy of the message while a vote waits for a month with enough votes", async () => {
    await vote();
    // Every text the server encrypts has these field names around it, so a copy encrypted again is found too.
    const marks = Object.keys(JSON.parse(encryptSnippet(TEXT)));
    const skipped = await runMonthlyTrainingBatch({ monthKey: "2026-11", now: RUN, minVotes: 2, outputDir: dir });
    expect(skipped).toMatchObject({ status: "skipped_below_threshold", eligibleCount: 1 });
    await expireTrainingSets(after(RUN, 24 * HOUR));

    // The vote still waits, but the only place with the message is the alert itself.
    expect(await prisma.trainingFeedbackSample.count()).toBe(1);
    const tables = await prisma.$queryRaw<Array<{ name: string }>>`
      SELECT table_name AS name FROM information_schema.tables WHERE table_schema = ${SCHEMA} AND table_type = 'BASE TABLE'`;
    const holding: string[] = [];
    for (const { name } of tables) {
      const [{ n }] = await prisma.$queryRawUnsafe<Array<{ n: bigint }>>(
        `SELECT count(*) AS n FROM "${SCHEMA}"."${name}" t WHERE strpos(t::text, $1) > 0 OR (SELECT bool_and(strpos(t::text, m) > 0) FROM unnest($2::text[]) m)`,
        TEXT, marks,
      );
      if (n > 0n) holding.push(name);
    }
    expect(holding).toEqual(["SocialEvent"]);
  });

  // Mutant: read the text from anywhere but the alert, or export a vote whose message is already gone.
  it("reads the message from the alert at the run, and leaves out a vote whose message is gone", async () => {
    await vote();
    const emptied = await vote("another made up message");
    await prisma.socialEvent.update({ where: { id: emptied }, data: { previewCipher: "" } });
    const result = await exportSet();
    expect(result).toMatchObject({ status: "exported", exportedCount: 1, excludedCount: 1 });
    expect(JSON.parse(readFileSync(result.artifactUri!, "utf8"))).toMatchObject({ text: TEXT, label: "concerning" });
  });

  // Mutants: 30 or 90 for 29 days; `lt` for `lte`; leave the manifest, the vote rows or the path behind.
  it("deletes a set's files, votes and path 29 days after the run, and not before", async () => {
    await vote();
    const { runId, artifactUri } = await exportSet();
    const nothing = { samples: 0, sets: 0, strayFiles: 0, notDeleted: 0 };
    expect(await expireTrainingSets(after(RUN, 29 * DAY - 1))).toEqual(nothing);
    expect(existsSync(artifactUri!)).toBe(true);
    expect(await prisma.trainingFeedbackSample.count()).toBe(1);

    const due = after(RUN, 29 * DAY);
    expect(await expireTrainingSets(due)).toEqual({ ...nothing, samples: 1, sets: 1 });
    expect(existsSync(artifactUri!)).toBe(false);
    expect(existsSync(manifestOf(artifactUri!))).toBe(false);
    expect(await prisma.trainingFeedbackSample.count()).toBe(0);
    expect(await runRow(runId)).toMatchObject({ status: "exported", artifactUri: null, artifactDeletedAt: due });

    // A repeat does nothing, and the month is not exported a second time.
    expect(await expireTrainingSets(after(due, HOUR))).toEqual(nothing);
    expect((await exportSet("2026-11", after(due, HOUR))).status).toBe("already_exported");
  });

  // Mutant: delete every vote row, or every run, once one set is due.
  it("leaves a newer set and the votes that still wait", async () => {
    await vote();
    const old = await exportSet();
    await vote("second made up message");
    const newer = await exportSet("2026-12", after(RUN, 28 * DAY));
    await vote("third made up message");
    await expireTrainingSets(after(RUN, 30 * DAY));
    expect(existsSync(old.artifactUri!)).toBe(false);
    expect(existsSync(newer.artifactUri!)).toBe(true);
    const left = await prisma.trainingFeedbackSample.findMany({ select: { exportedBatchId: true } });
    expect(left.map((row) => row.exportedBatchId).sort()).toEqual([newer.runId, null].sort());
    expect((await runRow(newer.runId)).artifactDeletedAt).toBeNull();
  });

  // Mutants: mark a set as deleted because its file isn't found on this server; keep the votes until the file is gone.
  it.each([
    ["a bucket", "s3://bucket/input/feedback.jsonl"],
    ["a folder beside the output folder", null],
  ])("never calls a set deleted when it lies in %s, and says so in the log", async (_where, uri) => {
    await vote();
    const { runId } = await exportSet();
    const artifactUri = uri ?? `${dir}-other/feedback.jsonl`;
    await prisma.trainingBatchRun.update({ where: { id: runId }, data: { artifactUri } });
    await runTrainingDataExpiry(after(RUN, 29 * DAY));
    expect(await runRow(runId)).toMatchObject({ artifactUri, artifactDeletedAt: null });
    expect(await prisma.trainingFeedbackSample.count()).toBe(0);
    expect(console.error).toHaveBeenCalledTimes(1);
    const line = String(vi.mocked(console.error).mock.calls[0][0]);
    expect(JSON.parse(line)).toMatchObject({ event: "training_data_expiry_failed", reason: "set_not_deleted", notDeleted: 1 });
    expect(line).not.toContain("feedback.jsonl");
  });

  // Mutant: treat a server without the output folder as proof that the file is gone.
  it("keeps the path when this server has no output folder", async () => {
    await vote();
    const { runId, artifactUri } = await exportSet();
    expect((await expireTrainingSets(after(RUN, 29 * DAY), `${dir}-missing`)).notDeleted).toBe(1);
    expect((await runRow(runId)).artifactUri).toBe(artifactUri);
    expect(existsSync(artifactUri!)).toBe(true);
  });

  // Mutant: only delete files that a database row names, or delete other files in the folder.
  it("deletes files left by a run that was killed, and nothing else in the folder", async () => {
    const month = join(dir, "2026-11");
    mkdirSync(month);
    const put = (name: string, at: Date) => {
      writeFileSync(join(month, name), "x");
      utimesSync(join(month, name), at, at);
    };
    put("feedback-batch-a1.jsonl", RUN);
    put("feedback-batch-a1.manifest.json.tmp", RUN);
    put("feedback-batch-b2.jsonl", after(RUN, DAY));
    put("notes.txt", RUN);
    expect((await expireTrainingSets(after(RUN, 29 * DAY))).strayFiles).toBe(2);
    expect(["feedback-batch-a1.jsonl", "feedback-batch-a1.manifest.json.tmp", "feedback-batch-b2.jsonl", "notes.txt"]
      .map((name) => existsSync(join(month, name)))).toEqual([false, false, true, true]);
  });

  // Mutant: look at TRAINING_BATCH_ENABLED before deleting.
  it("deletes sets also while the export is switched off", async () => {
    await vote();
    const { artifactUri } = await exportSet();
    vi.stubEnv("TRAINING_BATCH_ENABLED", "false");
    await runTrainingDataExpiry(after(RUN, 29 * DAY));
    expect(existsSync(artifactUri!)).toBe(false);
    expect(JSON.parse(String(vi.mocked(console.log).mock.calls.at(-1)![0]))).toEqual({
      event: "training_data_expiry_completed", samples: 1, sets: 1, strayFiles: 0, notDeleted: 0,
    });
  });
});
