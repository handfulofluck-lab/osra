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
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { deviceHeader } from "./helpers.js";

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
  ...(await original<object>()), wakeDeviceDetached: vi.fn(), wakeRevokedDeviceDetached: vi.fn(),
}));
if (redisUrl) {
  // A Redis database of its own, because these tests empty it.
  const own = new URL(redisUrl);
  own.pathname = "/9";
  vi.stubEnv("REDIS_URL", own.toString());
}

const { prisma } = await import("../src/db.js");
const { getRedis } = await import("../src/redis.js");
const record = await import("../src/lib/restoreRecord.js");
const { REPLAYED_KINDS, beginNewRecord, readReplayPlan, replayRestoreRecord } = await import("../src/lib/restoreReplay.js");
const { fileKey, s3RestoreRecordStore } = await import("../src/lib/restoreRecordStore.js");
const { eraseFamilyData, eraseParentAccount } = await import("../src/lib/accountDeletion.js");
const { invalidateSessionsBefore, isParentSessionLive, newJti, revokeTokenOnce } = await import("../src/lib/sessions.js");
const { deviceVerdict } = await import("../src/lib/deviceRevocation.js");
const { sessionGuardHook } = await import("../src/middleware/sessionGuard.js");
const { authRoutes } = await import("../src/routes/auth.js");
const { deviceRoutes } = await import("../src/routes/devices.js");
const { familyRoutes } = await import("../src/routes/family.js");
type Store = import("../src/lib/restoreRecordStore.js").RestoreRecordStore;
type ActRow = { kind: string; subjectId: string; detail: Record<string, unknown> };

afterAll(() => { if (redisUrl) getRedis().disconnect(); });

/** The bucket: outside the database, so a restore doesn't touch it. */
class Bucket implements Store {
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
  const replay = (lostAt = new Date()) => replayRestoreRecord(bucket, { lostAt, restoreId: RESTORE });
  const state = () => prisma.restoreRecordState.findUniqueOrThrow({ where: { id: 1 } });

  beforeAll(async () => {
    admin = new PrismaClient({ datasources: { db: { url: databaseUrl! } } });
    for (const name of [LIVE, BACKUP, EMPTY]) await drop(name);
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
    await app.ready();
  }, 120_000);

  beforeEach(async () => {
    await copy(EMPTY, LIVE);
    bucket = new Bucket();
    await record.openRestoreRecord(bucket);
  }, 60_000);

  afterEach(() => { record.stopRestoreRecord(); });

