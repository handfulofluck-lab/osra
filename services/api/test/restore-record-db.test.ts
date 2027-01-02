import { execFile } from "node:child_process";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import fastifyJwt from "@fastify/jwt";
import { S3Client } from "@aws-sdk/client-s3";
import { Prisma, PrismaClient } from "@prisma/client";
import argon2 from "argon2";
import Fastify, { type FastifyInstance } from "fastify";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi, type MockInstance } from "vitest";
import { deviceHeader } from "./helpers.js";
import { RESTORE_INVENTORY } from "./restore-inventory.js";

/**
 * What families ended stays ended when the database is brought back from a backup.
 *
 * The backup is a real one: a second PostgreSQL database copied from the first, which later replaces it. The acts go
 * through the real routes and functions, and the record through the real triggers of migration 0107. Only the bucket is a
 * stand-in. All data is made up.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const redisUrl = process.env.OSRA_TEST_REDIS_URL;
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !(databaseUrl && redisUrl)) {
  throw new Error("OSRA_TEST_DATABASE_URL and OSRA_TEST_REDIS_URL are required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const LOOPBACK = ["127.0.0.1", "localhost", "::1"];
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!LOOPBACK.includes(target.hostname) || !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The restore tests require a dedicated, trust-only osra_test_* database on loopback");
}
if (redisUrl && !LOOPBACK.includes(new URL(redisUrl).hostname)) throw new Error("The restore tests require Redis on loopback");
const LIVE = `${target?.pathname.slice(1) ?? "osra_test_unused"}_restore`;
const BACKUP = `${LIVE}_backup`;
const EMPTY = `${LIVE}_empty`;
const KEPT = `${LIVE}_kept`;
const urlOf = (database: string) => {
  const url = new URL(target ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.pathname = `/${database}`;
  return url.toString();
};
const liveUrl = urlOf(LIVE);

vi.mock("../src/db.js", async () => {
  const { PrismaClient: Client } = await import("@prisma/client");
  return { prisma: new Client({ datasources: { db: { url: liveUrl } } }) };
});
vi.mock("../src/lib/push/notify.js", async (original) => ({
  ...(await original<object>()), wakeDeviceDetached: vi.fn(), wakeRevokedDeviceDetached: vi.fn(), notifyParentsOfAlert: vi.fn(),
}));
vi.stubEnv("DATABASE_URL", liveUrl);
if (redisUrl) {
  // A Redis database of its own, because these tests empty it.
  const own = new URL(redisUrl);
  own.pathname = "/9";
  vi.stubEnv("REDIS_URL", own.toString());
}

const { prisma } = await import("../src/db.js");
const { getRedis } = await import("../src/redis.js");
const record = await import("../src/lib/restoreRecord.js");
const { REPLAYED_KINDS, acceptNewHome, beginNewRecord, ignoreForeignFiles, readReplayPlan, replayRestoreRecord } = await import("../src/lib/restoreReplay.js");
const { fileKey, s3RestoreRecordStore } = await import("../src/lib/restoreRecordStore.js");
const { runSosReminderSweep } = await import("../src/jobs/sosReminder.js");
const { runSocialAlertSummarySweep } = await import("../src/jobs/socialAlertSummary.js");
const { runDeviceSilenceCheck } = await import("../src/jobs/deviceSilence.js");
const { runDigestsDue } = await import("../src/jobs/digestScheduler.js");
const { runUnconfirmedChildDeletion } = await import("../src/jobs/unconfirmedChildDeletion.js");
const { notifyParentsOfAlert, setPushProviders } = await import("../src/lib/push/notify.js");
const { enqueueDeviceCommand, peekPendingCommands } = await import("../src/lib/deviceCommands.js");
const { eraseFamilyData, eraseParentAccount } = await import("../src/lib/accountDeletion.js");
const { invalidateSessionsBefore, isParentSessionLive, newJti, registerParentPushToken, revokeTokenOnce } = await import("../src/lib/sessions.js");
const { deviceVerdict } = await import("../src/lib/deviceRevocation.js");
const { sessionGuardHook } = await import("../src/middleware/sessionGuard.js");
const { authRoutes } = await import("../src/routes/auth.js");
const { deviceRoutes } = await import("../src/routes/devices.js");
const { familyRoutes } = await import("../src/routes/family.js");
const { digestRoutes } = await import("../src/routes/digests.js");
const { rulesRoutes } = await import("../src/routes/rules.js");
const { defaultRuleSetRow } = await import("../src/lib/defaultRules.js");
const { setEmailSender } = await import("../src/lib/email/index.js");
const { cancelFamilyWait, runFamilyWaits } = await import("../src/lib/familyDeletionWait.js");
const { updateChildProfile } = await import("../src/lib/childProfile.js");
const { chooseFamilyTimeZone } = await import("../src/lib/familyTimeZone.js");
const { checkActiveConsent } = await import("../src/lib/consent.js");
const { entitlement, grantEntitlement, refundEntitlement } = await import("../src/lib/entitlement.js");
const { runBillingRecheck } = await import("../src/jobs/billingRecheck.js");
const { eraseChildData } = await import("../src/lib/usageModel.js");
const { completeUsConsents, usConsentStatus, withdrawUsConsent } = await import("../src/lib/usChildConsent.js");
const { isSocialMonitoringAppEnabled } = await import("../src/lib/socialMessageContext.js");
type VerifiedPurchase = import("../src/lib/billing/google.js").VerifiedPurchase;
type EmailMessage = import("../src/lib/email/index.js").EmailMessage;
type Store = import("../src/lib/restoreRecordStore.js").RestoreRecordStore;
type ReplayOptions = import("../src/lib/restoreReplay.js").ReplayOptions;
type ActRow = { kind: string; subjectId: string; detail: Record<string, unknown> };

afterAll(() => { if (redisUrl) getRedis().disconnect(); });

// Only for this fixture. Other restore actions can have non-UUID subjects.
// Check keys before removing generated values so a new field never escapes the privacy check.
function checkLookAgainFiles(files: Iterable<string>) {
  const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
  let lastHash = "";
  let count = 0;
  let sawBirthDateChanged = false;
  for (const body of files) {
    expect(body).not.toMatch(/971500000009|made-up-sender/);
    const file: import("../src/lib/restoreRecord.js").RecordFile = JSON.parse(body);
    expect(Object.keys(file).sort()).toEqual(["acts", "completeTo", "file", "previousHash", "sealedAt", "version", "writer"]);
    const { previousHash, writer, acts, ...header } = file;
    expect(header.file).toBe(++count);
    expect(previousHash).toBe(lastHash);
    if (count > 1) expect(previousHash).toMatch(/^[a-f0-9]{64}$/);
    expect(writer).toMatch(/^[a-f0-9]{12}$/);
    expect(writer).toBe(record.databaseHome({ DATABASE_URL: liveUrl }));
    lastHash = record.hashOf(body);
    const payload = acts.map((act) => {
      expect(Object.keys(act).sort()).toEqual(["at", "detail", "id", "kind", "subjectId"]);
      const { id, subjectId, ...content } = act;
      expect(id).toMatch(uuid);
      expect(subjectId).toMatch(uuid);
      // #2496: stay right for any birth year, not only 2014 — `birth_date_changed` must carry an empty
      // detail and no action's detail may hold a birth-date/dob key even with an unrelated value.
      if (act.kind === "birth_date_changed") {
        sawBirthDateChanged = true;
        expect(act.detail).toEqual({});
      }
      expect(JSON.stringify(act.detail)).not.toMatch(/"[^"]*(?:birth|dob)[^"]*"\s*:/i);
      return content;
    });
    expect(JSON.stringify({ ...header, acts: payload })).not.toContain("2014");
  }
  expect(count).toBeGreaterThan(0);
  expect(sawBirthDateChanged).toBe(true);
}

describe("the look-again privacy check", () => {
  const at = "2026-12-29T00:00:00.000Z";
  const act = {
    id: "aa2014bb-aaaa-4aaa-8aaa-aaaaaaaaaaaa", subjectId: "bbbbbbbb-bbbb-4bbb-8bbb-2014bbbbbbbb",
    kind: "birth_date_changed", at, detail: {},
  };
  const file = {
    version: 1, file: 1, previousHash: "", sealedAt: at, completeTo: null,
    writer: record.databaseHome({ DATABASE_URL: liveUrl }), acts: [act],
  };

  it("accepts the digits in generated IDs and checks the chain", () => {
    const first = JSON.stringify(file);
    checkLookAgainFiles([first, JSON.stringify({ ...file, file: 2, previousHash: record.hashOf(first) })]);
  });

  // Each mutation must fail, even a bare year or an extra field whose name looks harmless.
  it.each([
    { detail: { year: 2014 } }, { detail: { nested: [{ id: "2014" }] } }, { extra: "2014" },
    { extra: "unexpected" }, { id: "2014" }, { subjectId: "not-an-id" },
    { detail: { sender: "made-up-sender" } }, { id: "aaaaaaaa-aaaa-4aaa-8aaa-971500000009" },
  ])("rejects misplaced data in an action (%#)", (change) => {
    expect(() => checkLookAgainFiles([JSON.stringify({ ...file, acts: [{ ...act, ...change }] })])).toThrow();
  });

  it.each([{ year: 2014 }, { writer: "2014" }, { previousHash: "a".repeat(64) }, { sealedAt: "2014-05-06" }])(
    "rejects misplaced data in the file header (%#)", (change) => {
      expect(() => checkLookAgainFiles([JSON.stringify({ ...file, ...change })])).toThrow();
    },
  );

  // Mutant: drop the `birth_date_changed` presence/empty-detail check or the `/birth|dob/i` key check -> fails.
  it("rejects a non-date detail on birth_date_changed, a birth-related key on another action, or no birth_date_changed action (#2496)", () => {
    const otherAct = {
      id: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
      subjectId: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
      kind: "contacts_changed",
      at,
      detail: {},
    };
    expect(() =>
      checkLookAgainFiles([JSON.stringify({ ...file, acts: [{ ...act, detail: { note: "changed" } }] })]),
    ).toThrow();
    expect(() =>
      checkLookAgainFiles([
        JSON.stringify({ ...file, acts: [act, { ...otherAct, detail: { dob: "unrelated" } }] }),
      ]),
    ).toThrow();
    expect(() =>
      checkLookAgainFiles([
        JSON.stringify({ ...file, acts: [act, { ...otherAct, detail: { nested: { birthMonth: 5 } } }] }),
      ]),
    ).toThrow();
    expect(() => checkLookAgainFiles([JSON.stringify({ ...file, acts: [otherAct] })])).toThrow();
    for (const detail of [{ year: 2014 }, { nested: [{ id: "2014" }] }]) {
      expect(() =>
        checkLookAgainFiles([JSON.stringify({ ...file, acts: [act, { ...otherAct, detail }] })]),
      ).toThrow();
    }
    checkLookAgainFiles([
      JSON.stringify({ ...file, acts: [act, { ...otherAct, detail: { count: 1 } }] }),
    ]);
  });
});

/** The bucket: outside the database, so a restore doesn't touch it. */
class Bucket implements Store {
  constructor(readonly name = "made-up-bucket") {}
  files = new Map<number, string>();
  down = false;
  /** Runs after a file is stored and before the server hears of it. */
  afterPut: (() => void | Promise<void>) | null = null;
  private answer() { if (this.down) throw new Error("the bucket doesn't answer"); }
  async putOnce(file: number, body: string) {
    this.answer();
    if (this.files.has(file)) return "exists" as const;
    this.files.set(file, body);
    await this.afterPut?.();
    return "stored" as const;
  }
  async listAfter(file: number) { this.answer(); return [...this.files.keys()].filter((n) => n > file).sort((a, b) => a - b); }
  async get(file: number) { this.answer(); return this.files.get(file) ?? null; }
  acts(): ActRow[] { return [...this.files.values()].flatMap((body) => (JSON.parse(body) as { acts: ActRow[] }).acts); }
}

/** The three S3 questions the server asks, over HTTP, with two names a page. */
function bucketOverHttp(bucket: Bucket): Server {
  return createServer(async (req, res) => {
    const url = new URL(req.url!, "http://bucket");
    const key = decodeURIComponent(url.pathname).split("/").slice(2).join("/");
    const send = (status: number, body = "") => { res.writeHead(status, { "content-type": "application/xml" }).end(body); };
    if (url.searchParams.get("list-type") === "2") {
      const after = url.searchParams.get("continuation-token") ?? url.searchParams.get("start-after") ?? "";
      const keys = [...bucket.files.keys()].map(fileKey).filter((k) => k > after).sort();
      const page = keys.slice(0, 2);
      const more = keys.length > 2 ? `<IsTruncated>true</IsTruncated><NextContinuationToken>${page[1]}</NextContinuationToken>` : "";
      return send(200, `<ListBucketResult>${more}${page.map((k) => `<Contents><Key>${k}</Key></Contents>`).join("")}</ListBucketResult>`);
    }
    const file = Number(key.replace(/\D/g, ""));
    if (req.method === "GET") return bucket.files.has(file) ? send(200, bucket.files.get(file)) : send(404, "<Error><Code>NoSuchKey</Code></Error>");
    if (req.method !== "PUT" || req.headers["if-none-match"] !== "*") return send(400); // it may never overwrite
    let body = "";
    for await (const part of req) body += String(part);
    if (bucket.files.has(file)) return send(412, "<Error><Code>PreconditionFailed</Code></Error>");
    bucket.files.set(file, body);
    send(200);
  });
}

