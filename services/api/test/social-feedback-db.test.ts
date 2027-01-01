import { execFile } from "node:child_process";
import { cp, mkdir, mkdtemp, readdir, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import { PrismaClient } from "@prisma/client";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { approval2Row } from "./approval2-row.js";

const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_FEEDBACK_DATABASE_URL;
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) || target.pathname !== "/osra_feedback_1065")) {
  throw new Error("The social feedback database test requires only loopback database osra_feedback_1065");
}
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_FEEDBACK_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
let db: PrismaClient;
let migrated = false;
let legacyRoot: string | undefined;

async function migrateDeploy(schema?: string) {
  const throughCmd = process.platform === "win32";
  const args = ["exec", "prisma", "migrate", "deploy", ...(schema ? ["--schema", schema] : [])];
  return execFileAsync(
    throughCmd ? process.env.ComSpec ?? "cmd.exe" : pnpm,
    throughCmd ? ["/d", "/s", "/c", pnpm, ...args] : args,
    { cwd: apiRoot, env: { ...process.env, DATABASE_URL: databaseUrl }, maxBuffer: 4 * 1024 * 1024 },
  );
}

async function createFamilyEvent() {
  const family = await db.family.create({ data: { name: "Feedback DB Test", region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "device" } });
  const parent = await db.parent.create({
    data: { familyId: family.id, email: `feedback-${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "DB Parent" },
  });
  const child = await db.child.create({ data: { familyId: family.id, displayName: "DB Child", birthYear: 2015 } });
  const event = await db.socialEvent.create({
    data: { childId: child.id, app: "whatsapp", severity: "warning", modelVersion: "checkpoint-test", lang: "en", path: "own" },
  });
  return { family, parent, child, event };
}

/** A yes to AI model learning for the account, without which no vote is counted (#1373). */
function approvalOf(parentId: string) {
  const { id: _id, ...approval } = approval2Row;
  return { ...approval, parentId, checkboxWording: "test", buttonWording: "test", locale: "en", retentionPolicy: "test", surface: "settings" };
}

async function removeFamilyEvent(ids: { family: string; parent: string; child: string }) {
  await db.child.deleteMany({ where: { id: ids.child } });
  await db.parent.deleteMany({ where: { id: ids.parent } });
  await db.family.deleteMany({ where: { id: ids.family } });
}

describeDatabase("social feedback database migration and cascade (#1065)", () => {
  beforeAll(async () => {
    // The counts read through the app's own client, which takes its address when it is first imported.
    process.env.DATABASE_URL = databaseUrl;
    db = new PrismaClient({ datasources: { db: { url: databaseUrl } } });
    await db.$executeRawUnsafe("DROP SCHEMA public CASCADE");
    await db.$executeRawUnsafe("CREATE SCHEMA public");
    legacyRoot = await mkdtemp(path.join(tmpdir(), "osra-feedback-0042-"));
    await cp(path.join(apiRoot, "prisma", "schema.prisma"), path.join(legacyRoot, "schema.prisma"));
    await mkdir(path.join(legacyRoot, "migrations"));
    const migrations = path.join(apiRoot, "prisma", "migrations");
    for (const entry of await readdir(migrations, { withFileTypes: true })) {
      if (entry.isDirectory() && entry.name < "0043") {
        await cp(path.join(migrations, entry.name), path.join(legacyRoot, "migrations", entry.name), { recursive: true });
      }
    }
    await migrateDeploy(path.join(legacyRoot, "schema.prisma"));
  }, 120_000);

  afterAll(async () => {
    if (db) {
      if (migrated) {
        await db.child.deleteMany();
        await db.parent.deleteMany();
        await db.family.deleteMany();
      }
      await db.$disconnect();
    }
    if (legacyRoot) await rm(legacyRoot, { recursive: true, force: true });
  });

  it("upgrades a real 0042 schema by deleting only orphaned events and preserving valid events", async () => {
    await db.$executeRawUnsafe('INSERT INTO "Family" ("id", "name", "region") VALUES (\'legacy-family\', \'Legacy\', \'EU\')');
    await db.$executeRawUnsafe('INSERT INTO "Parent" ("id", "familyId", "email", "passwordHash", "displayName") VALUES (\'legacy-parent\', \'legacy-family\', \'legacy-parent@example.invalid\', \'not-a-login\', \'Parent\')');
    await db.$executeRawUnsafe('INSERT INTO "Child" ("id", "familyId", "displayName", "birthYear") VALUES (\'legacy-child\', \'legacy-family\', \'Child\', 2015)');
    await db.$executeRawUnsafe('INSERT INTO "Child" ("id", "familyId", "displayName", "birthYear") VALUES (\'legacy-paused-child\', \'legacy-family\', \'Paused Child\', 2014)');
    await db.$executeRawUnsafe('INSERT INTO "ConsentRecord" ("id", "childId", "parentId", "method", "jurisdiction", "revokedAt") VALUES (\'legacy-revoked-consent\', \'legacy-paused-child\', \'legacy-parent\', \'sms_plus\', \'US\', CURRENT_TIMESTAMP)');
    await db.$executeRawUnsafe('INSERT INTO "SocialEvent" ("id", "childId", "app") VALUES (\'legacy-valid\', \'legacy-child\', \'whatsapp\')');
    await db.$executeRawUnsafe('INSERT INTO "SocialEvent" ("id", "childId", "app") VALUES (\'legacy-paused\', \'legacy-paused-child\', \'whatsapp\')');
    await db.$executeRawUnsafe('INSERT INTO "SocialEvent" ("id", "childId", "app", "previewCipher") VALUES (\'legacy-orphan\', \'missing-child\', \'whatsapp\', \'secret-message-evidence\')');

    const migrationOutput = await migrateDeploy();
    migrated = true;

    expect(await db.socialEvent.findUnique({ where: { id: "legacy-orphan" } })).toBeNull();
    expect(await db.socialEvent.findUnique({ where: { id: "legacy-valid" } })).toMatchObject({ direction: null });
    expect(await db.socialEvent.findUnique({ where: { id: "legacy-paused" } })).not.toBeNull();
    const remainingOrphans = await db.$queryRawUnsafe<Array<{ count: number }>>(
      'SELECT count(*)::int AS count FROM "SocialEvent" AS event WHERE NOT EXISTS (SELECT 1 FROM "Child" AS child WHERE child."id" = event."childId")',
    );
    expect(remainingOrphans).toEqual([{ count: 0 }]);
    // Prisma's migrate CLI suppresses PostgreSQL NOTICEs, so the real privacy check is the row count
    // above plus the static NOTICE assertion in social-feedback.test.ts. No deploy output may leak data.
    const output = migrationOutput.stdout + migrationOutput.stderr;
    for (const privateValue of ["legacy-orphan", "missing-child", "secret-message-evidence", "whatsapp"]) {
      expect(output).not.toContain(privateValue);
    }
    const orphanTables = await db.$queryRawUnsafe<Array<{ tableName: string }>>(
      "SELECT table_name AS \"tableName\" FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'SocialEventOrphan'",
    );
    expect(orphanTables).toEqual([]);
  }, 120_000);

  it("stores only supported flagged line directions on PostgreSQL (#1708)", async () => {
    // Mutants: omit the column or CHECK, introduce a direction default, or reject null.
    const { family, parent, child, event } = await createFamilyEvent();
    try {
      expect(event.direction).toBeNull();
      for (const direction of ["inbound", "outbound", null]) {
        const updated = await db.socialEvent.update({ where: { id: event.id }, data: { direction } });
        expect(updated.direction).toBe(direction);
      }
      await expect(db.socialEvent.update({
        where: { id: event.id }, data: { direction: "unknown" },
      })).rejects.toThrow(/SocialEvent_direction_check/);
      expect(await db.socialEvent.findUnique({ where: { id: event.id } })).toMatchObject({ direction: null });
    } finally {
      await removeFamilyEvent({ family: family.id, parent: parent.id, child: child.id });
    }
  });

  it("applies different concurrent first verdicts atomically and keeps identical replay a no-op", async () => {
    const { writeSocialEventFeedback } = await import("../src/lib/socialFeedback.js");
    const { family, parent, child, event } = await createFamilyEvent();
    const input = {
      socialEventId: event.id,
      parentId: parent.id,
      modelVersion: "checkpoint-test",
      topCategory: "self_harm",
    };

    await Promise.all([
      writeSocialEventFeedback({ ...input, verdict: "concerning" }, db),
      writeSocialEventFeedback({ ...input, verdict: "not_concerning" }, db),
    ]);

    const where = { socialEventId_parentId: { socialEventId: event.id, parentId: parent.id } };
    const written = await db.socialEventFeedback.findUniqueOrThrow({ where });
    expect(["concerning", "not_concerning"]).toContain(written.verdict);
    expect(written.changeCount).toBe(1);
    expect(written).toMatchObject({ lang: null, topScore: null, cutoff: null, path: null, severity: null });
    const replayed = await writeSocialEventFeedback({ ...input, verdict: written.verdict }, db);
    expect(replayed.changeCount).toBe(1);
    expect(replayed.lastChangedAt).toEqual(written.lastChangedAt);
    await removeFamilyEvent({ family: family.id, parent: parent.id, child: child.id });
  });

  // Mutants: leave one column out, clear `topCategory` too, set `lastChangedAt`, or delete the votes instead.
  it("clears the five old values from stored votes and changes nothing else (#2301)", async () => {
    const { aggregateSocialEventFeedback, writeSocialEventFeedback } = await import("../src/lib/socialFeedback.js");
    const clear = await readFile(
      path.join(apiRoot, "prisma", "migrations", "0101_clear_old_vote_values", "migration.sql"), "utf8",
    );
    const cleared = { lang: null, topScore: null, cutoff: null, path: null, severity: null };
    const read = () => db.socialEventFeedback.findMany({ orderBy: { id: "asc" } });

    expect(await read()).toEqual([]);
    expect(await db.$executeRawUnsafe(clear)).toBe(0);

    const { family, parent, child, event } = await createFamilyEvent();
    try {
      await db.consentRecord.create({
        data: { childId: child.id, parentId: parent.id, method: "sms_plus", jurisdiction: "OTHER" },
      });
      await db.approval2ConsentEvent.create({ data: approvalOf(parent.id) });
      const longAgo = new Date("2026-11-20T10:00:00.000Z");
      const kept = {
        verdict: "concerning", topCategory: "self_harm", modelVersion: "checkpoint-test",
        firstVotedAt: longAgo, lastChangedAt: longAgo, changeCount: 2,
      };
      const full = { lang: "ar", topScore: 0.91, cutoff: 0.5, path: "own", severity: "critical" };
      const partly = Object.entries(full).map(([name, value]) => ({ [name]: value }));
      for (const old of [full, ...partly]) {
        const other = await db.socialEvent.create({ data: { childId: child.id, app: "whatsapp" } });
        await db.socialEventFeedback.create({
          data: { socialEventId: other.id, parentId: parent.id, ...kept, ...old },
        });
      }
      const vote = { socialEventId: event.id, parentId: parent.id, topCategory: "self_harm", modelVersion: "checkpoint-test" };
      await writeSocialEventFeedback({ ...vote, verdict: "not_concerning" }, db);

      const before = await read();
      const counts = await aggregateSocialEventFeedback();
      expect(counts).toEqual([
        // Monday of the week of 20 November. The vote of this week stands alone and is left out.
        { week: "2026-11-16", topCategory: "self_harm", modelVersion: "checkpoint-test", concerning: 6, notConcerning: 0, total: 6 },
      ]);

      expect(await db.$executeRawUnsafe(clear)).toBe(6);
      expect(await read()).toEqual(before.map((row) => ({ ...row, ...cleared })));
      expect(await aggregateSocialEventFeedback()).toEqual(counts);
      expect(await db.$executeRawUnsafe(clear)).toBe(0);

      const changed = await writeSocialEventFeedback({ ...vote, verdict: "concerning" }, db);
      expect(changed).toMatchObject({ verdict: "concerning", ...cleared });

      await db.consentRecord.deleteMany({ where: { childId: child.id } });
      await db.parent.delete({ where: { id: parent.id } });
      expect(await read()).toEqual([]);
    } finally {
      await db.consentRecord.deleteMany({ where: { childId: child.id } });
      await removeFamilyEvent({ family: family.id, parent: parent.id, child: child.id });
    }
  });

  it("deletes a persisted vote when its social event is deleted", async () => {
    const { family, parent, child, event } = await createFamilyEvent();
    const vote = await db.socialEventFeedback.create({
      data: { socialEventId: event.id, parentId: parent.id, verdict: "concerning" },
    });
    expect(await db.socialEventFeedback.findUnique({ where: { id: vote.id } })).not.toBeNull();

    await db.socialEvent.delete({ where: { id: event.id } });

    expect(await db.socialEventFeedback.findUnique({ where: { id: vote.id } })).toBeNull();
    await removeFamilyEvent({ family: family.id, parent: parent.id, child: child.id });
  });

  it("deletes a child's social events and their votes when the child is deleted", async () => {
    const { family, parent, child, event } = await createFamilyEvent();
    const vote = await db.socialEventFeedback.create({
      data: { socialEventId: event.id, parentId: parent.id, verdict: "concerning" },
    });

    await db.child.delete({ where: { id: child.id } });

    expect(await db.socialEvent.findUnique({ where: { id: event.id } })).toBeNull();
    expect(await db.socialEventFeedback.findUnique({ where: { id: vote.id } })).toBeNull();
    await removeFamilyEvent({ family: family.id, parent: parent.id, child: child.id });
  });

  // Mutants in the query: leave out the parent, join the voter wrongly, or drop the approval check.
  it("counts votes only for the parent with the separate approval for AI model learning (#1373)", async () => {
    const { aggregateSocialEventFeedback, writeSocialEventFeedback } = await import("../src/lib/socialFeedback.js");
    const { family, parent, child, event } = await createFamilyEvent();
    const other = await db.parent.create({
      data: { familyId: family.id, email: `feedback-${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Other Parent" },
    });
    try {
      await db.consentRecord.create({ data: { childId: child.id, parentId: parent.id, method: "sms_plus", jurisdiction: "OTHER" } });
      const labels = { topCategory: "bullying", modelVersion: "approval-test" };
      for (let i = 0; i < 5; i++) {
        const next = i === 0 ? event : await db.socialEvent.create({ data: { childId: child.id, app: "whatsapp", severity: "warning" } });
        await writeSocialEventFeedback({ ...labels, socialEventId: next.id, parentId: parent.id, verdict: "concerning" }, db);
        await writeSocialEventFeedback({ ...labels, socialEventId: next.id, parentId: other.id, verdict: "not_concerning" }, db);
      }
      const mine = async () => (await aggregateSocialEventFeedback()).filter((b) => b.modelVersion === labels.modelVersion);
      expect(await mine()).toEqual([]);

      const record = approvalOf(parent.id);
      await db.approval2ConsentEvent.create({ data: record });
      expect(await mine()).toEqual([{ ...labels, week: expect.stringMatching(/^\d{4}-\d\d-\d\d$/), concerning: 5, notConcerning: 0, total: 5 }]);

      await db.approval2ConsentEvent.create({ data: { ...record, state: "withdrawn", createdAt: new Date(Date.now() + 1000) } });
      expect(await mine()).toEqual([]);
    } finally {
      await db.parent.delete({ where: { id: other.id } });
      await removeFamilyEvent({ family: family.id, parent: parent.id, child: child.id });
    }
  });

  it("serializes two parents withdrawing Not-concerning votes concurrently in one transaction and respects 7-day age and single-template scope (#1575)", async () => {
    // Mutants:
    // 1. Removing the transaction advisory lock allows two concurrent DELETEs to each read the other's uncommitted vote and leave the mute row standing.
    // 2. Omitting the 7-day lastChangedAt cutoff allows an 8-day-old vote to keep a renewed private template mute alive.
    // 3. Using sender-wide delete on private template withdrawal deletes an unrelated template mute for the same sender.
    const { applyVoteMute, withdrawFeedbackVote } = await import("../src/lib/senderMute.js");
    const { socialContactKey } = await import("../src/lib/socialAlertWindow.js");

    const family = await db.family.create({ data: { name: "Mute Undo DB Test", region: "EU" } });
    const parentA = await db.parent.create({
      data: { familyId: family.id, email: `mute-a-${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Parent A" },
    });
    const parentB = await db.parent.create({
      data: { familyId: family.id, email: `mute-b-${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Parent B" },
    });
    const child = await db.child.create({ data: { familyId: family.id, displayName: "DB Child", birthYear: 2015 } });

    try {
      // Part 1: Concurrent two-parent withdrawal on the SAME service event must never leave the business mute standing.
      const svcEvent = await db.socialEvent.create({
        data: {
          childId: child.id,
          app: "sms",
          contact: "TelcoOne",
          senderIsService: true,
          severity: "warning",
          concernTypes: ["hate_speech"],
          templateHash: "tpl-svc-db",
          modelVersion: "checkpoint-test",
          lang: "en",
          path: "own",
        },
      });
      const svcSenderKey = socialContactKey(child.id, "TelcoOne");
      await db.socialEventFeedback.createMany({
        data: [
          { socialEventId: svcEvent.id, parentId: parentA.id, verdict: "not_concerning" },
          { socialEventId: svcEvent.id, parentId: parentB.id, verdict: "not_concerning" },
        ],
      });
      await applyVoteMute(
        { familyId: family.id, childId: child.id, senderKey: svcSenderKey, kind: "business", app: "sms", templateHash: "" },
        db,
      );
      await Promise.all([
        withdrawFeedbackVote({ event: svcEvent, parentId: parentA.id }, db),
        withdrawFeedbackVote({ event: svcEvent, parentId: parentB.id }, db),
      ]);
      expect(await db.socialEventFeedback.count({ where: { socialEventId: svcEvent.id } })).toBe(0);
      expect(await db.socialSenderMute.count({ where: { childId: child.id, senderKey: svcSenderKey, app: "sms" } })).toBe(0);

      // Part 1b (Codex 8022544813): two DIFFERENT events sharing one service mute —
      // withdrawing one while another valid vote stands preserves the mute; then two concurrent
      // withdrawals from different events sharing that mute leave 0 votes and 0 mutes.
      const svcEvent2 = await db.socialEvent.create({
        data: {
          childId: child.id,
          app: "sms",
          contact: "TelcoOne",
          senderIsService: true,
          severity: "warning",
          concernTypes: ["cyberbullying"],
          templateHash: "tpl-svc-db-2",
          modelVersion: "checkpoint-test",
          lang: "en",
          path: "own",
        },
      });
      await db.socialEventFeedback.createMany({
        data: [
          { socialEventId: svcEvent.id, parentId: parentA.id, verdict: "not_concerning" },
          { socialEventId: svcEvent2.id, parentId: parentB.id, verdict: "not_concerning" },
        ],
      });
      await applyVoteMute(
        { familyId: family.id, childId: child.id, senderKey: svcSenderKey, kind: "business", app: "sms", templateHash: "" },
        db,
      );
      // Single withdrawal while Parent B's vote on svcEvent2 still stands -> mute stays.
      await withdrawFeedbackVote({ event: svcEvent, parentId: parentA.id }, db);
      expect(await db.socialSenderMute.count({ where: { childId: child.id, senderKey: svcSenderKey, app: "sms" } })).toBe(1);
      // Re-add Parent A on svcEvent, then withdraw both parents CONCURRENTLY across the two distinct events -> 0 votes, 0 mutes.
      await db.socialEventFeedback.create({
        data: { socialEventId: svcEvent.id, parentId: parentA.id, verdict: "not_concerning" },
      });
      await Promise.all([
        withdrawFeedbackVote({ event: svcEvent, parentId: parentA.id }, db),
        withdrawFeedbackVote({ event: svcEvent2, parentId: parentB.id }, db),
      ]);
      expect(
        await db.socialEventFeedback.count({ where: { socialEventId: { in: [svcEvent.id, svcEvent2.id] } } }),
      ).toBe(0);
      expect(await db.socialSenderMute.count({ where: { childId: child.id, senderKey: svcSenderKey, app: "sms" } })).toBe(0);

      // Part 2: Another parent's "concerning" vote does NOT keep a service mute standing.
      await db.socialEventFeedback.createMany({
        data: [
          { socialEventId: svcEvent.id, parentId: parentA.id, verdict: "concerning" },
          { socialEventId: svcEvent.id, parentId: parentB.id, verdict: "not_concerning" },
        ],
      });
      await applyVoteMute(
        { familyId: family.id, childId: child.id, senderKey: svcSenderKey, kind: "business", app: "sms", templateHash: "" },
        db,
      );
      await withdrawFeedbackVote({ event: svcEvent, parentId: parentB.id }, db);
      expect(await db.socialSenderMute.count({ where: { childId: child.id, senderKey: svcSenderKey, app: "sms" } })).toBe(0);

      // Part 3: Private SMS template A renewed by Parent B while Parent A holds an 8-day-old vote on template A
      // AND a fresh vote on template B. Withdrawing Parent B removes template A's mute and keeps template B's mute.
      const now = new Date();
      const eightDaysAgo = new Date(now.getTime() - 8 * 24 * 60 * 60_000);
      const privEventA = await db.socialEvent.create({
        data: {
          childId: child.id,
          app: "sms",
          contact: "MOBILECO",
          senderIsService: false,
          severity: "warning",
          concernTypes: ["hate_speech"],
          templateHash: "tpl-priv-a",
          modelVersion: "checkpoint-test",
          lang: "en",
          path: "own",
        },
      });
      const privEventB = await db.socialEvent.create({
        data: {
          childId: child.id,
          app: "sms",
          contact: "MOBILECO",
          senderIsService: false,
          severity: "warning",
          concernTypes: ["hate_speech"],
          templateHash: "tpl-priv-b",
          modelVersion: "checkpoint-test",
          lang: "en",
          path: "own",
        },
      });
      const privSenderKey = socialContactKey(child.id, "MOBILECO");
      await db.socialEventFeedback.createMany({
        data: [
          { socialEventId: privEventA.id, parentId: parentA.id, verdict: "not_concerning", firstVotedAt: eightDaysAgo, lastChangedAt: eightDaysAgo },
          { socialEventId: privEventA.id, parentId: parentB.id, verdict: "not_concerning", firstVotedAt: now, lastChangedAt: now },
          { socialEventId: privEventB.id, parentId: parentA.id, verdict: "not_concerning", firstVotedAt: now, lastChangedAt: now },
        ],
      });
      await applyVoteMute(
        { familyId: family.id, childId: child.id, senderKey: privSenderKey, kind: "person", app: "sms", templateHash: "tpl-priv-a", now },
        db,
      );
      await applyVoteMute(
        { familyId: family.id, childId: child.id, senderKey: privSenderKey, kind: "person", app: "sms", templateHash: "tpl-priv-b", now },
        db,
      );
      await withdrawFeedbackVote({ event: privEventA, parentId: parentB.id, now }, db);
      const remainingMutes = await db.socialSenderMute.findMany({
        where: { childId: child.id, senderKey: privSenderKey, app: "sms" },
        select: { kind: true, templateHash: true },
      });
      expect(remainingMutes).toEqual([{ kind: "person", templateHash: "tpl-priv-b" }]);
    } finally {
      await db.socialSenderMute.deleteMany({ where: { childId: child.id } });
      await db.child.deleteMany({ where: { id: child.id } });
      await db.parent.deleteMany({ where: { id: { in: [parentA.id, parentB.id] } } });
      await db.family.deleteMany({ where: { id: family.id } });
    }
  });

  it("caps personal template expiry to newest remaining eligible vote across same and distinct alerts, removes at exact 7-day boundary, and serializes concurrent save and withdraw across two connections (#1575)", async () => {
    // Mutants:
    // 1. Returning early when another vote exists on the same event keeps B's day-13 expiry instead of capping to A's day-7 expiry.
    // 2. Returning early when another vote exists on a different event keeps B's day-13 expiry instead of capping to A's day-7 expiry.
    // 3. Using >= instead of > on personCutoff keeps a mute alive when the only remaining vote is exactly 7 days old.
    // 4. Using upsert or omitting expiresAt > maxSupportedExpiresAt resurrects deleted mutes or extends an earlier expiry.
    // 5. Running POST save outside the shared transaction + exact-mute advisory lock lets concurrent save + withdraw leave a mute with 0 standing votes.
    const { applyVoteMute, findActiveMute, saveFeedbackVote, withdrawFeedbackVote } = await import("../src/lib/senderMute.js");
    const { socialContactKey } = await import("../src/lib/socialAlertWindow.js");
    const { lockTrainingParent } = await import("../src/lib/trainingFeedback.js");

    const day = (n: number) => new Date(Date.UTC(2026, 11, 1 + n, 0, 0, 0));
    const family = await db.family.create({ data: { name: "Mute Expiry Cap DB Test", region: "EU" } });
    const parentA = await db.parent.create({
      data: { familyId: family.id, email: `cap-a-${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Parent A" },
    });
    const parentB = await db.parent.create({
      data: { familyId: family.id, email: `cap-b-${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Parent B" },
    });
    const parentC = await db.parent.create({
      data: { familyId: family.id, email: `cap-c-${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Parent C" },
    });
    const parentD = await db.parent.create({
      data: { familyId: family.id, email: `cap-d-${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Parent D" },
    });
    const child = await db.child.create({ data: { familyId: family.id, displayName: "DB Child", birthYear: 2015 } });
    const db2 = new PrismaClient({ datasources: { db: { url: databaseUrl } } });

    const privSenderKey = socialContactKey(child.id, "MOBILECO");
    const svcSenderKey = socialContactKey(child.id, "TelcoOne");
    const makeSmsEvent = (overrides: Record<string, unknown>) =>
      db.socialEvent.create({
        data: {
          childId: child.id,
          app: "sms",
          contact: "MOBILECO",
          senderIsService: false,
          severity: "warning",
          concernTypes: ["cyberbullying"],
          templateHash: "tpl-cap-a",
          modelVersion: "checkpoint-test",
          lang: "en",
          path: "own",
          ...overrides,
        },
      });

    try {
      const ev1 = await makeSmsEvent({ templateHash: "tpl-cap-a" });
      const ev2 = await makeSmsEvent({ templateHash: "tpl-cap-a" });
      const evUnrelated = await makeSmsEvent({ templateHash: "tpl-cap-other" });
      const evNullClass = await makeSmsEvent({ templateHash: "tpl-cap-a", senderIsService: null });
      const evProtected = await makeSmsEvent({ templateHash: "tpl-cap-a", concernTypes: ["grooming"] });
      const evBusiness = await makeSmsEvent({ contact: "TelcoOne", senderIsService: true, templateHash: "tpl-biz" });

      // Keep an unrelated template mute standing across all sub-cases below; it must never be altered.
      await applyVoteMute(
        { familyId: family.id, childId: child.id, senderKey: privSenderKey, kind: "person", app: "sms", templateHash: "tpl-cap-other", now: day(6) },
        db,
      );
      await db.socialEventFeedback.create({
        data: { socialEventId: evUnrelated.id, parentId: parentA.id, verdict: "not_concerning", firstVotedAt: day(6), lastChangedAt: day(6) },
      });

      const resetTplA = async () => {
        await db.socialEventFeedback.deleteMany({ where: { socialEventId: { in: [ev1.id, ev2.id, evNullClass.id, evProtected.id] } } });
        await db.socialSenderMute.deleteMany({ where: { childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-a" } });
      };

      // Case 1 (same alert): A votes day 0, B votes day 6 and withdraws day 6 -> expiresAt capped to day 7.
      await resetTplA();
      await db.socialEventFeedback.createMany({
        data: [
          { socialEventId: ev1.id, parentId: parentA.id, verdict: "not_concerning", firstVotedAt: day(0), lastChangedAt: day(0) },
          { socialEventId: ev1.id, parentId: parentB.id, verdict: "not_concerning", firstVotedAt: day(6), lastChangedAt: day(6) },
        ],
      });
      await applyVoteMute({ familyId: family.id, childId: child.id, senderKey: privSenderKey, kind: "person", app: "sms", templateHash: "tpl-cap-a", now: day(0) }, db);
      await applyVoteMute({ familyId: family.id, childId: child.id, senderKey: privSenderKey, kind: "person", app: "sms", templateHash: "tpl-cap-a", now: day(6) }, db);
      await withdrawFeedbackVote({ event: ev1, parentId: parentB.id, now: day(6) }, db);
      const rowSame = await db.socialSenderMute.findUniqueOrThrow({
        where: { childId_senderKey_app_templateHash: { childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-a" } },
      });
      expect(rowSame.expiresAt?.toISOString()).toBe(day(7).toISOString());
      expect(await findActiveMute({ childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-a" }, day(6), db)).not.toBeNull();
      expect(await findActiveMute({ childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-a" }, day(7), db)).toBeNull();
      expect(await findActiveMute({ childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-a" }, day(12), db)).toBeNull();

      // Case 2 (different alert, same key + template): A votes ev1 day 0, B votes ev2 day 6 and withdraws day 6 -> capped to day 7.
      await resetTplA();
      await db.socialEventFeedback.createMany({
        data: [
          { socialEventId: ev1.id, parentId: parentA.id, verdict: "not_concerning", firstVotedAt: day(0), lastChangedAt: day(0) },
          { socialEventId: ev2.id, parentId: parentB.id, verdict: "not_concerning", firstVotedAt: day(6), lastChangedAt: day(6) },
        ],
      });
      await applyVoteMute({ familyId: family.id, childId: child.id, senderKey: privSenderKey, kind: "person", app: "sms", templateHash: "tpl-cap-a", now: day(0) }, db);
      await applyVoteMute({ familyId: family.id, childId: child.id, senderKey: privSenderKey, kind: "person", app: "sms", templateHash: "tpl-cap-a", now: day(6) }, db);
      await withdrawFeedbackVote({ event: ev2, parentId: parentB.id, now: day(6) }, db);
      const rowDiff = await db.socialSenderMute.findUniqueOrThrow({
        where: { childId_senderKey_app_templateHash: { childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-a" } },
      });
      expect(rowDiff.expiresAt?.toISOString()).toBe(day(7).toISOString());
      expect(await findActiveMute({ childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-a" }, day(7), db)).toBeNull();
      expect(await findActiveMute({ childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-a" }, day(12), db)).toBeNull();

      // Case 3 (day 0, day 3, day 6 with ineligible day-5 votes ignored): newest valid vote across same + other alert wins -> day 10.
      await resetTplA();
      await db.socialEventFeedback.createMany({
        data: [
          { socialEventId: ev1.id, parentId: parentA.id, verdict: "not_concerning", firstVotedAt: day(0), lastChangedAt: day(0) },
          { socialEventId: ev2.id, parentId: parentC.id, verdict: "not_concerning", firstVotedAt: day(3), lastChangedAt: day(3) },
          // Newer votes that MUST NOT count: unclassified SMS (senderIsService:null) and protected category (grooming).
          { socialEventId: evNullClass.id, parentId: parentD.id, verdict: "not_concerning", firstVotedAt: day(5), lastChangedAt: day(5) },
          { socialEventId: evProtected.id, parentId: parentD.id, verdict: "not_concerning", firstVotedAt: day(5), lastChangedAt: day(5) },
          { socialEventId: ev1.id, parentId: parentB.id, verdict: "not_concerning", firstVotedAt: day(6), lastChangedAt: day(6) },
        ],
      });
      await applyVoteMute({ familyId: family.id, childId: child.id, senderKey: privSenderKey, kind: "person", app: "sms", templateHash: "tpl-cap-a", now: day(6) }, db);
      await withdrawFeedbackVote({ event: ev1, parentId: parentB.id, now: day(6) }, db);
      const rowDay10 = await db.socialSenderMute.findUniqueOrThrow({
        where: { childId_senderKey_app_templateHash: { childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-a" } },
      });
      expect(rowDay10.expiresAt?.toISOString()).toBe(day(10).toISOString());

      // Case 4 (never extends earlier expiry & never resurrects deleted row):
      await db.socialSenderMute.update({
        where: { id: rowDay10.id },
        data: { expiresAt: day(8) },
      });
      await db.socialEventFeedback.create({
        data: { socialEventId: ev1.id, parentId: parentB.id, verdict: "not_concerning", firstVotedAt: day(6), lastChangedAt: day(6) },
      });
      await withdrawFeedbackVote({ event: ev1, parentId: parentB.id, now: day(6) }, db);
      const rowNoExtend = await db.socialSenderMute.findUniqueOrThrow({ where: { id: rowDay10.id } });
      expect(rowNoExtend.expiresAt?.toISOString()).toBe(day(8).toISOString());

      await db.socialSenderMute.delete({ where: { id: rowDay10.id } });
      await db.socialEventFeedback.create({
        data: { socialEventId: ev1.id, parentId: parentB.id, verdict: "not_concerning", firstVotedAt: day(6), lastChangedAt: day(6) },
      });
      await withdrawFeedbackVote({ event: ev1, parentId: parentB.id, now: day(6) }, db);
      expect(
        await db.socialSenderMute.findUnique({
          where: { childId_senderKey_app_templateHash: { childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-a" } },
        }),
      ).toBeNull();

      // Case 5 (equality at exact 7-day boundary): A voted day 0, B votes and withdraws day 7 -> removed.
      await resetTplA();
      await db.socialEventFeedback.createMany({
        data: [
          { socialEventId: ev1.id, parentId: parentA.id, verdict: "not_concerning", firstVotedAt: day(0), lastChangedAt: day(0) },
          { socialEventId: ev1.id, parentId: parentB.id, verdict: "not_concerning", firstVotedAt: day(7), lastChangedAt: day(7) },
        ],
      });
      await applyVoteMute({ familyId: family.id, childId: child.id, senderKey: privSenderKey, kind: "person", app: "sms", templateHash: "tpl-cap-a", now: day(7) }, db);
      await withdrawFeedbackVote({ event: ev1, parentId: parentB.id, now: day(7) }, db);
      expect(
        await db.socialSenderMute.findUnique({
          where: { childId_senderKey_app_templateHash: { childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-a" } },
        }),
      ).toBeNull();

      // Unrelated template mute stayed completely untouched with its original day-13 expiry.
      const rowOther = await db.socialSenderMute.findUniqueOrThrow({
        where: { childId_senderKey_app_templateHash: { childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-other" } },
      });
      expect(rowOther.expiresAt?.toISOString()).toBe(day(13).toISOString());

      // Case 6 (business sender remains permanent with expiresAt: null when another business vote stands).
      await db.socialEventFeedback.createMany({
        data: [
          { socialEventId: evBusiness.id, parentId: parentA.id, verdict: "not_concerning", firstVotedAt: day(0), lastChangedAt: day(0) },
          { socialEventId: evBusiness.id, parentId: parentB.id, verdict: "not_concerning", firstVotedAt: day(6), lastChangedAt: day(6) },
        ],
      });
      await applyVoteMute({ familyId: family.id, childId: child.id, senderKey: svcSenderKey, kind: "business", app: "sms", templateHash: "", now: day(6) }, db);
      await withdrawFeedbackVote({ event: evBusiness, parentId: parentB.id, now: day(6) }, db);
      const rowBiz = await db.socialSenderMute.findUniqueOrThrow({
        where: { childId_senderKey_app_templateHash: { childId: child.id, senderKey: svcSenderKey, app: "sms", templateHash: "" } },
      });
      expect(rowBiz.expiresAt).toBeNull();

      // Case 7 (concurrent save + withdraw across two separate DB connections): never leaves a mute with zero votes.
      for (let round = 0; round < 6; round++) {
        await resetTplA();
        if (round % 2 === 1) {
          // Also cover the verdict-unchanged re-save vs concurrent withdraw race.
          await saveFeedbackVote(
            { event: ev1, parentId: parentA.id, familyId: family.id, verdict: "not_concerning", now: day(0) },
            db,
            { lockParent: lockTrainingParent },
          );
        }
        await Promise.all([
          saveFeedbackVote(
            { event: ev1, parentId: parentA.id, familyId: family.id, verdict: "not_concerning", now: day(6) },
            db,
            { lockParent: lockTrainingParent },
          ),
          withdrawFeedbackVote(
            { event: ev1, parentId: parentA.id, now: day(6) },
            db2,
            { lockParent: lockTrainingParent },
          ),
        ]);
        const voteCount = await db.socialEventFeedback.count({ where: { socialEventId: ev1.id, verdict: "not_concerning" } });
        const muteCount = await db.socialSenderMute.count({
          where: { childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-a" },
        });
        expect(muteCount === 0 || voteCount > 0).toBe(true);
        expect(muteCount).toBe(voteCount);
      }

      // Case 7b (two distinct parents saving and withdrawing concurrently across two connections): no deadlock, consistent end state.
      for (let round = 0; round < 4; round++) {
        await resetTplA();
        await saveFeedbackVote(
          { event: ev1, parentId: parentB.id, familyId: family.id, verdict: "not_concerning", now: day(0) },
          db,
          { lockParent: lockTrainingParent },
        );
        await Promise.all([
          saveFeedbackVote(
            { event: ev1, parentId: parentA.id, familyId: family.id, verdict: "not_concerning", now: day(6) },
            db,
            { lockParent: lockTrainingParent },
          ),
          withdrawFeedbackVote(
            { event: ev1, parentId: parentB.id, now: day(6) },
            db2,
            { lockParent: lockTrainingParent },
          ),
        ]);
        const standingVotes = await db.socialEventFeedback.findMany({
          where: { socialEventId: ev1.id, verdict: "not_concerning" },
          select: { parentId: true },
        });
        expect(standingVotes).toEqual([{ parentId: parentA.id }]);
        const standingMute = await db.socialSenderMute.findUniqueOrThrow({
          where: { childId_senderKey_app_templateHash: { childId: child.id, senderKey: privSenderKey, app: "sms", templateHash: "tpl-cap-a" } },
        });
        expect(standingMute.expiresAt?.toISOString()).toBe(day(13).toISOString());
      }
    } finally {
      await db2.$disconnect();
      await db.socialSenderMute.deleteMany({ where: { childId: child.id } });
      await db.child.deleteMany({ where: { id: child.id } });
      await db.parent.deleteMany({ where: { id: { in: [parentA.id, parentB.id, parentC.id, parentD.id] } } });
      await db.family.deleteMany({ where: { id: family.id } });
    }
  });
});