  afterAll(async () => {
    await app?.close();
    await prisma.$disconnect();
    for (const name of [LIVE, BACKUP, EMPTY]) await drop(name).catch(() => undefined);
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
    await prisma.consentRecord.create({ data: { childId: child.id, parentId: parent.id, method: "sms_plus", jurisdiction: "AE" } });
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
      await expect(record.openRestoreRecord(bucket)).rejects.toThrow(record.DatabaseWasRestored);

      await replay();
      await record.openRestoreRecord(bucket, RESTORE);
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
      await expect(record.openRestoreRecord(bucket)).rejects.toThrow(record.DatabaseWasRestored);
      await expect(record.openRestoreRecord(bucket, RESTORE)).rejects.toThrow(record.DatabaseWasRestored);

      await replay();
      expect(await prisma.family.count()).toBe(0);
      await record.openRestoreRecord(bucket, RESTORE);
      await replay(); // once more changes nothing
      await record.openRestoreRecord(bucket, RESTORE);
      // The replay's own acts are recorded too, so a second restore is covered as well.
      await seal();
      await record.openRestoreRecord(bucket, RESTORE);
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
        await expect(record.openRestoreRecord(bucket)).rejects.toThrow();
        expect(await prisma.family.count({ where: { id: f.familyId } })).toBe(1);
        expect((await state()).lastFile).toBe(known);
      };
      await refused(() => bucket.files.delete(known + 1), /is missing/);
      await refused(() => bucket.files.delete(known + 2), /is missing/);
      await refused(() => bucket.files.set(known + 2, whole.get(known + 2)!.slice(0, -4)), /can't be read/);
      await refused(() => bucket.files.set(known + 2, whole.get(known + 2)!.replace(/"token_revoked"/, '"previews_off"')), /doesn't follow/);
      await refused(() => bucket.files.set(last, whole.get(last)!.replace(/"family_deleted"/, '"something_new"')), /no step for "something_new"/);
      await refused(() => undefined, /it ends at/, new Date(Date.now() + 7 * 60_000));
      bucket.files = whole;
      bucket.down = true;
      await expect(replay()).rejects.toThrow("the bucket doesn't answer");
      await expect(record.openRestoreRecord(bucket)).rejects.toThrow("the bucket doesn't answer");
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
      await record.openRestoreRecord(bucket); // the files alone show nothing
      await expect(record.openRestoreRecord(bucket, RESTORE)).rejects.toThrow("RESTORE_ID");
      const plan = await replay(lostAt);
      expect(plan.uncoveredMs).toBe(lostAt.getTime() - plan.sealedAt.getTime()); // the gap is named, not hidden
      expect(plan.uncoveredMs).toBeGreaterThanOrEqual(3_000);
      await record.openRestoreRecord(bucket, RESTORE);
      await restore(); // the next restore brings back a database without the word
      await expect(record.openRestoreRecord(bucket, RESTORE)).rejects.toThrow(record.DatabaseWasRestored);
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
      await record.openRestoreRecord(bucket);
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
      await record.openRestoreRecord(bucket); // a new server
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
        await record.startRestoreRecord({ store: bucket, closed, env: {} });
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
        await record.startRestoreRecord({ store: seen, closed, env: {} });
        seen.files = files;
        await prisma.geofence.create({ data: { childId: f.child.id, label: "Made up", lat: 1, lng: 1, radiusM: 100 } });
        await prisma.geofence.deleteMany();
        vi.advanceTimersByTime(2_000);
        await vi.waitFor(() => expect(closed).toHaveBeenCalledWith(expect.any(record.DatabaseWasRestored)), { interval: 20 });
      } finally {
        vi.useRealTimers();
      }
    });

