import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import type { S3Client } from "@aws-sdk/client-s3";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #1373, ADR-0050 on a real Postgres and a real folder, with a moved clock: no raw message waits for training, a
 * training set is gone within 30 days, and a family that withdraws is taken out of it. The bucket is a stand-in. Runs on the loopback, trust-only osra_test_* database CI provides, in its own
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
const { cleanTrainingSets } = await import("../src/lib/trainingRetention.js");
const { createBucketBatchArtifactWriter, createFileBatchArtifactWriter } = await import("../src/lib/trainingSetStore.js");
const { purgeTrainingFeedbackForParent } = await import("../src/lib/trainingFeedback.js");
const { eraseChildData } = await import("../src/lib/usageModel.js");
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
const nothing = { samples: 0, sets: 0, records: 0, strayFiles: 0, waiting: 0, failed: 0 };
const textsIn = (raw: string) => raw.trim().split("\n").map((line) => (JSON.parse(line) as { text: string }).text).sort();
const manifestOf = (uri: string) => uri.replace(/\.jsonl$/, ".manifest.json");
const runRow = (id: string) => prisma.trainingBatchRun.findUniqueOrThrow({ where: { id } });

/** S3 as far as a set needs it: versions, one key per page, and the two ways a delete can disappoint. */
function fakeBucket(options: { versioned: boolean; ignoreDeletes?: boolean; failPut?: RegExp }) {
  type Item = { Key: string; VersionId: string; Body: string | null; LastModified: Date };
  let items: Item[] = []; // newest last
  let next = 0;
  const add = (Key: string, Body: string | null, LastModified = RUN) => {
    if (!options.versioned) items = items.filter((item) => item.Key !== Key);
    items.push({ Key, Body, LastModified, VersionId: options.versioned ? `v${next++}` : "null" });
  };
  const send = async (command: { constructor: { name: string }; input: Record<string, string> }) => {
    const { Key, Body, VersionId, Prefix, KeyMarker, VersionIdMarker } = command.input;
    switch (command.constructor.name) {
      case "PutObjectCommand":
        if (options.failPut?.test(Key)) throw new Error("put");
        return add(Key, Body);
      case "GetObjectCommand": {
        const found = items.filter((item) => item.Key === Key).at(-1);
        if (!found?.Body) throw new Error("NoSuchKey");
        return { Body: { transformToString: async () => found.Body } };
      }
      case "DeleteObjectCommand":
        if (options.ignoreDeletes) return {};
        if (VersionId) items = items.filter((item) => !(item.Key === Key && item.VersionId === VersionId));
        else if (options.versioned) add(Key, null);
        else items = items.filter((item) => item.Key !== Key);
        return {};
      case "ListObjectVersionsCommand": {
        const all = items.filter((item) => item.Key.startsWith(Prefix));
        const at = KeyMarker ? all.findIndex((item) => item.Key === KeyMarker && item.VersionId === VersionIdMarker) + 1 : 0;
        const item = all[at];
        if (!item) return { IsTruncated: false };
        const entry = { ...item, IsLatest: items.filter((other) => other.Key === item.Key).at(-1) === item };
        return {
          [item.Body === null ? "DeleteMarkers" : "Versions"]: [entry],
          IsTruncated: at + 1 < all.length, NextKeyMarker: item.Key, NextVersionIdMarker: item.VersionId,
        };
      }
      default: throw new Error(`unexpected ${command.constructor.name}`);
    }
  };
  return {
    client: { send } as unknown as Pick<S3Client, "send">,
    keys: () => items.map((item) => item.Key),
    everything: () => items.map((item) => item.Body).join("\n"),
    leave: (key: string, at: Date) => add(key, "x", at),
  };
}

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
    await cleanTrainingSets(after(RUN, 24 * HOUR));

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
        expect(await cleanTrainingSets(after(RUN, 29 * DAY - 1))).toEqual(nothing);
    expect(existsSync(artifactUri!)).toBe(true);
    expect(await prisma.trainingFeedbackSample.count()).toBe(1);

    const due = after(RUN, 29 * DAY);
    expect(await cleanTrainingSets(due)).toEqual({ ...nothing, samples: 1, sets: 1 });
    expect(existsSync(artifactUri!)).toBe(false);
    expect(existsSync(manifestOf(artifactUri!))).toBe(false);
    expect(await prisma.trainingFeedbackSample.count()).toBe(0);
    expect(await runRow(runId)).toMatchObject({ status: "exported", artifactUri: null, artifactDeletedAt: due });

    // A repeat does nothing, and the month is not exported a second time.
    expect(await cleanTrainingSets(after(due, HOUR))).toEqual(nothing);
    expect((await exportSet("2026-11", after(due, HOUR))).status).toBe("already_exported");
  });

  // Mutant: delete every vote row, or every run, once one set is due.
  it("leaves a newer set and the votes that still wait", async () => {
    await vote();
    const old = await exportSet();
    await vote("second made up message");
    const newer = await exportSet("2026-12", after(RUN, 28 * DAY));
    await vote("third made up message");
    await cleanTrainingSets(after(RUN, 30 * DAY));
    expect(existsSync(old.artifactUri!)).toBe(false);
    expect(existsSync(newer.artifactUri!)).toBe(true);
    const left = await prisma.trainingFeedbackSample.findMany({ select: { exportedBatchId: true } });
    expect(left.map((row) => row.exportedBatchId).sort()).toEqual([newer.runId, null].sort());
    expect((await runRow(newer.runId)).artifactDeletedAt).toBeNull();
  });

  // Mutants: mark a set as deleted because its file isn't found on this server; keep the votes until the file is gone;
  // write "completed" while a set still waits, which would keep the alarm quiet.
  it.each([
    ["a bucket", "s3://bucket/input/feedback/2026-11/feedback-batch-x.jsonl"],
    ["a folder beside the output folder", null],
  ])("never calls a set deleted when it lies in %s, and says that it waits", async (_where, uri) => {
    await vote();
    const { runId } = await exportSet();
    const artifactUri = uri ?? `${dir}-other/2026-11/feedback-batch-x.jsonl`;
    await prisma.trainingBatchRun.update({ where: { id: runId }, data: { artifactUri } });
    expect(await runTrainingDataExpiry(after(RUN, 29 * DAY))).toBe(false);
    expect(await runRow(runId)).toMatchObject({ artifactUri, artifactDeletedAt: null });
    expect(await prisma.trainingFeedbackSample.count()).toBe(0);
    const line = String(vi.mocked(console.log).mock.calls.at(-1)![0]);
    expect(JSON.parse(line)).toMatchObject({ event: "training_data_expiry_waiting", waiting: 1, sets: 0 });
    expect(line).not.toContain("feedback-batch");
  });

  // Mutant: treat a server without the output folder as proof that the file is gone.
  it.each([["no store", () => null], ["a missing folder", () => createFileBatchArtifactWriter(`${dir}-missing`)]])(
    "keeps the path on a server with %s", async (_what, store) => {
      await vote();
      const { runId, artifactUri } = await exportSet();
      expect((await cleanTrainingSets(after(RUN, 29 * DAY), store())).waiting).toBe(1);
      expect((await runRow(runId)).artifactUri).toBe(artifactUri);
      expect(existsSync(artifactUri!)).toBe(true);
    });

  // Mutants: only delete files that a row names; delete one that may still be written; delete other files in the folder.
  it("deletes files that belong to no stored set, and nothing else in the folder", async () => {
    await vote();
    const { artifactUri } = await exportSet();
    const month = join(dir, "2026-11");
    const put = (name: string, at: Date) => {
      writeFileSync(join(month, name), "x");
      utimesSync(join(month, name), at, at);
    };
    utimesSync(artifactUri!, RUN, RUN);
    utimesSync(manifestOf(artifactUri!), RUN, RUN);
    put("feedback-batch-a1.jsonl", RUN);
    put("feedback-batch-a1.manifest.json.tmp", RUN);
    put("feedback-batch-b2.jsonl", after(RUN, 1));
    put("notes.txt", RUN);
    expect(await cleanTrainingSets(after(RUN, 2 * HOUR))).toEqual({ ...nothing, strayFiles: 2 });
    expect(["feedback-batch-a1.jsonl", "feedback-batch-a1.manifest.json.tmp", "feedback-batch-b2.jsonl", "notes.txt"]
      .map((name) => existsSync(join(month, name)))).toEqual([false, false, true, true]);
    expect(existsSync(artifactUri!)).toBe(true);
  });

  // Mutants: compare with the first count and not the current one; leave the checksum, the count or the manifest as they were.
  it("takes a withdrawn vote's message out of an exported set, and keeps the rest", async () => {
    await vote("first message");
    const gone = await vote("message to take out");
    await vote("third message");
    const { runId, artifactUri, artifactSha256 } = await exportSet();
    expect(await cleanTrainingSets(after(RUN, HOUR))).toEqual(nothing);

    await prisma.trainingFeedbackSample.deleteMany({ where: { socialEventId: gone } });
    expect(await cleanTrainingSets(after(RUN, HOUR))).toEqual({ ...nothing, records: 1 });
    const raw = readFileSync(artifactUri!, "utf8");
    expect(textsIn(raw)).toEqual(["first message", "third message"]);
    const row = await runRow(runId);
    expect(row).toMatchObject({ exportedCount: 2, eligibleCount: 3, artifactUri, artifactDeletedAt: null });
    expect(row.artifactSha256).toBe(createHash("sha256").update(raw).digest("hex"));
    expect(row.artifactSha256).not.toBe(artifactSha256);
    expect(JSON.parse(readFileSync(manifestOf(artifactUri!), "utf8"))).toMatchObject({
      exportedCount: 2, artifactSha256: row.artifactSha256,
    });
    const again = createFileBatchArtifactWriter(dir);
    const read = vi.spyOn(again, "read");
    expect(await cleanTrainingSets(after(RUN, 2 * HOUR), again)).toEqual(nothing);
    expect(read).not.toHaveBeenCalled();
    // The clock of the 29 days is not restarted.
    expect((await cleanTrainingSets(after(RUN, 29 * DAY))).sets).toBe(1);
    expect(existsSync(artifactUri!)).toBe(false);
  });

  // Mutant: clean only on a withdrawn vote and forget one of the other ways out.
  it.each<[string, () => Promise<unknown>]>([
    ["the parent withdraws the consent", () => purgeTrainingFeedbackForParent(parentId)],
    ["the parent withdraws the consent for the child", () => prisma.consentRecord.updateMany({ data: { revokedAt: RUN } })],
    ["the consent for the child has run out", () => prisma.consentRecord.updateMany({ data: { expiresAt: RUN } })],
    ["the child is deleted", () => eraseChildData(childId, 60)],
    ["the alert is past its time", () => prisma.socialEvent.deleteMany()],
  ])("deletes the whole set when %s and nobody else is in it", async (_way, leave) => {
    await vote();
    await vote("second made up message");
    const { runId, artifactUri } = await exportSet();
    await leave();
    expect(await cleanTrainingSets(after(RUN, HOUR))).toMatchObject({ sets: 1, waiting: 0, failed: 0 });
    expect(existsSync(artifactUri!)).toBe(false);
    expect(existsSync(manifestOf(artifactUri!))).toBe(false);
    expect(await runRow(runId)).toMatchObject({ artifactUri: null, artifactDeletedAt: after(RUN, HOUR) });
  });

  // Mutant: drop the row lock. The slow server then writes the message back that the fast one took out.
  it("keeps a message out when two servers clean the same set at once", async () => {
    const a = await vote("first to go");
    const b = await vote("second to go");
    await vote("stays");
    const { artifactUri, runId } = await exportSet();
    const store = createFileBatchArtifactWriter(dir);
    let reached!: () => void;
    let release!: () => void;
    const reading = new Promise<void>((done) => { reached = done; });
    const gate = new Promise<void>((done) => { release = done; });
    const slow = { ...store, read: async (uri: string) => { const raw = await store.read(uri); reached(); await gate; return raw; } };
    await prisma.trainingFeedbackSample.deleteMany({ where: { socialEventId: a } });
    const first = cleanTrainingSets(after(RUN, HOUR), slow);
    await reading;
    await prisma.trainingFeedbackSample.deleteMany({ where: { socialEventId: b } });
    const second = cleanTrainingSets(after(RUN, HOUR), store);
    await new Promise((done) => setTimeout(done, 300));
    release();
    await Promise.all([first, second]);
    expect(textsIn(readFileSync(artifactUri!, "utf8"))).toEqual(["stays"]);
    expect((await runRow(runId)).exportedCount).toBe(1);
  });

  // Mutants: record a set as done when its files could not be cleaned; stop at the first set that fails.
  it("reports a set it can't clean, tries again, and still cleans the others", async () => {
    await vote();
    const broken = await exportSet();
    await vote("second made up message");
    const fine = await exportSet("2026-12", after(RUN, HOUR));
    const store = createFileBatchArtifactWriter(dir);
    const failing = {
      ...store,
      cleanup: async (uri: string) => {
        if (uri === broken.artifactUri) throw new Error("disk");
        await store.cleanup(uri);
      },
    };
    const due = after(RUN, 30 * DAY);
    expect(await cleanTrainingSets(due, failing)).toMatchObject({ sets: 1, failed: 1 });
    expect(existsSync(fine.artifactUri!)).toBe(false);
    expect((await runRow(broken.runId)).artifactDeletedAt).toBeNull();
    expect(await cleanTrainingSets(due, store)).toMatchObject({ sets: 1, failed: 0 });
    expect(existsSync(broken.artifactUri!)).toBe(false);
  });

  // Mutant: rewrite a set that was damaged or changed outside, which would hide it.
  it("fails loudly, without the text, when a set doesn't match its votes", async () => {
    await vote("first message");
    const gone = await vote("second message");
    const { artifactUri } = await exportSet();
    writeFileSync(artifactUri!, "");
    await prisma.trainingFeedbackSample.deleteMany({ where: { socialEventId: gone } });
    expect(await runTrainingDataExpiry(after(RUN, HOUR))).toBe(false);
    expect(JSON.parse(String(vi.mocked(console.error).mock.calls[0][0]))).toEqual({
      event: "training_data_expiry_failed", reason: "set_failed", ...nothing, failed: 1,
    });
  });

  // Mutants: a plain delete in a bucket that keeps versions; replace without removing the old version; skip a page.
  it("exports to the bucket without a local copy, and leaves no old version behind", async () => {
    const bucket = fakeBucket({ versioned: true });
    const store = createBucketBatchArtifactWriter("training", bucket.client);
    await vote("stays");
    const gone = await vote("message to take out");
    const { runId, artifactUri } = await runMonthlyTrainingBatch({ monthKey: "2026-11", now: RUN, minVotes: 1, writer: store });
    expect(artifactUri).toBe(`s3://training/input/feedback/2026-11/feedback-batch-${runId}.jsonl`);
    expect(existsSync(join(dir, "2026-11"))).toBe(false);
    expect(bucket.keys()).toHaveLength(2);

    await prisma.trainingFeedbackSample.deleteMany({ where: { socialEventId: gone } });
    expect(await cleanTrainingSets(after(RUN, HOUR), store)).toEqual({ ...nothing, records: 1 });
    expect(bucket.keys()).toHaveLength(2);
    expect(bucket.everything()).toContain("stays");
    expect(bucket.everything()).not.toContain("message to take out");

    expect(await cleanTrainingSets(after(RUN, 29 * DAY), store)).toEqual({ ...nothing, samples: 1, sets: 1 });
    expect(bucket.keys()).toEqual([]);
    expect(await runRow(runId)).toMatchObject({ artifactUri: null, artifactDeletedAt: after(RUN, 29 * DAY) });
  });

  // Mutant: trust the answer of the delete call.
  it("doesn't record a set as deleted when the bucket still has it", async () => {
    const bucket = fakeBucket({ versioned: false, ignoreDeletes: true });
    const store = createBucketBatchArtifactWriter("training", bucket.client);
    await vote();
    const { runId, artifactUri } = await runMonthlyTrainingBatch({ monthKey: "2026-11", now: RUN, minVotes: 1, writer: store });
    expect(await cleanTrainingSets(after(RUN, 29 * DAY), store)).toMatchObject({ sets: 0, failed: 1 });
    expect(await runRow(runId)).toMatchObject({ artifactUri, artifactDeletedAt: null });
  });

  // Mutant: leave the first file behind when the second can't be written.
  it("leaves nothing in the bucket when an export breaks off, and finds what a killed export left", async () => {
    const bucket = fakeBucket({ versioned: false, failPut: /manifest/ });
    const store = createBucketBatchArtifactWriter("training", bucket.client);
    await vote();
    await expect(runMonthlyTrainingBatch({ monthKey: "2026-11", now: RUN, minVotes: 1, writer: store })).rejects.toThrow("put");
    expect(bucket.keys()).toEqual([]);
    bucket.leave("input/feedback/2026-11/feedback-batch-killed.jsonl", RUN);
    bucket.leave("input/feedback/2026-11/feedback-batch-killed2.jsonl", RUN);
    bucket.leave("input/other.jsonl", RUN);
    expect(await cleanTrainingSets(after(RUN, 2 * HOUR), store)).toEqual({ ...nothing, strayFiles: 2 });
    expect(bucket.keys()).toEqual(["input/other.jsonl"]);
  });

  // Mutant: look at TRAINING_BATCH_ENABLED before deleting.
  it("deletes sets also while the export is switched off", async () => {
    await vote();
    const { artifactUri } = await exportSet();
    vi.stubEnv("TRAINING_BATCH_ENABLED", "false");
    await runTrainingDataExpiry(after(RUN, 29 * DAY));
    expect(existsSync(artifactUri!)).toBe(false);
    expect(JSON.parse(String(vi.mocked(console.log).mock.calls.at(-1)![0]))).toEqual({
      event: "training_data_expiry_completed", ...nothing, samples: 1, sets: 1,
    });
  });
});