const describeDatabase = databaseUrl && redisUrl ? describe.sequential : describe.skip;
const PASSWORD = "made-up-Password-1";
const NEW_PASSWORD = "made-up-Password-2";
const RESTORE = "made-up-restore";

describeDatabase("after a restore from a backup", () => {
  let admin: PrismaClient;
  let app: FastifyInstance;
  let bucket: Bucket;
  let passwordHash = "";
  let made = 0;

  const drop = (name: string) => admin.$executeRawUnsafe(`DROP DATABASE IF EXISTS "${name}" WITH (FORCE)`);
  const copy = async (from: string, to: string) => {
    await prisma.$disconnect();
    await drop(to);
    await admin.$executeRawUnsafe(`CREATE DATABASE "${to}" TEMPLATE "${from}"`);
  };
  const backup = () => copy(LIVE, BACKUP);
  const restore = () => copy(BACKUP, LIVE);
  const seal = async () => { while ((await record.sealNextFile(bucket)) !== null); };
  const replay = async (lostAt = new Date(), more: Partial<ReplayOptions> = {}) =>
    replayRestoreRecord(bucket, { lostAt, restoreId: RESTORE, acts: (await readReplayPlan(bucket, lostAt)).acts.length, ...more });
  const RESTORED = { ...process.env, RESTORE_ID: RESTORE };
  const open = (env: NodeJS.ProcessEnv = process.env) => record.openRestoreRecord(bucket, env);
  const state = () => prisma.restoreRecordState.findUniqueOrThrow({ where: { id: 1 } });

  beforeAll(async () => {
    admin = new PrismaClient({ datasources: { db: { url: databaseUrl! } } });
    for (const name of [LIVE, BACKUP, EMPTY, KEPT]) await drop(name);
    await admin.$executeRawUnsafe(`CREATE DATABASE "${EMPTY}"`);
    const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
    await promisify(execFile)(pnpm, ["exec", "prisma", "migrate", "deploy"], {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      env: { ...process.env, DATABASE_URL: urlOf(EMPTY) }, shell: process.platform === "win32", maxBuffer: 4 * 1024 * 1024,
    });
    passwordHash = await argon2.hash(PASSWORD);
    app = Fastify();
    await app.register(fastifyJwt, { secret: "made-up-secret-for-the-restore-tests-only" });
    app.addHook("preHandler", sessionGuardHook);
    await app.register(authRoutes, { prefix: "/v1/auth" });
    await app.register(familyRoutes, { prefix: "/v1/family" });
    await app.register(deviceRoutes, { prefix: "/v1/devices" });
    await app.register(digestRoutes, { prefix: "/v1/digests" });
    await app.register(rulesRoutes, { prefix: "/v1/rules" });
    await app.ready();
  }, 120_000);

  beforeEach(async () => {
    await copy(EMPTY, LIVE);
    bucket = new Bucket();
    await open();
  }, 60_000);

  afterEach(() => { record.stopRestoreRecord(); });

  afterAll(async () => {
    await app?.close();
    await prisma.$disconnect();
    for (const name of [LIVE, BACKUP, EMPTY, KEPT]) await drop(name).catch(() => undefined);
    await admin?.$disconnect();
  }, 60_000);

  async function family(more: { mfaSecret?: string } = {}) {
    const n = ++made;
    const { id: familyId } = await prisma.family.create({ data: { name: "Made up", region: "AE", incomingPreviewsEnabled: true } });
    const parent = await prisma.parent.create({
      data: {
        familyId, email: `restore-${n}@example.com`, passwordHash, displayName: "Made up", emailVerifiedAt: new Date(),
        mfaEnabled: more.mfaSecret !== undefined, ...more,
      },
    });
    const child = await prisma.child.create({ data: { familyId, displayName: "Made up", birthYear: 2015 } });
    await prisma.consentRecord.create({ data: { childId: child.id, parentId: parent.id, method: "sms_plus", jurisdiction: "AE", thirdPartySharing: true } });
    const device = await prisma.device.create({ data: { childId: child.id, platform: "android", model: "Made up", osVersion: "14", pairedAt: new Date() } });
    return { familyId, parent, child, device };
  }
  type Made = Awaited<ReturnType<typeof family>>;
  /** Signs in for real, so that the token carries the session version and its own id. */
  const signIn = async (email: string, password = PASSWORD) =>
    app.inject({ method: "POST", url: "/v1/auth/login", payload: { email, password } });
  const bearer = (answer: Awaited<ReturnType<typeof signIn>>) => ({ authorization: `Bearer ${(answer.json() as { token: string }).token}` });
  const me = async (headers: Record<string, string>) => (await app.inject({ method: "GET", url: "/v1/family/me", headers })).statusCode;
  const asDevice = async (f: Made) => (await app.inject({
    method: "GET", url: `/v1/devices/${f.device.id}/commands`, headers: deviceHeader(app, { deviceId: f.device.id, childId: f.child.id, familyId: f.familyId }),
  })).statusCode;

  describe("the four acts of the review", () => {
    it("a deleted child, a withdrawn consent, a removed device and a changed password stay that way", async () => {
      const [deleted, withdrawn, removed, changed, untouched] = [await family(), await family(), await family(), await family(), await family()];
      const session = bearer(await signIn(changed.parent.email));
      expect(await me(session)).toBe(200);
      await seal();
      await backup();

      const ok = async (method: "DELETE" | "POST", url: string, f: Made, payload: object) => {
        const answer = await app.inject({ method, url, headers: bearer(await signIn(f.parent.email)), payload });
        expect(answer.statusCode, answer.body).toBeLessThan(300);
      };
      await ok("DELETE", `/v1/family/children/${deleted.child.id}`, deleted, { password: PASSWORD });
      await ok("POST", `/v1/family/children/${withdrawn.child.id}/consent/revoke`, withdrawn, {});
      await ok("DELETE", `/v1/devices/${removed.device.id}`, removed, { password: PASSWORD });
      await ok("POST", "/v1/auth/password", changed, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD });
      await seal();

      await restore();
      await getRedis().flushdb(); // Redis can be lost in the same accident
      // The backup really brings everything back, and the server refuses to open.
      expect(await prisma.child.count({ where: { id: deleted.child.id } })).toBe(1);
      expect(await prisma.device.count({ where: { id: removed.device.id } })).toBe(1);
      await expect(open()).rejects.toThrow(record.DatabaseWasRestored);

      await replay();
      await open(RESTORED);
      expect(await prisma.child.count({ where: { id: deleted.child.id } })).toBe(0);
      expect(await asDevice(deleted)).toBe(401);
      expect(await prisma.consentRecord.count({ where: { childId: withdrawn.child.id, revokedAt: null } })).toBe(0);
      expect(await asDevice(withdrawn)).toBe(428);
      expect(await prisma.device.count({ where: { id: removed.device.id } })).toBe(0);
      expect(await asDevice(removed)).toBe(401);
      expect(await me(session)).toBe(401);
      expect((await signIn(changed.parent.email)).statusCode).toBe(401);
      expect(await asDevice(untouched)).toBe(200);
      expect((await signIn(untouched.parent.email)).statusCode).toBe(200);
    });

    it("the caches of before the restore give nobody access", async () => {
      const f = await family();
      const session = bearer(await signIn(f.parent.email));
      await seal();
      await backup();
      await invalidateSessionsBefore(f.parent.id);
      await prisma.device.delete({ where: { id: f.device.id } });
      await seal();
      await restore();
      // Asked against the restored database, both end up in the cache as valid.
      await getRedis().flushdb();
      expect(await me(session)).toBe(200);
      expect(await deviceVerdict(f.device.id)).toBe("live");
      await replay();
      expect(await me(session)).toBe(401);
      expect(await deviceVerdict(f.device.id)).toBe("revoked");
    });

    it("an interrupted replay keeps the server closed and can run again", async () => {
      const [a, b] = [await family(), await family()];
      await seal();
      await backup();
      await eraseFamilyData(a.familyId);
      await seal();
      await eraseFamilyData(b.familyId);
      await seal();
      await restore();

      // The second family can't be deleted, as when the connection breaks in the middle.
      await prisma.$executeRawUnsafe(`CREATE FUNCTION made_up_cut() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'cut off'; END $$`);
      await prisma.$executeRawUnsafe(`CREATE TRIGGER made_up_cut BEFORE DELETE ON "Family" FOR EACH ROW WHEN (OLD."id" = '${b.familyId}') EXECUTE FUNCTION made_up_cut()`);
      await expect(replay()).rejects.toThrow("restore replay stopped at act");
      await prisma.$executeRawUnsafe("DROP FUNCTION made_up_cut CASCADE");
      expect(await prisma.family.count({ where: { id: a.familyId } })).toBe(0);
      expect(await prisma.family.count({ where: { id: b.familyId } })).toBe(1);
      await expect(open()).rejects.toThrow(record.DatabaseWasRestored);
      await expect(open(RESTORED)).rejects.toThrow(record.DatabaseWasRestored);

      await replay();
      expect(await prisma.family.count()).toBe(0);
      await open(RESTORED);
      await replay(); // once more changes nothing
      await open(RESTORED);
      // The replay's own acts are recorded too, so a second restore is covered as well.
      await seal();
      await open(RESTORED);
    });

    it("a missing, changed or too short record keeps the server closed and changes nothing", async () => {
      const f = await family();
      await seal();
      await backup();
      for (let i = 0; i < 3; i++) { await prisma.revokedToken.create({ data: { jti: newJti(), parentId: f.parent.id, expiresAt: new Date(Date.now() + 1e6) } }); await seal(); }
      await eraseFamilyData(f.familyId);
      await seal();
      const last = (await state()).lastFile;
      await restore();
      const whole = new Map(bucket.files);
      const { lastFile: known } = await state();
      const refused = async (change: () => void, why: RegExp, lostAt?: Date) => {
        bucket.files = new Map(whole);
        change();
        await expect(replay(lostAt)).rejects.toThrow(why);
        await expect(open()).rejects.toThrow();
        expect(await prisma.family.count({ where: { id: f.familyId } })).toBe(1);
        expect((await state()).lastFile).toBe(known);
      };
      await refused(() => bucket.files.delete(known + 1), /is missing/);
      await refused(() => bucket.files.delete(known + 2), /is missing/);
      await refused(() => bucket.files.set(known + 2, whole.get(known + 2)!.slice(0, -4)), /can't be read/);
      await refused(() => bucket.files.set(known + 2, whole.get(known + 2)!.replace(/"token_revoked"/, '"previews_off"')), /doesn't follow/);
      await refused(() => bucket.files.set(last, whole.get(last)!.replace(/"family_deleted"/, '"something_new"')), /no step for "something_new"/);
      await refused(() => undefined, /it is complete only up to/, new Date(Date.now() + 3 * 60_000));
      bucket.files = whole;
      bucket.down = true;
      await expect(replay()).rejects.toThrow("the bucket doesn't answer");
      await expect(open()).rejects.toThrow("the bucket doesn't answer");
      bucket.down = false;
      await replay();
      expect(await prisma.family.count({ where: { id: f.familyId } })).toBe(0);
    });

    it("an act that never left the lost database can't be seen, so a new RESTORE_ID keeps the server closed until the replay", async () => {
      const f = await family();
      await seal();
      await backup();
      await eraseFamilyData(f.familyId); // and the database is lost before the next copy
      const lostAt = new Date(Date.now() + 3_000);
      await restore();
      await open(); // the files alone show nothing
      await expect(open(RESTORED)).rejects.toThrow("RESTORE_ID");
      const plan = await replay(lostAt);
      expect(plan.uncoveredMs).toBe(lostAt.getTime() - plan.completeTo!.getTime()); // the gap is named, not hidden
      expect(plan.uncoveredMs).toBeGreaterThanOrEqual(3_000);
      await open(RESTORED);
      await restore(); // the next restore brings back a database without the word
      await expect(open(RESTORED)).rejects.toThrow(record.DatabaseWasRestored);
    });
  });

  describe("a healthy server isn't closed", () => {
    it("two servers that write at the same moment lose nothing and write nothing twice", async () => {
      const f = await family();
      await seal();
      const jtis: string[] = [];
      for (let round = 0; round < 15; round++) {
        const jti = newJti();
        jtis.push(jti);
        await Promise.all([
          prisma.revokedToken.create({ data: { jti, parentId: f.parent.id, expiresAt: new Date() } }),
          ...Array.from({ length: 4 }, () => record.sealNextFile(bucket)),
        ]);
      }
      await seal();
      expect(bucket.acts().filter((a) => a.kind === "token_revoked").map((a) => a.subjectId).sort()).toEqual([...jtis].sort());
      expect([...bucket.files.keys()]).toEqual(Array.from({ length: bucket.files.size }, (_, i) => i + 1));
      await open();
    });

    it("a file that was stored without the server hearing of it is taken over", async () => {
      const f = await family();
      await seal();
      bucket.afterPut = () => { throw new Error("the connection broke"); };
      await prisma.device.delete({ where: { id: f.device.id } });
      await expect(record.sealNextFile(bucket)).rejects.toThrow("the connection broke");
      bucket.afterPut = null;
      expect(await prisma.restoreAct.count()).toBe(1);
      await prisma.geofence.create({ data: { childId: f.child.id, label: "Made up", lat: 1, lng: 1, radiusM: 100 } });
      await prisma.geofence.deleteMany(); // a later act must not be taken for the first one
      await open(); // a new server
      expect(await prisma.restoreAct.count()).toBe(1);
      await seal();
      expect(bucket.acts().map((a) => a.kind)).toEqual(["device_removed", "place_deleted"]);
    });

    it("an act whose transaction ends later than the next one is copied too", async () => {
      const f = await family();
      const other = await family();
      await seal();
      let commit!: () => void;
      const held = new Promise<void>((resolve) => { commit = resolve; });
      let written!: () => void;
      const first = new Promise<void>((resolve) => { written = resolve; });
      const slow = prisma.$transaction(async (tx) => {
        await tx.device.delete({ where: { id: f.device.id } });
        written();
        await held;
      }, { timeout: 20_000 });
      await first;
      await prisma.device.delete({ where: { id: other.device.id } });
      await seal();
      expect(bucket.acts().map((a) => a.subjectId)).toEqual([other.device.id]);
      commit();
      await slow;
      await seal();
      expect(bucket.acts().map((a) => a.subjectId)).toEqual([other.device.id, f.device.id]);
    });

    it("a bucket that is away for hours stops no act and loses none", async () => {
      const f = await family();
      const closed = vi.fn();
      const complaints = vi.spyOn(console, "error").mockImplementation(() => undefined);
      vi.useFakeTimers({ toFake: ["setInterval", "clearInterval", "Date"] });
      try {
        await record.startRestoreRecord({ store: bucket, closed });
        bucket.down = true;
        await prisma.device.delete({ where: { id: f.device.id } });
        vi.setSystemTime(Date.now() + 4 * 3_600_000);
        vi.advanceTimersByTime(2_000);
        await vi.waitFor(() => expect(complaints.mock.calls.flat().join(" ")).toContain("restore_record_late"), { interval: 20 });
        expect(await prisma.restoreAct.count()).toBe(1);
        expect(bucket.acts()).toHaveLength(0);
        bucket.down = false;
        vi.advanceTimersByTime(2_000);
        await vi.waitFor(async () => expect(await prisma.restoreAct.count()).toBe(0), { interval: 20 });
        expect(bucket.acts()).toHaveLength(1);
        expect(closed).not.toHaveBeenCalled();
      } finally {
        vi.useRealTimers();
        complaints.mockRestore();
      }
    });

    describe("a new server while the bucket is away", () => {
      let complaints: MockInstance;
      const start = (env: NodeJS.ProcessEnv = process.env, closed: (err: Error) => void = vi.fn()) => record.startRestoreRecord({ store: bucket, env, closed });
      const age = (minutes: number) => prisma.$executeRaw`UPDATE "RestoreRecordState" SET "aliveAt" = "aliveAt" - ${minutes} * interval '1 minute'`;
      const said = () => complaints.mock.calls.flat().join(" ");
      beforeEach(async () => {
        complaints = vi.spyOn(console, "error").mockImplementation(() => undefined);
        await start();
        record.stopRestoreRecord();
        await seal();
      });
      afterEach(() => { record.stopRestoreRecord(); complaints.mockRestore(); vi.useRealTimers(); });

      it("starts when the database was in use a moment ago, says so, and compares when the bucket answers", async () => {
        bucket.down = true;
        await age(9);
        await start();
        expect(said()).toContain("restore_record_late");
        expect(said()).not.toContain("restore record:"); // the word for a closed server
        record.stopRestoreRecord();
        await age(9);
        await start(); // the first one noted the time without the bucket, so the next one starts too
        record.stopRestoreRecord();

        vi.useFakeTimers({ toFake: ["setInterval", "clearInterval"] });
        const closed = vi.fn();
        await start(process.env, closed);
        await age(9);
        vi.advanceTimersByTime(60_000);
        const { aliveAt } = await vi.waitFor(async () => {
          const now = await state();
          expect(Date.now() - now.aliveAt!.getTime()).toBeLessThan(60_000);
          return now;
        }, { interval: 20 });
        expect(aliveAt).not.toBeNull();
        bucket.down = false;
        bucket.files.clear(); // only the comparison looks at the files of before
        complaints.mockClear();
        // A copy that began while the bucket was away can still be running, and the server skips a turn meanwhile.
        await vi.waitFor(() => {
          vi.advanceTimersByTime(2_000);
          expect(said()).toContain("missing or different");
        }, { interval: 20 });
        expect(closed).not.toHaveBeenCalled();
      });

      it("stays closed with a database from a backup", async () => {
        const f = await family();
        await backup();
        await prisma.device.delete({ where: { id: f.device.id } });
        await seal();
        await restore();
        // While the bucket answers, the files decide, however fresh the time is.
        await expect(start()).rejects.toThrow("holds acts this database doesn't know");
        await age(11); // bringing it back took that long
        bucket.down = true;
        await expect(start()).rejects.toThrow("the bucket doesn't answer");
        expect(said()).toMatch(/restore_record_late, restore record: /);
        bucket.down = false;
        await replay();
        expect((await state()).aliveAt).toBeNull(); // the first start after a replay always compares
      });

      it("stays closed with a new RESTORE_ID, another address, another bucket, or a database never opened", async () => {
        bucket.down = true;
        await expect(start({ ...process.env, RESTORE_ID: RESTORE })).rejects.toThrow("RESTORE_ID names a restore");
        await expect(start({ ...process.env, DATABASE_URL: urlOf(`${LIVE}_elsewhere`) })).rejects.toThrow("this database is a copy");
        const own = bucket;
        bucket = new Bucket("another-bucket");
        bucket.down = true;
        await expect(start()).rejects.toThrow("belongs to another record");
        bucket = own;
        await copy(EMPTY, LIVE);
        await expect(start()).rejects.toThrow("the bucket doesn't answer");
      });

      it("a server with other settings doesn't keep a restored database fresh", async () => {
        vi.useFakeTimers({ toFake: ["setInterval", "clearInterval"] });
        await start();
        await prisma.restoreRecordState.update({ where: { id: 1 }, data: { restoreId: RESTORE, aliveAt: null } });
        const noted = vi.spyOn(prisma, "$executeRaw");
        vi.advanceTimersByTime(60_000);
        await vi.waitFor(() => expect(noted).toHaveBeenCalled(), { interval: 20 });
        await Promise.all(noted.mock.results.map((r) => r.value as Promise<number>));
        noted.mockRestore();
        expect((await state()).aliveAt).toBeNull();
      });
    });

    it("but one whose database was brought back while it ran closes itself", async () => {
      const f = await family();
      await seal();
      await backup();
      await prisma.device.delete({ where: { id: f.device.id } });
      await seal();
      const files = new Map(bucket.files);
      await restore();
      const seen = new Bucket();
      seen.files = new Map([...files].filter(([n]) => n <= files.size - 1)); // it opened just before
      const closed = vi.fn();
      vi.useFakeTimers({ toFake: ["setInterval", "clearInterval"] });
      try {
        await record.startRestoreRecord({ store: seen, closed });
        seen.files = files;
        await prisma.geofence.create({ data: { childId: f.child.id, label: "Made up", lat: 1, lng: 1, radiusM: 100 } });
        await prisma.geofence.deleteMany();
        vi.advanceTimersByTime(2_000);
        await vi.waitFor(() => expect(closed).toHaveBeenCalledWith(expect.any(record.DatabaseWasRestored)), { interval: 20 });
      } finally {
        vi.useRealTimers();
      }
    });

    it("a quiet server writes an empty file every minute, and a backup from before it opens without a replay", async () => {
      await seal();
      await backup();
      const start = Date.now();
      expect(await record.sealNextFile(bucket, () => new Date(start + 50_000))).toBeNull();
      expect(await record.sealNextFile(bucket, () => new Date(start + 61_000))).toBe(0);
      expect(bucket.files.size).toBe(2);
      await restore();
      await open();
      expect((await state()).lastFile).toBe(2);
    });
  });

  describe("what a backup brings back to life without any act", () => {
    it("links, codes, invitations, pairings and open resets are void", async () => {
      const f = await family();
      const p = { parentId: f.parent.id };
      const soon = new Date(Date.now() + 600_000);
      await prisma.accountDeletionToken.create({ data: { ...p, tokenHash: "made-up-1", expiresAt: soon } });
      await prisma.emailVerificationToken.create({ data: { ...p, tokenHash: "made-up-2", expiresAt: soon } });
      await prisma.phoneVerificationChallenge.create({ data: { ...p, purpose: "login", targetPhone: "+971500000001", codeDigest: "0".repeat(64), expiresAt: soon } });
      await prisma.mfaResetRequest.create({ data: { ...p, familyId: f.familyId, state: "witness_passed", codeHash: "made-up" } });
      await prisma.familyInvite.create({ data: { familyId: f.familyId, email: "restore-invited@example.com" } });
      await seal();
      await backup();
      await restore();
      const redis = getRedis();
      const links = ["reset:made-up", "mfa:reset:confirm:made-up", "mfa:recovery:made-up", "invite:made-up", "invite:accept:made-up", "pair:123456", "pairclaim:made-up"];
      for (const key of links) await redis.set(key, "made-up");
      await redis.set("refresh:made-up", "stays");
      await replay();
      expect(await prisma.accountDeletionToken.count()).toBe(0);
      expect(await prisma.emailVerificationToken.count()).toBe(0);
      expect(await prisma.phoneVerificationChallenge.count({ where: { invalidatedAt: null } })).toBe(0);
      expect(await prisma.mfaResetRequest.findFirst()).toMatchObject({ state: "expired", codeHash: null });
      expect(await prisma.familyInvite.findFirst()).toMatchObject({ status: "revoked" });
      expect(await redis.exists(...links)).toBe(0);
      expect(await redis.get("refresh:made-up")).toBe("stays");
    });

    // #2400, asked for by Ahmed (osra-security#266).
    it("the deletion of a family that a parent stopped after the backup doesn't come back", async () => {
      setEmailSender({ name: "stub", send: async () => ({ ok: true }) });
      const day = 86_400_000;
      const f = await family();
      // Nothing else would end this request: two steps are on, and nothing is left to prove who the owner is.
      await prisma.device.delete({ where: { id: f.device.id } });
      await prisma.parent.update({ where: { id: f.parent.id }, data: { mfaEnabled: true } });
      const { id } = await prisma.familyDeletionRequest.create({
        data: { familyId: f.familyId, parentId: f.parent.id, createdAt: new Date(Date.now() - 8 * day), deleteAt: new Date(Date.now() - 1000), remindedAt: new Date(Date.now() - 2 * day) },
      });
      await seal();
      await backup();
      expect(await cancelFamilyWait({ id, parentId: f.parent.id }, () => "made-up", console)).toBe("cancelled");
      await seal();
      await restore();
      expect(await prisma.familyDeletionRequest.findFirst()).toMatchObject({ state: "waiting" });
      const before = new Date();
      await replay();
      expect(await runFamilyWaits(() => "made-up")).toEqual({ deleted: 0, ended: 0, failed: 0 });
      expect(await prisma.familyDeletionRequest.findFirst()).toMatchObject({ state: "ended" });
      const kept = await prisma.family.findUniqueOrThrow({ where: { id: f.familyId } });
      expect(kept.membersChangedAt.getTime()).toBeGreaterThanOrEqual(before.getTime());
      // The proof that this row tests something: with the request still open, the same round deletes the family.
      await prisma.familyDeletionRequest.updateMany({ data: { state: "waiting", outcomeAt: null } });
      expect(await runFamilyWaits(() => "made-up")).toEqual({ deleted: 1, ended: 0, failed: 0 });
      expect(await prisma.family.count({ where: { id: f.familyId } })).toBe(0);
      setEmailSender(null);
    });

    // #815: a store doesn't repeat a notice we confirmed, and without the mark nobody asks before the paid time is over.
    it.each((["google_play", "app_store"] as const).flatMap((source) =>
      ([["monthly", 20, true], ["yearly", 360, true], ["yearly, not renewing", 360, false]] as const).map((plan) => [source, ...plan] as const)))(
      "%s: a %s plan that the store ended after the backup ends again, and one that is still paid stays", async (source, _name, days, autoRenews) => {
        const day = 86_400_000;
        const expiresAt = new Date(Date.now() + days * day).toISOString();
        // Apple names the paid period, and says itself that and when it refunded. Google calls a refunded plan expired.
        const started = new Date(Date.now() - day).toISOString();
        const periodOf = (storeRef: string) => (source === "app_store" ? { periodRef: `${storeRef}-period`, periodStart: started } : {});
        const [ended, paid] = [await family(), await family()];
        const bought = (f: Made, storeRef: string) => ({
          familyId: f.familyId, source, productId: "made-up", storeRef, expiresAt, autoRenews, ...periodOf(storeRef),
          effectiveAt: new Date(Date.now() - day).toISOString(), cause: "test",
        });
        await grantEntitlement({ ...bought(ended, "made-up-ended"), state: "active" });
        await grantEntitlement({ ...bought(paid, "made-up-paid"), state: "active" });
        await seal();
        await backup();
        const refundedAt = Date.now();
        await refundEntitlement({ ...bought(ended, "made-up-ended"), effectiveAt: new Date(refundedAt).toISOString() });
        expect((await entitlement(ended.familyId)).plan).toBeNull();
        await seal();
        await restore();
        const asked: string[] = [];
        const answer = async (storeRef: string): Promise<VerifiedPurchase> => {
          asked.push(storeRef);
          const over = storeRef === "made-up-ended";
          return {
            familyIdFromObfuscatedAccountId: null, state: over ? (source === "app_store" ? "refunded" : "expired") : "active", storeRef, productId: "made-up",
            linkedStoreRef: null, expiryTime: over && source === "google_play" ? new Date(refundedAt).toISOString() : expiresAt, autoRenews: over ? false : autoRenews,
            acknowledgementState: "acknowledged", ...periodOf(storeRef), ...(over && source === "app_store" ? { refundedAt } : {}),
          };
        };
        const run = () => runBillingRecheck(
          source === "app_store" ? { app_store: answer } : { google_play: { verifySubscription: answer, acknowledgeSubscription: async () => undefined } },
          () => new Date(), () => undefined);
        // The proof that this row tests something: before the replay the plan is back, and the job asks nothing.
        await run();
        expect(asked).toEqual([]);
        expect((await entitlement(ended.familyId)).plan).toBe("family");
        await replay();
        await run();
        expect(asked.sort()).toEqual(["made-up-ended", "made-up-paid"]);
        expect((await entitlement(ended.familyId)).plan).toBeNull();
        expect((await entitlement(paid.familyId)).plan).toBe("family");
      });

    it.each(["lock", "unlock", "ring", "reset_pin"])("a waiting %s isn't sent again", async (type) => {
      const f = await family();
      await enqueueDeviceCommand(f.device.id, type, type === "reset_pin" ? { pinHash: "made-up" } : {});
      expect(await peekPendingCommands(f.device.id)).toHaveLength(1);
      await seal();
      await backup();
      await restore();
      expect(await peekPendingCommands(f.device.id)).toHaveLength(1); // the backup brings it back
      await replay();
      expect(await peekPendingCommands(f.device.id)).toHaveLength(0);
      const offered = await app.inject({
        method: "GET", url: `/v1/devices/${f.device.id}/commands?ack=1`, headers: deviceHeader(app, { deviceId: f.device.id, childId: f.child.id, familyId: f.familyId }),
      });
      expect([offered.statusCode, offered.json()]).toEqual([200, []]);
      expect(JSON.stringify(await prisma.deviceCommand.findMany())).not.toContain("pinHash");
    });

    it("an SOS a parent closed stays closed, and an open one goes on, once, on two servers", async () => {
      const f = await family();
      const hour = 3_600_000;
      const lostAt = new Date();
      const sos = (minutesBefore: number) => prisma.alert.create({ data: {
        familyId: f.familyId, childId: f.child.id, severity: "critical", category: "sos", title: "Made up", body: "Made up", createdAt: new Date(lostAt.getTime() - minutesBefore * 60_000),
      } });
      const [closed, stillOpen] = [await sos(10), await sos(10), await sos(200)];
      await seal();
      await backup();
      await prisma.alert.update({ where: { id: closed.id }, data: { acknowledged: true } });
      await seal();
      await restore();
      await getRedis().set(`jobs:sos-reminder:${stillOpen.id}:${10 * 60_000}`, "sent before the loss, which the backup doesn't know");
      await replay(lostAt);
      await open(RESTORED);
      const opened = lostAt.getTime() + 3 * hour; // the server was away for three hours
      await prisma.restoreRecordState.update({ where: { id: 1 }, data: { openedAt: new Date(opened) } });
      const [one, two] = await Promise.all([runSosReminderSweep(new Date(opened + 1_000)), runSosReminderSweep(new Date(opened + 1_000))]);
      expect([...one.pushed, ...two.pushed].map((a) => a.alertId)).toEqual([stillOpen.id]);
      expect((await runSosReminderSweep(new Date(opened + 2 * hour))).pushed).toEqual([]); // and it ends as always
    });

    it("a summary, a digest and a silent phone from before the loss are not told twice", async () => {
      const f = await family();
      const lostAt = new Date();
      const window = (endsAt: number, contactKey: string) => prisma.alert.create({ data: {
        familyId: f.familyId, childId: f.child.id, severity: "warning", category: "social_concern", title: "Made up", body: "Made up",
        metadata: {
          app: "made.up", contact: contactKey, contactKey, flaggedCount: 5, pushedCount: 1, summaryPending: true, pushedSeverity: "warning",
          windowStartedAt: new Date(endsAt - 600_000).toISOString(), windowEndsAt: new Date(endsAt).toISOString(),
        },
      } });
      const before = await window(lostAt.getTime() - 60_000, "before");
      const after = await window(lostAt.getTime() + 60_000, "after");
      const blocked = await prisma.alert.create({ data: {
        familyId: f.familyId, childId: f.child.id, severity: "info", category: "app_blocked", title: "Made up", body: "Made up", attemptCount: 4,
        metadata: { blockGroup: { kind: "app", pushedCount: 1, summaryPending: true, summaryDueAt: new Date(lostAt.getTime() - 60_000).toISOString() } },
      } });
      await prisma.digestPrefs.create({ data: { familyId: f.familyId } });
      await prisma.device.update({ where: { id: f.device.id }, data: { status: "online", lastSeen: new Date(lostAt.getTime() - 5 * 60_000) } });
      await seal();
      await backup();
      await restore();
      vi.stubEnv("DIGEST_HOUR", "0"); // due all day, so also at the loss
      try {
        await replay(lostAt);
        expect(await runDigestsDue(lostAt)).toEqual({ attempted: 0, sent: 0 });
      } finally {
        vi.stubEnv("DIGEST_HOUR", undefined as unknown as string);
      }
      const metadata = async (id: string) => (await prisma.alert.findUniqueOrThrow({ where: { id } })).metadata;
      expect(await metadata(before.id)).toMatchObject({ summaryPending: false, pushedCount: 5 });
      expect(await metadata(after.id)).toMatchObject({ summaryPending: true, pushedCount: 1 });
      expect(await metadata(blocked.id)).toMatchObject({ blockGroup: { kind: "app", summaryPending: false, pushedCount: 4 } });
      const later = new Date(lostAt.getTime() + 3 * 3_600_000);
      expect((await runSocialAlertSummarySweep(later)).pushed.map((a) => a.alertId)).toEqual([after.id]);
      await open(RESTORED);
      await prisma.restoreRecordState.update({ where: { id: 1 }, data: { openedAt: later } });
      const silent = async (minutes: number) => (await runDeviceSilenceCheck(new Date(later.getTime() + minutes * 60_000))).alerted;
      expect(await silent(1)).toEqual([]);
      expect(await silent(60)).toEqual([f.device.id]);
      expect(vi.mocked(notifyParentsOfAlert)).toHaveBeenCalled();
    });

    it("recovery codes: none of a parent who used one, all of the others", async () => {
      const [used, other] = [await family({ mfaSecret: "made-up" }), await family({ mfaSecret: "made-up" })];
      for (const f of [used, other]) for (const n of [1, 2]) await prisma.parentMfaRecoveryCode.create({ data: { parentId: f.parent.id, codeHash: `made-up-${n}` } });
      await seal();
      await backup();
      await prisma.parentMfaRecoveryCode.updateMany({ where: { parentId: used.parent.id, codeHash: "made-up-1" }, data: { usedAt: new Date() } });
      await seal();
      await restore();
      await replay();
      expect((await prisma.parentMfaRecoveryCode.findMany()).map((c) => c.parentId)).toEqual([other.parent.id, other.parent.id]);
      expect(await prisma.parent.findUnique({ where: { id: other.parent.id } })).toMatchObject({ mfaEnabled: true });
    });
  });

  describe("what a parent switched off stays off", () => {
    let mails: EmailMessage[];
    beforeEach(() => { mails = []; setEmailSender({ name: "stub", send: async (message) => { mails.push(message); return { ok: true }; } }); });
    afterEach(() => setEmailSender(null));
    const twice = async () => { await replay(); await prisma.restoreRecordState.updateMany({ data: beforeReplay }); await replay(); };
    let beforeReplay: { lastFile: number; lastHash: string };
    const lose = async () => {
      await seal();
      await restore();
      const { lastFile, lastHash } = await state();
      beforeReplay = { lastFile, lastHash };
      await getRedis().flushdb();
    };
    const prefs = (emails: string[], more: object = {}) => ({ dailyEmail: true, weeklyEmail: true, pushEnabled: true, emails, ...more });
    const as = async (f: Made, method: "GET" | "PUT" | "POST" | "PATCH", url: string, payload?: object) => {
      const answer = await app.inject({ method, url, headers: bearer(await signIn(f.parent.email)), payload });
      expect(answer.statusCode, answer.body).toBe(200);
      return answer.json();
    };
    const evening = () => { const day = new Date(Date.now() + 86_400_000); day.setUTCHours(20, 0, 0, 0); return day; };

    it("a digest list the owner shortened never grows again, not by the schedule and not by the button", async () => {
      const outsider = "restore-outsider@example.com";
      for (const before of ["an outsider and both parents", "every parent, by an empty list", "no list at all"]) {
        const f = await family();
        const second = await prisma.parent.create({ data: { familyId: f.familyId, email: `restore-second-${f.familyId}@example.com`, passwordHash, displayName: "Made up", role: "co-parent" } });
        if (before.startsWith("an outsider")) {
          await prisma.digestRecipient.create({ data: { familyId: f.familyId, email: outsider, confirmedAt: new Date() } });
          await prisma.digestPrefs.create({ data: { familyId: f.familyId, emails: [f.parent.email, second.email, outsider] } });
        } else if (before.startsWith("every")) await prisma.digestPrefs.create({ data: { familyId: f.familyId } });
        await seal();
        await backup();
        await as(f, "PUT", "/v1/digests/prefs", prefs([f.parent.email]));
        await lose();
        await twice();

        expect((await runDigestsDue(evening())).sent, before).toBe(0);
        expect(await as(f, "POST", "/v1/digests/send-now", { kind: "weekly" }), before).toMatchObject({ emailed: false, recipients: [], reason: "no_recipients" });
        expect(mails).toEqual([]);
        const shown = await as(f, "GET", "/v1/digests/prefs");
        expect(shown).toMatchObject({ emails: [], recipients: [] });
        expect(shown).not.toHaveProperty("recipientsUnknown");

        // The owner chooses again.
        expect(await as(f, "PUT", "/v1/digests/prefs", prefs([f.parent.email]))).not.toHaveProperty("recipientsUnknown");
        expect((await runDigestsDue(evening())).sent, before).toBeGreaterThan(0);
        expect(new Set(mails.flatMap((m) => m.to)), before).toEqual(new Set([f.parent.email]));
        mails.length = 0;
        await prisma.digestPrefs.deleteMany();
      }
      // Without any choice every parent still gets it.
      const f = await family();
      await as(f, "POST", "/v1/digests/send-now", { kind: "weekly" });
      expect(mails.flatMap((m) => m.to)).toEqual([f.parent.email]);
    });

    it("muted routine alerts stay muted, an SOS and a removed app don't, and the last choice counts", async () => {
      const [changed, first, back] = [await family(), await family(), await family()];
      for (const f of [changed, back]) await prisma.digestPrefs.create({ data: { familyId: f.familyId, emails: [f.parent.email] } });
      for (const f of [changed, first, back]) await prisma.parentPushToken.create({ data: { parentId: f.parent.id, token: `made-up-${f.familyId}`, platform: "android" } });
      await seal();
      await backup();
      for (const f of [changed, first, back]) await as(f, "PUT", "/v1/digests/prefs", prefs([f.parent.email], { pushEnabled: false }));
      await as(back, "PUT", "/v1/digests/prefs", prefs([back.parent.email]));
      await lose();
      await twice();

      const push = await vi.importActual<typeof import("../src/lib/push/notify.js")>("../src/lib/push/notify.js");
      const sent: string[] = [];
      setPushProviders([{ platform: "android", send: async (token: string) => { sent.push(token); return { ok: true }; } } as never]);
      try {
        const alert = (f: Made, category: string) => prisma.alert.create({ data: { familyId: f.familyId, childId: f.child.id, severity: "warning", category, title: "Made up", body: "Made up" } });
        for (const f of [changed, first]) expect(await push.notifyParentsOfAlert(f.familyId, await alert(f, "battery"))).toMatchObject({ skipped: "prefs" });
        expect(await push.notifyParentsOfAlert(back.familyId, await alert(back, "battery"))).not.toMatchObject({ skipped: "prefs" });
        expect(await push.notifyParentsOfAlert(changed.familyId, await alert(changed, "sos"), undefined, { bypassPrefs: true })).not.toMatchObject({ skipped: "prefs" });
        const removed = { ...(await alert(changed, "tamper")), metadata: { type: "app_uninstalled" } };
        expect(await push.notifyParentsOfAlert(changed.familyId, removed)).not.toMatchObject({ skipped: "prefs" });
        expect(sent).toEqual([`made-up-${back.familyId}`, `made-up-${changed.familyId}`, `made-up-${changed.familyId}`]);
      } finally { setPushProviders(null); }
    });

    it("a parent's own alert levels and the apps whose messages aren't checked", async () => {
      const [f, bare] = [await family(), await family()];
      await prisma.ruleSet.create({ data: { ...defaultRuleSetRow(f.child.id), socialMonitoring: { whatsapp: true, tiktok: true }, dailyLimitMinutes: 77 } });
      await seal();
      await backup();
      await prisma.parent.update({ where: { id: f.parent.id }, data: { notificationLevels: { battery: "app_only" } } });
      await as(f, "PATCH", `/v1/rules/${f.child.id}`, { socialMonitoring: { whatsapp: false } });
      await as(bare, "PATCH", `/v1/rules/${bare.child.id}`, { socialMonitoring: { whatsapp: false } });
      const { incomingPreviewRevisions } = await prisma.ruleSet.findUniqueOrThrow({ where: { childId: f.child.id } });
      await lose();
      await twice();
      expect(await prisma.parent.findUnique({ where: { id: f.parent.id } })).toMatchObject({ notificationLevels: { battery: "app_only" } });
      const rules = await prisma.ruleSet.findUniqueOrThrow({ where: { childId: f.child.id } });
      expect(rules).toMatchObject({ dailyLimitMinutes: 77, incomingPreviewRevisions });
      expect(rules.rulesVersion).toBeGreaterThan(1);
      for (const childId of [f.child.id, bare.child.id]) {
        const { socialMonitoring } = await prisma.ruleSet.findUniqueOrThrow({ where: { childId } });
        expect(isSocialMonitoringAppEnabled(socialMonitoring, "whatsapp")).toBe(false);
      }
      expect(isSocialMonitoringAppEnabled(rules.socialMonitoring, "tiktok")).toBe(true);
    });

    it("a phone that signed in as another parent never alerts the first one again", async () => {
      const [first, second, same] = [await family(), await family(), await family()];
      const register = async (f: Made, token: string) => {
        const session = bearer(await signIn(f.parent.email));
        const user = app.jwt.verify<{ sub: string }>(session.authorization.slice("Bearer ".length));
        return (await registerParentPushToken({ user, token, platform: "android", appVersion: "1" }))!;
      };
      const [moved, stayed] = [await register(first, "made-up-shared"), await register(same, "made-up-own")];
      await seal();
      await backup();
      expect((await register(second, "made-up-shared")).id).toBe(moved.id);
      await register(same, "made-up-own");
      await lose();
      expect(bucket.acts().filter((a) => a.kind === "push_token_removed")).toMatchObject([{ subjectId: moved.id, detail: {} }]);
      expect([...bucket.files.values()].join("")).not.toMatch(/made-up-(shared|own)/);
      await twice();

      const push = await vi.importActual<typeof import("../src/lib/push/notify.js")>("../src/lib/push/notify.js");
      const sent: string[] = [];
      setPushProviders([{ platform: "android", send: async (token: string) => { sent.push(token); return { ok: true }; } } as never]);
      try {
        const alertAll = async () => {
          for (const f of [first, second, same]) {
            const alert = await prisma.alert.create({ data: { familyId: f.familyId, childId: f.child.id, severity: "warning", category: "battery", title: "Made up", body: "Made up" } });
            await push.notifyParentsOfAlert(f.familyId, alert);
          }
          return sent.splice(0);
        };
        expect(await alertAll()).toEqual(["made-up-own"]);
        expect(await prisma.parentPushToken.findMany()).toMatchObject([{ id: stayed.id, parentId: same.parent.id }]);
        expect(await register(second, "made-up-shared")).toMatchObject({ parentId: second.parent.id });
        expect(await alertAll()).toEqual(["made-up-shared", "made-up-own"]);
      } finally { setPushProviders(null); }
    });

    it("off, on and off again over three files ends off, and off and on ends on", async () => {
      const [off, on] = [await family(), await family()];
      for (const f of [off, on]) {
        await prisma.digestPrefs.create({ data: { familyId: f.familyId } });
        await prisma.ruleSet.create({ data: { ...defaultRuleSetRow(f.child.id), socialMonitoring: { whatsapp: true } } });
      }
      await seal();
      await backup();
      for (const [f, values] of [[off, [false, true, false]], [on, [false, true]]] as const) {
        for (const value of values) {
          await as(f, "PUT", "/v1/digests/prefs", prefs([f.parent.email], { pushEnabled: value }));
          await as(f, "PATCH", `/v1/rules/${f.child.id}`, { socialMonitoring: { whatsapp: value } });
          await seal();
        }
      }
      await lose();
      await twice();
      for (const [f, value] of [[off, false], [on, true]] as const) {
        expect((await prisma.digestPrefs.findUniqueOrThrow({ where: { familyId: f.familyId } })).pushEnabled).toBe(value);
        const { socialMonitoring } = await prisma.ruleSet.findUniqueOrThrow({ where: { childId: f.child.id } });
        expect(isSocialMonitoringAppEnabled(socialMonitoring, "whatsapp")).toBe(value);
      }
    });

    it("a newer consent without sharing, or with an end, narrows the older one, and never gives anything", async () => {
      const [narrowed, wider, ended, sooner] = [await family(), await family(), await family(), await family()];
      const start = Date.now();
      const day = (n: number) => new Date(start + n * 86_400_000);
      await prisma.consentRecord.updateMany({ where: { childId: wider.child.id }, data: { thirdPartySharing: false } });
      await prisma.consentRecord.updateMany({ where: { childId: sooner.child.id }, data: { expiresAt: day(5) } });
      await seal();
      await backup();
      const give = async (f: Made, more: object) => {
        const answer = await app.inject({
          method: "POST", url: `/v1/family/children/${f.child.id}/consent`, headers: bearer(await signIn(f.parent.email)), payload: { method: "sms_plus", jurisdiction: "AE", ...more },
        });
        expect(answer.statusCode, answer.body).toBe(201);
      };
      await give(narrowed, { thirdPartySharing: false });
      await give(wider, { thirdPartySharing: true });
      await give(ended, { thirdPartySharing: true, expiresAt: day(10).toISOString() });
      await give(sooner, { expiresAt: day(20).toISOString() });
      await lose();
      await twice();
      const now = async (f: Made) => (await checkActiveConsent(f.child.id)).consent;
      expect(await now(narrowed)).toMatchObject({ thirdPartySharing: false, expiresAt: null });
      expect(await now(wider)).toMatchObject({ thirdPartySharing: false, expiresAt: null });
      expect(await now(ended)).toMatchObject({ thirdPartySharing: true, expiresAt: day(10) });
      expect(await now(sooner)).toMatchObject({ expiresAt: day(5) });
    });

    describe("where the age rules hold", () => {
      beforeEach(() => { vi.stubEnv("NODE_ENV", "production"); });
      afterEach(() => { vi.stubEnv("NODE_ENV", "test"); });
      const born = (years: number) => { const day = new Date(); day.setUTCFullYear(day.getUTCFullYear() - years, 0, 1); day.setUTCHours(0, 0, 0, 0); return day; };
      const active = async (f: Made) => (await checkActiveConsent(f.child.id)).active;

      it("protection a parent ended stays ended, by a date of birth or by a time zone, and one that began again goes on", async () => {
        const made = [await family(), await family(), await family(), await family()];
        const [byDate, byZone, again, before] = made;
        for (const f of made) {
          await prisma.child.update({ where: { id: f.child.id }, data: { birthDate: born(11), birthYear: born(11).getUTCFullYear() } });
          await prisma.ruleSet.create({ data: defaultRuleSetRow(f.child.id) });
        }
        const zone = (f: Made, timezone: string) =>
          chooseFamilyTimeZone({ familyId: f.familyId, parentId: f.parent.id, timezone, confirmEndsProtection: true });
        await zone(before, "America/New_York"); // ended in the backup already
        for (const f of [byDate, byZone, again]) expect(await active(f)).toBe(true);
        await seal();
        await backup();
        expect(await updateChildProfile({ childId: byDate.child.id, parentId: byDate.parent.id, data: { birthDate: born(20) }, confirmEndsProtection: true })).toMatchObject({ ok: true });
        await zone(byZone, "America/New_York");
        await zone(again, "America/New_York");
        for (const f of [again, before]) await zone(f, "Asia/Dubai");
        await lose();
        await twice();
        for (const f of [byDate, byZone]) {
          expect(await active(f)).toBe(false);
          expect((await prisma.child.findUniqueOrThrow({ where: { id: f.child.id } })).protectionEndConfirmedBy).toBe(f.parent.id);
        }
        for (const f of [again, before]) {
          expect(await active(f)).toBe(true);
          expect(await prisma.child.findUnique({ where: { id: f.child.id } })).toMatchObject({
            birthDate: born(11), protectionEndConfirmedAt: null, protectionEndConfirmedBy: null, protectionRestartedAt: expect.any(Date),
          });
          expect(await prisma.family.findUnique({ where: { id: f.familyId } })).toMatchObject({ timezone: "Asia/Dubai", timezoneSource: "parent" });
        }
        expect((await prisma.child.findUniqueOrThrow({ where: { id: byZone.child.id } })).birthDate).toEqual(born(11));
        expect((await prisma.ruleSet.findUniqueOrThrow({ where: { childId: before.child.id } })).rulesVersion).toBeGreaterThan(2);
      });

      it("a child whose protection ended long ago and who has turned 13 since keeps the date and stays protected", async () => {
        const [grown, ended] = [await family(), await family()];
        for (const f of [grown, ended]) {
          await prisma.child.update({ where: { id: f.child.id }, data: { birthDate: born(14), birthYear: born(14).getUTCFullYear() } });
          await prisma.ruleSet.create({ data: defaultRuleSetRow(f.child.id) });
        }
        // A date below 13 closed this child in the US and left the mark. The birthday opened the gate, and the mark stays.
        await prisma.family.update({ where: { id: grown.familyId }, data: { region: "US", timezone: "America/New_York", timezoneSource: "parent" } });
        await prisma.child.update({ where: { id: grown.child.id }, data: { protectionEndConfirmedAt: new Date(Date.now() - 400 * 86_400_000), protectionEndConfirmedBy: grown.parent.id } });
        expect(await active(grown)).toBe(true);
        await seal();
        await backup();
        expect(await updateChildProfile({ childId: ended.child.id, parentId: ended.parent.id, data: { birthDate: born(20) }, confirmEndsProtection: true })).toMatchObject({ ok: true });
        await lose();
        await twice();
        expect(await active(ended)).toBe(false);
        expect(await active(grown)).toBe(true);
        expect((await prisma.child.findUniqueOrThrow({ where: { id: grown.child.id } })).birthDate).toEqual(born(14));
      });

      it("a child closed by a time zone and then by a date of birth stays closed when the time zone goes back", async () => {
        const f = await family();
        await prisma.child.update({ where: { id: f.child.id }, data: { birthDate: born(11), birthYear: born(11).getUTCFullYear() } });
        await prisma.ruleSet.create({ data: defaultRuleSetRow(f.child.id) });
        await seal();
        await backup();
        const zone = (timezone: string) => chooseFamilyTimeZone({ familyId: f.familyId, parentId: f.parent.id, timezone, confirmEndsProtection: true });
        await zone("America/New_York");
        expect(await updateChildProfile({ childId: f.child.id, parentId: f.parent.id, data: { birthDate: born(20) }, confirmEndsProtection: true })).toMatchObject({ ok: true });
        await zone("Asia/Dubai");
        expect(await active(f)).toBe(false);
        await lose();
        await twice();
        expect(await active(f)).toBe(false);
        expect(await prisma.family.findUnique({ where: { id: f.familyId } })).toMatchObject({ timezone: "Asia/Dubai" });
      });
    });

    it("a changed contact list, a muted sender and a new date of birth are named for a second look, without who or when", async () => {
      const made = [await family(), await family(), await family(), await family(), await family(), await family()];
      const [contact, firstRules, muted, unmuted, birthday, quiet] = made;
      for (const f of [contact, quiet]) await prisma.ruleSet.create({ data: defaultRuleSetRow(f.child.id) });
      const mute = (f: Made, more: object = {}) => prisma.socialSenderMute.create({
        data: { familyId: f.familyId, childId: f.child.id, senderKey: "made-up-sender", kind: "business", app: "sms", ...more },
      });
      await mute(unmuted);
      await mute(quiet, { expiresAt: new Date(Date.now() - 60_000) });
      await seal();
      await backup();
      for (const f of [contact, firstRules]) await as(f, "PATCH", `/v1/rules/${f.child.id}`, { contactAllowlist: ["+971500000009"] });
      await as(quiet, "PATCH", `/v1/rules/${quiet.child.id}`, { dailyLimitMinutes: 60 });
      for (const app of ["sms", "whatsapp"]) await mute(muted, { app });
      await prisma.socialSenderMute.deleteMany({ where: { childId: { in: [unmuted.child.id, quiet.child.id] } } }); // the quiet one had expired
      await updateChildProfile({ childId: birthday.child.id, parentId: birthday.parent.id, data: { birthDate: new Date("2014-05-06") } });
      await lose();
      checkLookAgainFiles(bucket.files.values());
      await twice();
      expect((await state()).lookAgain).toEqual({
        everybody: false, contacts_changed: [contact.child.id, firstRules.child.id], mutes_changed: [muted.child.id, unmuted.child.id], birth_date_changed: [birthday.child.id],
      });
    });
  });

  describe("the consent for a US child under 13 (#1477)", () => {
    const hash = (n: number) => String(n).repeat(64);
    beforeEach(() => { vi.stubEnv("US_CHILD_CONSENT_ENABLED", "1"); });
    afterEach(() => { vi.stubEnv("US_CHILD_CONSENT_ENABLED", ""); });

    const usChild = { birthDate: new Date(Date.UTC(new Date().getUTCFullYear() - 9, 0, 1)) };
    async function usFamily() {
      const f = await family();
      await prisma.family.update({ where: { id: f.familyId }, data: { region: "US" } });
      await prisma.child.update({ where: { id: f.child.id }, data: usChild });
      return f;
    }
    const sibling = ({ familyId }: Made) => prisma.child.create({ data: { familyId, displayName: "Made up", birthYear: 2015, ...usChild } });
    const agree = (f: Made, childId = f.child.id) => prisma.usChildConsent.create({
      data: { childId, parentId: f.parent.id, noticeVersion: "made-up", noticeHash: hash(0), openedAt: new Date(), noticeEmailedAt: new Date(), agreedAt: new Date() },
    });
    /** What the store's notice and our job leave behind for a real payment that was mailed to the parent. */
    async function pay({ familyId }: Made) {
      const plan = { familyId, source: "google_play", productId: "made.up", storeRefHash: hash(1), periodRefHash: hash(2) };
      const until = new Date(Date.now() + 30 * 86_400_000);
      await prisma.familyPurchase.create({ data: { ...plan, status: "active", expiresAt: until, autoRenews: true, lastVerifiedAt: new Date(), cause: "test" } });
      await prisma.familyCharge.create({ data: { ...plan, verdict: "counts", amount: "4.99", currency: "USD", chargedAt: new Date(), emailedAt: new Date() } });
    }
    const withdraw = async (f: Made, childId = f.child.id) => {
      const answer = await app.inject({ method: "POST", url: `/v1/family/children/${childId}/consent/revoke`, headers: bearer(await signIn(f.parent.email)), payload: {} });
      expect(answer.statusCode, answer.body).toBe(200);
      return answer.json<{ confirmed?: boolean }>();
    };
    const stands = (childId: string) => prisma.consentRecord.count({ where: { childId, method: "store_payment_notice", revokedAt: null } });
    const rows = () => prisma.usChildConsent.findMany({ orderBy: { id: "asc" } });
    const noted = () => bucket.acts().filter((a) => a.kind === "us_consent_withdrawn");
    let fromBackup: { lastFile: number; lastHash: string };
    const lose = async () => {
      await seal();
      await restore();
      const { lastFile, lastHash } = await state();
      fromBackup = { lastFile, lastHash };
      await getRedis().flushdb();
    };
    const again = async () => { await prisma.restoreRecordState.updateMany({ data: fromBackup }); await replay(); };

    // Mutants: no trigger; the step without `id` and `childId`; the time of the replay instead of the withdrawal's.
    it("an agreement withdrawn before the payment came is never completed by a later payment, and the sibling's is", async () => {
      const f = await usFamily();
      const other = await sibling(f);
      const row = await agree(f);
      await agree(f, other.id);
      await seal();
      await backup();
      await withdraw(f);
      await lose();
      const at = bucket.acts().find((a) => a.kind === "us_consent_withdrawn") as unknown as { at: string };
      expect((await prisma.usChildConsent.findUniqueOrThrow({ where: { id: row.id } })).withdrawnAt).toBeNull(); // the backup's agreement
      await replay();
      expect((await prisma.usChildConsent.findUniqueOrThrow({ where: { id: row.id } })).withdrawnAt).toEqual(new Date(at.at));
      await pay(f);
      expect(await completeUsConsents()).toBe(1);
      expect([await stands(f.child.id), await stands(other.id)]).toEqual([0, 1]);
    });

    // Mutants: no trigger; `consent_withdrawn` without its `updateMany`.
    it.each(["before", "after"] as const)("a completed consent withdrawn since ends again with its waiting commands, when the backup is from %s the payment", async (when) => {
      const f = await usFamily();
      const complete = async () => { await pay(f); expect(await completeUsConsents()).toBe(1); };
      await agree(f);
      if (when === "after") await complete();
      await enqueueDeviceCommand(f.device.id, "lock", {});
      await seal();
      await backup();
      if (when === "before") await complete();
      await withdraw(f);
      await lose();
      await replay();
      if (when === "before") await pay(f); // the store tells us again
      expect(await completeUsConsents()).toBe(0);
      expect(await stands(f.child.id)).toBe(0);
      expect(await usConsentStatus(f.child.id)).toEqual({ required: true, available: true, state: "not_started" });
      expect(await peekPendingCommands(f.device.id)).toEqual([]);
    });

    // Mutant: end every agreement of the child instead of the one that was withdrawn.
    it("an agreement given again after the withdrawal stays, from before the backup or after the restore", async () => {
      const [before, after] = [await usFamily(), await usFamily()];
      for (const f of [before, after]) await agree(f);
      await seal();
      await withdraw(before);
      await agree(before);
      await backup();
      await withdraw(after);
      await lose();
      await replay();
      await agree(after);
      const once = await rows();
      await again(); // and a second replay changes nothing
      expect(await rows()).toEqual(once);
      expect(once.filter((r) => r.withdrawnAt === null).map((r) => r.childId).sort()).toEqual([before.child.id, after.child.id].sort());
      await pay(before);
      expect(await completeUsConsents()).toBe(1);
      expect(await stands(before.child.id)).toBe(1);
    });

    // Mutant: `update` or `upsert` instead of `updateMany`.
    it("an act for a child or family that is gone, or that the backup never knew, does nothing", async () => {
      const [f, gone, stays] = [await usFamily(), await usFamily(), await usFamily()];
      for (const one of [f, gone, stays]) await agree(one);
      await seal();
      await backup();
      const newer = await sibling(f);
      await agree(f, newer.id);
      await withdraw(f, newer.id);
      await withdraw(f);
      await eraseChildData(f.child.id, 60);
      await withdraw(gone);
      await eraseFamilyData(gone.familyId);
      await lose();
      expect(noted()).toHaveLength(3);
      for (const run of [replay, again]) {
        await run();
        expect(await rows()).toMatchObject([{ childId: stays.child.id, withdrawnAt: null }]);
      }
    });

    // Mutants: write the act outside the transaction; note another column, such as the parent or the notice; note the
    // agreement as the subject, which `confirmedOutside` doesn't look for.
    it("the act comes with the withdrawal or not at all, holds two ids, and leaves the database once it is outside", async () => {
      const f = await usFamily();
      const row = await agree(f);
      await prisma.consentRecord.deleteMany({ where: { childId: f.child.id } }); // only the agreement is left to withdraw
      await seal();
      const waiting = () => prisma.restoreAct.count({ where: { kind: "us_consent_withdrawn" } });
      await expect(prisma.$transaction(async (tx) => {
        await withdrawUsConsent(tx, f.child.id, new Date());
        throw new Error("cut off");
      })).rejects.toThrow("cut off");
      expect(await waiting()).toBe(0);
      await record.startRestoreRecord({ store: bucket, closed: vi.fn() });
      bucket.down = true;
      expect(await withdraw(f)).toMatchObject({ confirmed: false });
      expect(await waiting()).toBe(1);
      bucket.down = false;
      await seal();
      expect(await waiting()).toBe(0); // as every act: outside, and no longer in the database
      expect(noted().map(({ subjectId, detail }) => ({ subjectId, detail }))).toEqual([{ subjectId: f.child.id, detail: { id: row.id } }]);
      await withdraw(f); // a second tap is no second withdrawal
      await seal();
      expect(noted()).toHaveLength(1);
    });
  });

  it("a child whose parent consented after the backup isn't deleted for the old date, and one who still waits is", async () => {
    const [agreed, waiting, early] = [await family(), await family(), await family()];
    const due = new Date(Date.now() - 60_000);
    for (const f of [agreed, waiting, early]) {
      await prisma.family.update({ where: { id: f.familyId }, data: { region: "US" } });
      await prisma.device.delete({ where: { id: f.device.id } });
      await prisma.child.update({ where: { id: f.child.id }, data: { birthDate: new Date("2020-01-02"), birthYear: 2020, consentDueAt: due } });
    }
    const later = new Date(Date.now() + 86_400_000);
    await prisma.child.update({ where: { id: early.child.id }, data: { consentDueAt: later } });
    await seal();
    await backup();
    await prisma.child.update({ where: { id: agreed.child.id }, data: { consentDueAt: null } });
    await seal();
    const dueOf = async (f: Made) => (await prisma.child.findUnique({ where: { id: f.child.id }, select: { consentDueAt: true } }))?.consentDueAt;
    vi.stubEnv("US_CONSENT_DELETION_ENABLED", "1");
    try {
      await restore();
      expect(await dueOf(agreed)).toEqual(due); // the backup knows nothing of the consent
      await replay();
      expect(await dueOf(early)).toEqual(later);
      await runUnconfirmedChildDeletion();
      expect(await dueOf(agreed)).toBeNull();
      expect(await dueOf(waiting)).toBeUndefined();

      // With a gap nobody knows who consented in it, so nobody is deleted before another 30 days.
      await restore();
      const before = Date.now();
      await replay(new Date(before + 3 * 60_000), { everybody: true });
      await runUnconfirmedChildDeletion();
      expect(await dueOf(agreed)).toBeNull();
      for (const f of [waiting, early]) expect((await dueOf(f))!.getTime()).toBeGreaterThanOrEqual(before + 30 * 86_400_000);
    } finally {
      vi.stubEnv("US_CONSENT_DELETION_ENABLED", undefined as unknown as string);
    }
  });

  it("a gap of more than two minutes needs a decision, and then every parent needs a new password", async () => {
    const [a, b] = [await family(), await family()];
    const session = bearer(await signIn(a.parent.email));
    await seal();
    await backup();
    await restore();
    const lostAt = new Date(Date.now() + 3 * 60_000);
    await expect(replay(lostAt)).rejects.toThrow("--everybody");
    expect(await me(session)).toBe(200); // nothing happened yet
    await replay(lostAt, { everybody: true });
    expect((await state()).lookAgain).toMatchObject({ everybody: true });
    expect(await me(session)).toBe(401);
    for (const f of [a, b]) expect((await signIn(f.parent.email)).statusCode).toBe(401);
    expect(await prisma.mfaResetRequest.count()).toBe(0); // the 24 hours only when asked for
    await replay(new Date(Date.now() + 3 * 60_000), { everybody: true, waitForEverybody: true });
    expect(await prisma.mfaResetRequest.count({ where: { state: "completed" } })).toBe(2);
  });

  describe("a full file doesn't hide the acts that still wait", () => {
    const T0 = Date.parse("2026-12-28T08:00:00Z");
    const at = (seconds: number) => new Date(T0 + seconds * 1000);
    const wait = (count: number) => prisma.restoreAct.createMany({
      data: Array.from({ length: count }, (_, i) => ({ kind: "token_revoked", subjectId: `made-up-${i}`, detail: { expiresAt: at(9999) }, at: at(10) })),
    });
    const sealAt = (seconds: number) => record.sealNextFile(bucket, () => at(seconds));
    const plan = (seconds: number) => readReplayPlan(bucket, at(seconds));

    it("a server that stopped after the first of two files left a gap from the last complete moment", async () => {
      await sealAt(0);
      await backup();
      await wait(1001);
      expect(await sealAt(300)).toBe(1000);
      const died = new Map(bucket.files);
      await copy(LIVE, KEPT);

      await restore();
      expect(await plan(301)).toMatchObject({ completeTo: at(0), uncoveredMs: 301_000 });
      const { acts } = await plan(301);
      expect(acts).toHaveLength(1000);
      await expect(replay(at(301))).rejects.toThrow("301 seconds before the loss");

      // The lost server's database, had it only restarted: it counts from before until nothing waits.
      await copy(KEPT, LIVE);
      bucket.files = new Map(died);
      await wait(1000);
      expect(await sealAt(302)).toBe(1000);
      expect(await plan(303)).toMatchObject({ completeTo: at(0) });
      expect(await sealAt(304)).toBe(1);
      expect(await plan(305)).toMatchObject({ completeTo: at(304), uncoveredMs: 1_000 });
      await restore();
      expect(await plan(305)).toMatchObject({ completeTo: at(304), uncoveredMs: 1_000 });
      expect((await plan(305)).acts).toHaveLength(2001);
    });

    it("exactly one full file is complete, and an act that comes while the file is on its way isn't in it", async () => {
      await sealAt(0);
      await backup();
      await wait(1000);
      let clock = 300;
      bucket.afterPut = () => { clock = 390; };
      expect(await record.sealNextFile(bucket, () => at(clock))).toBe(1000);
      bucket.afterPut = null;
      expect(await plan(391)).toMatchObject({ completeTo: at(300), uncoveredMs: 91_000 });
      await restore();
      expect(await plan(391)).toMatchObject({ completeTo: at(300), uncoveredMs: 91_000 });
    });

    it("counts from before the question for the waiting acts, not from after it", async () => {
      await sealAt(0);
      const real = prisma.$transaction.bind(prisma);
      let clock = 100;
      const slow = vi.spyOn(prisma, "$transaction").mockImplementation(((run: (tx: Prisma.TransactionClient) => Promise<unknown>, options: object) => real(async (tx) => run(new Proxy(tx, {
        get: (target, key) => key !== "restoreAct" ? Reflect.get(target, key) : { ...target.restoreAct, findMany: async (args: object) => { const rows = await target.restoreAct.findMany(args); clock = 170; return rows; } },
      })), options)) as never);
      try { expect(await record.sealNextFile(bucket, () => at(clock))).toBe(0); } finally { slow.mockRestore(); }
      expect(await plan(171)).toMatchObject({ completeTo: at(100) });
    });

    it("a record that was never complete says so, also to a database without any file", async () => {
      await backup();
      await wait(1001);
      expect(await sealAt(5)).toBe(1000);
      expect(await plan(6)).toMatchObject({ completeTo: null, uncoveredMs: Infinity });
      await restore();
      expect(await plan(6)).toMatchObject({ completeTo: null, uncoveredMs: Infinity });
      await expect(replay(at(6))).rejects.toThrow("it was never complete");
    });
  });

  it("does nothing when the number of acts isn't the one a person agreed to", async () => {
    const f = await family();
    await seal();
    await backup();
    await eraseFamilyData(f.familyId);
    await seal();
    await restore();
    const { acts } = await readReplayPlan(bucket, new Date());
    await expect(replay(new Date(), { acts: acts.length - 1 })).rejects.toThrow(`${acts.length} acts are waiting`);
    expect(await prisma.family.count()).toBe(1);
  });

  describe("a copy of the live database", () => {
    const copyEnv = { ...process.env, DATABASE_URL: urlOf(`${LIVE}_elsewhere`) };

    it("a restored database at another address opens after the replay, and jobs know since when", async () => {
      await seal();
      await backup();
      await restore();
      await replay(new Date(), { env: copyEnv });
      await expect(open(RESTORED)).rejects.toThrow("this database is a copy"); // the old address
      expect(await record.recentRestore()).toBeNull();
      await open({ ...copyEnv, RESTORE_ID: RESTORE });
      const first = await record.recentRestore();
      expect(first).toEqual({ lostAt: expect.any(Date), openedAt: expect.any(Date) });
      await open({ ...copyEnv, RESTORE_ID: RESTORE }); // the second server
      expect(await record.recentRestore()).toEqual(first);
      expect(await record.recentRestore(new Date(Date.now() + 25 * 3_600_000))).toBeNull();
    });

    it("doesn't open with the live bucket", async () => {
      await seal();
      await expect(open(copyEnv)).rejects.toThrow("this database is a copy");
      await expect(open({ ...process.env, DATABASE_URL: liveUrl.replace("127.0.0.1", "restored.example") })).rejects.toThrow("this database is a copy");
      await acceptNewHome(copyEnv); // moved on purpose
      await open(copyEnv);
    });

    it("never writes into another bucket, and gets an empty one of its own only by hand", async () => {
      await prisma.device.delete({ where: { id: (await family()).device.id } });
      await seal();
      await open();
      const other = new Bucket("rehearsal");
      const refused = "belongs to another record";
      await expect(record.sealNextFile(other)).rejects.toThrow(refused);
      await expect(record.openRestoreRecord(other, copyEnv)).rejects.toThrow(refused);
      await expect(readReplayPlan(other, new Date())).rejects.toThrow(refused);
      await expect(ignoreForeignFiles(other, 1, 1)).rejects.toThrow(refused);
      expect(other.files.size).toBe(0);
      await beginNewRecord(other, "");
      await record.openRestoreRecord(other, copyEnv);
      await record.sealNextFile(other);
      expect(other.files.size).toBe(1);
      await expect(record.sealNextFile(bucket)).rejects.toThrow(refused);
    });

    it("that wrote into it all the same closes the live server with a clear word, and the way back doesn't do its acts", async () => {
      const [f, own] = [await family(), await family()];
      await seal();
      await backup();
      const live = await state();
      // The copy with the same past: it deletes a family and writes one file.
      await acceptNewHome(copyEnv);
      await eraseFamilyData(f.familyId);
      await record.sealNextFile(bucket);
      const foreign = (await state()).lastFile;
      expect(foreign).toBe(live.lastFile + 1);
      await restore(); // here: back to the live one, which knows nothing of it
      await prisma.device.delete({ where: { id: own.device.id } });
      await expect(record.sealNextFile(bucket)).rejects.toThrow("was written by ANOTHER database");
      await expect(open()).rejects.toThrow("was written by ANOTHER database");

      await expect(ignoreForeignFiles(bucket, foreign, foreign + 1)).rejects.toThrow("doesn't know are");
      const put = bucket.putOnce.bind(bucket);
      bucket.putOnce = async (...args) => { await put(...args); throw new Error("the answer got lost"); };
      await expect(ignoreForeignFiles(bucket, foreign, foreign)).rejects.toThrow("the answer got lost");
      bucket.putOnce = put;
      await ignoreForeignFiles(bucket, foreign, foreign);
      await open();
      await seal();
      expect(bucket.acts().map((a) => a.subjectId)).toContain(own.device.id);
      expect(await prisma.family.count()).toBe(2);

      await restore(); // and now a real one
      const plan = await replay();
      expect(plan.acts.map((a) => a.kind)).toEqual(["device_removed"]);
      expect(await prisma.family.count()).toBe(2);
      expect(await prisma.device.count({ where: { id: own.device.id } })).toBe(0);
      await open(RESTORED);
    });

    it("this database's own files can't be ignored", async () => {
      const f = await family();
      await seal();
      await backup();
      await eraseFamilyData(f.familyId);
      await seal();
      const { lastFile } = await state();
      await restore();
      await expect(ignoreForeignFiles(bucket, lastFile, lastFile)).rejects.toThrow("written by this database itself");
    });
  });

  it("a deletion says whether it is outside, and never waits long for it", async () => {
    const [a, b, c] = [await family(), await family(), await family()];
    const remove = async (f: Made) => {
      const answer = await app.inject({
        method: "DELETE", url: `/v1/family/children/${f.child.id}`, headers: bearer(await signIn(f.parent.email)), payload: { password: PASSWORD },
      });
      expect(answer.statusCode).toBe(200);
      return (answer.json() as { confirmed?: boolean }).confirmed;
    };
    expect(await remove(a)).toBeUndefined(); // no record on this server
    await record.startRestoreRecord({ store: bucket, closed: vi.fn() });
    expect(await remove(b)).toBe(true);
    expect(bucket.acts().map((act) => act.subjectId)).toContain(b.child.id);
    bucket.putOnce = () => new Promise(() => undefined); // an answer that never comes
    const start = Date.now();
    expect(await remove(c)).toBe(false);
    expect(Date.now() - start).toBeLessThan(5_000);
    expect(await prisma.child.count({ where: { id: c.child.id } })).toBe(0); // deleted at once all the same
  });

  it("the real server and the real command, with a bucket over HTTP", async () => {
    const f = await family();
    await seal();
    await backup();
    await eraseFamilyData(f.familyId);
    await seal();
    await seal();
    for (let i = 0; i < 3; i++) { await prisma.revokedToken.create({ data: { jti: newJti(), parentId: f.parent.id, expiresAt: new Date() } }); await seal(); }
    await restore();
    const http = bucketOverHttp(bucket);
    await new Promise<void>((resolve) => { http.listen(0, "127.0.0.1", resolve); });
    const endpoint = `http://127.0.0.1:${(http.address() as AddressInfo).port}`;
    const env: NodeJS.ProcessEnv = {
      ...process.env, NODE_ENV: "test", DATABASE_URL: liveUrl, JWT_SECRET: "made-up-secret-for-the-restore-tests-only", JOBS_ENABLED: "0", SKIP_PRISMA_SYNC_CHECK: "1", PORT: "0",
      RESTORE_RECORD_BUCKET: "made-up-bucket", AWS_ENDPOINT_URL_S3: endpoint, AWS_REGION: "eu-central-1", AWS_ACCESS_KEY_ID: "made-up", AWS_SECRET_ACCESS_KEY: "made-up", RESTORE_ID: RESTORE,
    };
    const run = async (args: string[], more: NodeJS.ProcessEnv = {}) => {
      try {
        const { stdout } = await promisify(execFile)(process.execPath, ["--import", "tsx", ...args], {
          cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...env, ...more }, timeout: 60_000,
        });
        return { code: 0, out: stdout };
      } catch (err) {
        const { code, stdout, stderr } = err as { code: number; stdout: string; stderr: string };
        return { code, out: stdout + stderr };
      }
    };
    const command = "src/scripts/restore-replay.ts";
    const lost = ["--lost-at", new Date().toISOString()];
    try {
      for (const more of [{}, { RESTORE_ID: "" }]) {
        const server = await run(["src/server.ts"], more);
        expect(server.code).toBe(1);
        expect(server.out).toContain("[restore-record] closed: restore record:");
        expect(server.out).not.toMatch(/listening (at|on)/i); // a log line about another test's message has "listening":false
      }
      expect((await run([command, "replay", "--lost-at", "2026-12-31T08:15:00", "--by", "test"])).out).toContain("usage:");
      expect((await run([command, "check", ...lost], { RESTORE_ID: "" })).out).toContain("RESTORE_ID isn't set");
      expect((await run([command, "replay", ...lost, "--acts", "1"])).out).toContain("--by <who runs this>");
      expect((await run([command, "replay", ...lost, "--acts", "1", "--by", "test"])).out).toContain("acts are waiting, not 1");
      const checked = await run([command, "check", ...lost]);
      expect(checked, checked.out).toMatchObject({ code: 0 });
      expect(checked.out).toContain('"family_deleted":1');
      expect(checked.out).toContain("the age rules DO NOT apply here");
      expect((await run([command, "check", ...lost], { NODE_ENV: "production" })).out).toContain("the age rules apply here");
      expect((await run([command, "check", ...lost], { NODE_ENV: "production", OSRA_DEPLOYMENT_SCOPE: "staging" })).out).toContain("DO NOT apply");
      expect(await prisma.family.count({ where: { id: f.familyId } })).toBe(1);
      const acts = /"acts":(\d+)/.exec(checked.out)![1];
      const replayed = await run([command, "replay", ...lost, "--acts", acts, "--by", "test"]);
      expect(replayed, replayed.out).toMatchObject({ code: 0 });
      expect(await prisma.family.count({ where: { id: f.familyId } })).toBe(0);

      const away = await run(["src/server.ts"], { AWS_ENDPOINT_URL_S3: "http://127.0.0.1:9" });
      expect(away.code).toBe(1);
      expect(away.out).toMatch(/restore_record_late, restore record: /); // both alarms listen for these words

      const store = s3RestoreRecordStore("made-up-bucket", new S3Client({
        endpoint, forcePathStyle: true, region: "eu-central-1", credentials: { accessKeyId: "made-up", secretAccessKey: "made-up" },
      }));
      await record.openRestoreRecord(store, RESTORED);
      expect(await store.listAfter(0)).toEqual([...bucket.files.keys()]);
      expect(await store.get(999)).toBeNull();
      expect(await store.putOnce(1, "something else")).toBe("exists");
      expect(bucket.files.get(1)).not.toBe("something else");
    } finally {
      http.closeAllConnections();
      http.close();
    }
  }, 180_000);

  it("every column of every table has an answer in the list, and every kind of act in it has a trigger there", async () => {
    const words = (of: Record<string, string> | undefined) => Object.values(of ?? {}).flatMap((columns) => columns.split(" "));
    const listed = Object.entries(RESTORE_INVENTORY).flatMap(([table, { recorded, safe, notCovered, fact }]) =>
      [...words(recorded), ...words(safe), ...words(notCovered), ...(fact?.split(" ") ?? [])].map((column) => `${table}.${column}`));
    const { models } = Prisma.dmmf.datamodel;
    expect(listed.sort()).toEqual(models.flatMap((m) => m.fields.filter((f) => f.kind !== "object").map((f) => `${m.name}.${f.name}`)).sort());

    const named = Object.entries(RESTORE_INVENTORY).flatMap(([table, { recorded }]) => Object.keys(recorded ?? {}).map((kind) => `${table} ${kind}`));
    const triggers = await prisma.$queryRaw<Array<{ table: string; definition: string }>>`
      SELECT c.relname AS "table", pg_get_triggerdef(t.oid) AS "definition" FROM pg_trigger t
      JOIN pg_class c ON c.oid = t.tgrelid JOIN pg_proc p ON p.oid = t.tgfoid WHERE p.proname = 'osra_note_act'`;
    const noted = triggers.map(({ table, definition }) =>
      `${models.find((m) => (m.dbName ?? m.name) === table)!.name} ${/osra_note_act"?\('(\w+)'/.exec(definition)![1]}`);
    // Done again through another table's act.
    const elsewhere = ["Child birth_date_changed", "DigestRecipient digest_recipients_fewer", "TrainingFeedbackSample parent_consent_withdrawn", "TrainingFeedbackSample vote_withdrawn"];
    expect(named.filter((n) => !noted.includes(n)).sort()).toEqual(elsewhere);
    expect([...new Set(named.map((n) => n.split(" ")[1]))].sort()).toEqual([...REPLAYED_KINDS].sort());
  });

  it("does nothing without a bucket but delete old rows, and stays closed when all files are gone", async () => {
    await prisma.restoreAct.createMany({
      data: [22, 20].map((days) => ({ kind: "device_removed", subjectId: `${days} days`, at: new Date(Date.now() - days * 86_400_000) })),
    });
    await record.startRestoreRecord({ env: {} });
    record.stopRestoreRecord();
    await vi.waitFor(async () => expect((await prisma.restoreAct.findMany()).map((a) => a.subjectId)).toEqual(["20 days"]));
    await seal();
    bucket.files.clear();
    await expect(open()).rejects.toThrow("missing or different");
    await beginNewRecord(bucket, "");
    await open();
    await seal();
    await expect(beginNewRecord(bucket, "")).rejects.toThrow("still there");
  });

  it("does every kind of act again, holds no personal data, and leaves what came after an act in the backup", async () => {
    const f = await family({ mfaSecret: "made-up-secret" });
    const { familyId, parent, child } = f;
    const other = await family();
    const gone = await family();
    const p = { parentId: parent.id };
    const birthDate = new Date("2015-01-02");
    await prisma.child.update({ where: { id: child.id }, data: { birthDate } });
    await prisma.child.update({ where: { id: other.child.id }, data: { consentDueAt: new Date() } });
    const coParent = await prisma.parent.create({ data: { familyId, email: "restore-leaver@example.com", passwordHash, displayName: "Made up", role: "co-parent" } });
    const mover = await prisma.parent.create({ data: { familyId: gone.familyId, email: "restore-mover@example.com", passwordHash, displayName: "Made up" } });
    const codes = await Promise.all([1, 2].map((n) => prisma.parentMfaRecoveryCode.create({ data: { ...p, codeHash: `made-up-${n}` } })));
    const push = await prisma.parentPushToken.create({ data: { ...p, token: "made-up-push", platform: "android" } });
    const reset = await prisma.mfaResetRequest.create({ data: { ...p, familyId } });
    const invite = await prisma.familyInvite.create({ data: { familyId, email: "restore-invited@example.com" } });
    const granted = { purpose: "ai_improvement", textVersion: "1", locale: "en", textHash: "0".repeat(64), surface: "test" };
    await prisma.parentConsentEvent.create({ data: { ...p, ...granted, action: "granted" } });
    const event = await prisma.socialEvent.create({ data: { childId: child.id, app: "made.up" } });
    await prisma.socialEventFeedback.create({ data: { ...p, socialEventId: event.id, verdict: "not_concerning" } });
    await prisma.trainingFeedbackSample.create({
      data: { ...p, socialEventId: event.id, childId: child.id, familyId, verdict: "not_concerning", messageCipher: "made-up", app: "made.up", consentTextVersion: "1" },
    });
    const help = await prisma.helpRequest.create({
      data: { familyId, childId: child.id, deviceId: f.device.id, clientRequestId: "made-up", messageEncrypted: "made-up", recipientIds: [parent.id] },
    });
    const place = await prisma.geofence.create({ data: { childId: child.id, label: "Made up", lat: 1, lng: 1, radiusM: 100 } });
    await prisma.digestPrefs.create({ data: { familyId, emails: ["restore-digest@example.com"] } });
    await prisma.digestRecipient.create({ data: { familyId, email: "restore-digest@example.com" } });
    await prisma.parent.update({ where: { id: other.parent.id }, data: { phoneNumber: "+971500000001", phoneVerifiedAt: new Date() } });
    const sos = await prisma.alert.create({ data: { familyId, childId: child.id, severity: "critical", category: "sos", title: "Made up", body: "Made up" } });
    await prisma.usChildConsent.create({
      data: { childId: child.id, parentId: parent.id, noticeVersion: "made-up", noticeHash: "0".repeat(64), openedAt: new Date(), agreedAt: new Date() },
    });
    await seal();
    // In the backup but not copied yet: withdrawn and given again. The replay must leave the new consent alone.
    await prisma.consentRecord.updateMany({ where: { childId: other.child.id }, data: { revokedAt: new Date() } });
    await prisma.consentRecord.create({ data: { childId: other.child.id, parentId: other.parent.id, method: "sms_plus", jurisdiction: "AE" } });
    await backup();

    const jti = newJti();
    await revokeTokenOnce(jti, parent.id);
    await prisma.family.update({ where: { id: familyId }, data: { incomingPreviewsEnabled: false } });
    await prisma.parentMfaRecoveryCode.update({ where: { id: codes[0].id }, data: { usedAt: new Date() } });
    await prisma.parentPushToken.delete({ where: { id: push.id } });
    await prisma.mfaResetRequest.update({ where: { id: reset.id }, data: { state: "cancelled", outcomeAt: new Date() } });
    await prisma.familyInvite.update({ where: { id: invite.id }, data: { status: "revoked" } });
    await prisma.parentConsentEvent.create({ data: { ...p, ...granted, action: "withdrawn" } });
    await prisma.socialEventFeedback.deleteMany({ where: { socialEventId: event.id } });
    await prisma.helpRequest.delete({ where: { id: help.id } });
    await prisma.geofence.delete({ where: { id: place.id } });
    await prisma.digestPrefs.update({ where: { familyId }, data: { dailyEmail: false, emails: [] } });
    await prisma.digestPrefs.create({ data: { familyId: other.familyId, weeklyEmail: false } });
    await prisma.digestPrefs.update({ where: { familyId: other.familyId }, data: { pushEnabled: false } });
    await prisma.parent.update({ where: { id: other.parent.id }, data: { phoneNumber: "+971500000002" } });
    await prisma.alert.update({ where: { id: sos.id }, data: { acknowledged: true } });
    await prisma.family.update({ where: { id: other.familyId }, data: { timezone: "Asia/Dubai", timezoneSource: "parent" } });
    await prisma.consentRecord.create({ data: { childId: other.child.id, parentId: other.parent.id, method: "sms_plus", jurisdiction: "AE", grantedAt: new Date(0) } });
    await updateChildProfile({ childId: other.child.id, parentId: other.parent.id, data: { birthDate: new Date("2015-05-06") } });
    await prisma.socialSenderMute.create({ data: { familyId: other.familyId, childId: other.child.id, senderKey: "made-up-sender", kind: "business", app: "sms" } });
    await prisma.ruleSet.create({ data: { ...defaultRuleSetRow(other.child.id), contactAllowlist: ["+971500000009"] } });
    await prisma.child.update({ where: { id: other.child.id }, data: { protectionEndConfirmedAt: new Date() } });
    await prisma.child.update({ where: { id: other.child.id }, data: { protectionEndConfirmedAt: null } });
    await prisma.child.update({ where: { id: other.child.id }, data: { consentDueAt: null } });
    await prisma.parent.update({ where: { id: parent.id }, data: { notificationLevels: { battery: "quiet" } } });
    await prisma.ruleSet.create({ data: { ...defaultRuleSetRow(child.id), socialMonitoring: { whatsapp: false } } });
    await prisma.parent.update({ where: { id: parent.id }, data: { mfaSecret: "made-up-other-secret" } });
    await prisma.parent.update({ where: { id: parent.id }, data: { passwordHash: "made-up-other-hash" } });
    await invalidateSessionsBefore(parent.id);
    await prisma.consentRecord.updateMany({ where: { childId: child.id }, data: { revokedAt: new Date() } });
    await prisma.device.delete({ where: { id: f.device.id } });
    await prisma.usChildConsent.updateMany({ where: { childId: child.id }, data: { withdrawnAt: new Date() } });
    await prisma.child.update({ where: { id: child.id }, data: { protectionEndConfirmedAt: new Date(), protectionEndConfirmedBy: parent.id } });
    await eraseParentAccount(coParent);
    const newer = await prisma.family.create({ data: { name: "Made up", region: "AE" } });
    await prisma.parent.update({ where: { id: mover.id }, data: { familyId: newer.id, role: "co-parent" } });
    await eraseFamilyData(gone.familyId);
    await seal();

    const text = [...bucket.files.values()].join("\n");
    expect(text).not.toMatch(/example\.com|made-up|Made up|argon2|\+971/);
    expect([...new Set(bucket.acts().map((a) => a.kind))].sort()).toEqual([...REPLAYED_KINDS].sort());

    const version = (await prisma.parent.findUniqueOrThrow({ where: { id: parent.id } })).sessionVersion;
    await restore();
    await getRedis().flushdb();
    await replay();

    const after = await prisma.parent.findUniqueOrThrow({ where: { id: parent.id } });
    expect(after).toMatchObject({ mfaEnabled: false, mfaSecret: null, mfaSmsEnabled: false });
    expect(after.sessionVersion).toBeGreaterThanOrEqual(version);
    expect(await argon2.verify(after.passwordHash, PASSWORD)).toBe(false);
    expect(await isParentSessionLive({ sub: parent.id, jti, sv: after.sessionVersion, iat: Math.floor(Date.now() / 1000) })).toBe(false);
    expect((await prisma.family.findUniqueOrThrow({ where: { id: familyId } })).incomingPreviewsEnabled).toBe(false);
    const counts = {
      codes: await prisma.parentMfaRecoveryCode.count({ where: p }),
      push: await prisma.parentPushToken.count({ where: p }),
      openResets: await prisma.mfaResetRequest.count({ where: { ...p, outcomeAt: null } }),
      openInvites: await prisma.familyInvite.count({ where: { familyId, status: "pending" } }),
      votes: await prisma.socialEventFeedback.count({ where: p }),
      training: await prisma.trainingFeedbackSample.count({ where: p }),
      help: await prisma.helpRequest.count({ where: { familyId } }),
      places: await prisma.geofence.count({ where: { childId: child.id } }),
      openConsents: await prisma.consentRecord.count({ where: { childId: child.id, revokedAt: null } }),
      openAgreements: await prisma.usChildConsent.count({ where: { childId: child.id, withdrawnAt: null } }),
      devices: await prisma.device.count({ where: { childId: child.id } }),
      coParent: await prisma.parent.count({ where: { id: coParent.id } }),
      deletedFamily: await prisma.family.count({ where: { id: gone.familyId } }),
      recipients: await prisma.digestRecipient.count({ where: { familyId } }),
    };
    expect(counts).toEqual(Object.fromEntries(Object.keys(counts).map((k) => [k, 0])));
    expect(await prisma.child.findUnique({ where: { id: child.id } })).toMatchObject({
      protectionEndConfirmedAt: expect.any(Date), protectionEndConfirmedBy: parent.id, birthDate, // no age rules on a test server
    });
    const newest = await prisma.parentConsentEvent.findFirstOrThrow({ where: p, orderBy: { createdAt: "desc" } });
    expect(newest.action).toBe("withdrawn");
    expect(await prisma.digestPrefs.findUnique({ where: { familyId } })).toMatchObject({ dailyEmail: false, weeklyEmail: true, emails: [], recipientsUnknown: true });
    expect(await prisma.digestPrefs.findUnique({ where: { familyId: other.familyId } })).toMatchObject({ dailyEmail: true, weeklyEmail: false, pushEnabled: false, recipientsUnknown: false });
    expect(await prisma.parent.findUnique({ where: { id: other.parent.id } })).toMatchObject({ phoneNumber: null, phoneVerifiedAt: null });
    expect((await prisma.alert.findUniqueOrThrow({ where: { id: sos.id } })).acknowledged).toBe(true);
    // The wait of #2397 asks for a completed reset.
    expect(await prisma.mfaResetRequest.count({ where: { ...p, state: "completed", completedAt: { gt: new Date(Date.now() - 60_000) } } })).toBe(1);
    expect(await prisma.mfaResetRequest.count({ where: { parentId: other.parent.id } })).toBe(0);
    // The parent who had left the deleted family is still there, in a family of their own.
    expect(await prisma.parent.findUnique({ where: { id: mover.id } })).toMatchObject({ familyId: newer.id, role: "owner" });
    expect(await prisma.consentRecord.count({ where: { childId: other.child.id, revokedAt: null } })).toBe(1);
  });

  it("names the files so that they sort in order", () => {
    expect(fileKey(9) < fileKey(10)).toBe(true);
  });

  it("reads the plan without changing anything", async () => {
    const f = await family();
    await seal();
    await backup();
    await eraseFamilyData(f.familyId);
    await seal();
    await restore();
    const before = await state();
    expect((await readReplayPlan(bucket, new Date())).acts.map((a) => a.kind)).toContain("family_deleted");
    expect(await state()).toEqual(before);
    expect(await prisma.family.count({ where: { id: f.familyId } })).toBe(1);
  });
});