    it("a quiet server writes an empty file every five minutes, and a backup from before it opens without a replay", async () => {
      await seal();
      await backup();
      const start = Date.now();
      expect(await record.sealNextFile(bucket, () => new Date(start + 60_000))).toBeNull();
      expect(await record.sealNextFile(bucket, () => new Date(start + 6 * 60_000))).toBe(0);
      expect(bucket.files.size).toBe(2);
      await restore();
      await record.openRestoreRecord(bucket);
      expect((await state()).lastFile).toBe(2);
    });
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
        expect(server.out).toContain("It was brought back from a backup");
        expect(server.out).not.toContain("listening");
      }
      expect((await run([command, "replay", "--lost-at", "2026-12-31T08:15:00"])).out).toContain("usage:");
      expect((await run([command, "replay", ...lost], { RESTORE_ID: "" })).out).toContain("RESTORE_ID isn't set");
      const checked = await run([command, "check", ...lost]);
      expect(checked, checked.out).toMatchObject({ code: 0 });
      expect(checked.out).toContain('"family_deleted":1');
      expect(await prisma.family.count({ where: { id: f.familyId } })).toBe(1);
      const replayed = await run([command, "replay", ...lost]);
      expect(replayed, replayed.out).toMatchObject({ code: 0 });
      expect(await prisma.family.count({ where: { id: f.familyId } })).toBe(0);

      const store = s3RestoreRecordStore("made-up-bucket", new S3Client({
        endpoint, forcePathStyle: true, region: "eu-central-1", credentials: { accessKeyId: "made-up", secretAccessKey: "made-up" },
      }));
      await record.openRestoreRecord(store, RESTORE);
      expect(await store.listAfter(0)).toEqual([...bucket.files.keys()]);
      expect(await store.get(999)).toBeNull();
      expect(await store.putOnce(1, "something else")).toBe("exists");
      expect(bucket.files.get(1)).not.toBe("something else");
    } finally {
      http.closeAllConnections();
      http.close();
    }
  }, 180_000);

  it("every table is either in the record or left out for a reason", () => {
    const inRecord = [
      "Family", "Parent", "Child", "Device", "ConsentRecord", "ParentConsentEvent", "RevokedToken", "ParentPushToken", "ParentMfaRecoveryCode",
      "MfaResetRequest", "FamilyInvite", "SocialEventFeedback", "HelpRequest", "Geofence", "DigestPrefs", "DigestRecipient",
    ];
    const leftOut: Record<string, string[]> = {
      "goes with the family, parent, child, device or vote that is in the record": [
        "AiScanUsage", "DigestSend", "ChildBirthYearChange", "PairingDecision", "DeviceApp", "PinOpening", "ComputerZone", "ComputerZoneAnswer", "ChildInternetOperation",
        "UsageTelemetryWindow", "ActivityEventReceipt", "UploadReceipt", "ActivityGapCounter", "SocialLineSeen", "AlertSummarySkip", "TrainingFeedbackSample", "DeviceClientBuild",
      ],
      "deleted by age, which the replay does again": [
        "ActivityEvent", "AppUsageDaily", "AppUsageLocalDaily", "WebVisit", "SocialEvent", "StagingScanOutcome", "LocationPing", "Alert", "InstallRequest",
      ],
      "ends by its own time within a day": ["PhoneVerificationChallenge", "AccountDeletionToken", "EmailVerificationToken", "DeviceCommand"],
      "a setting or an answer of a parent, which they see and set again": ["RuleSet", "SocialSenderMute", "TimeRequestResolution", "AccessRequestResolution"],
      "asked again at the store": ["FamilyPurchase", "RefundedPurchase", "ReplacedPurchase"],
      "no family in it": ["TrainingBatchRun", "RestoreAct", "RestoreRecordState"],
    };
    const decided = [...inRecord, ...Object.values(leftOut).flat()];
    expect(decided.sort()).toEqual(Prisma.dmmf.datamodel.models.map((m) => m.name).sort());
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
    await expect(record.openRestoreRecord(bucket)).rejects.toThrow("missing or different");
    await beginNewRecord(bucket, "");
    await record.openRestoreRecord(bucket);
    await seal();
    await expect(beginNewRecord(bucket, "")).rejects.toThrow("still there");
  });

  it("does every kind of act again, holds no personal data, and leaves what came after an act in the backup", async () => {
    const f = await family({ mfaSecret: "made-up-secret" });
    const { familyId, parent, child } = f;
    const other = await family();
    const gone = await family();
    const p = { parentId: parent.id };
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
    await prisma.parent.update({ where: { id: parent.id }, data: { mfaSecret: "made-up-other-secret" } });
    await prisma.parent.update({ where: { id: parent.id }, data: { passwordHash: "made-up-other-hash" } });
    await invalidateSessionsBefore(parent.id);
    await prisma.consentRecord.updateMany({ where: { childId: child.id }, data: { revokedAt: new Date() } });
    await prisma.device.delete({ where: { id: f.device.id } });
    await prisma.child.update({ where: { id: child.id }, data: { protectionEndConfirmedAt: new Date(), protectionEndConfirmedBy: parent.id } });
    await eraseParentAccount(coParent);
    const newer = await prisma.family.create({ data: { name: "Made up", region: "AE" } });
    await prisma.parent.update({ where: { id: mover.id }, data: { familyId: newer.id, role: "co-parent" } });
    await eraseFamilyData(gone.familyId);
    await seal();

    const text = [...bucket.files.values()].join("\n");
    expect(text).not.toMatch(/example\.com|made-up|Made up|argon2/);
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
      devices: await prisma.device.count({ where: { childId: child.id } }),
      coParent: await prisma.parent.count({ where: { id: coParent.id } }),
      deletedFamily: await prisma.family.count({ where: { id: gone.familyId } }),
      recipients: await prisma.digestRecipient.count({ where: { familyId } }),
    };
    expect(counts).toEqual(Object.fromEntries(Object.keys(counts).map((k) => [k, 0])));
    expect(await prisma.child.findUnique({ where: { id: child.id } })).toMatchObject({ protectionEndConfirmedAt: expect.any(Date), protectionEndConfirmedBy: parent.id });
    const newest = await prisma.parentConsentEvent.findFirstOrThrow({ where: p, orderBy: { createdAt: "desc" } });
    expect(newest.action).toBe("withdrawn");
    expect(await prisma.digestPrefs.findUnique({ where: { familyId } })).toMatchObject({ dailyEmail: false, weeklyEmail: true, emails: [] });
    expect(await prisma.digestPrefs.findUnique({ where: { familyId: other.familyId } })).toMatchObject({ dailyEmail: true, weeklyEmail: false });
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
