import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import type { EmailMessage, EmailResult } from "../src/lib/email/index.js";

/**
 * The one email to every parent after a restore, on a real Postgres. Same loopback, trust-only database as
 * `computer-zone-1133-db.test.ts` (OSRA_TEST_DATABASE_URL), in its own schema. Synthetic rows, and no email leaves.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "restore_message";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The restore message tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const u = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  u.searchParams.set("schema", "restore_message");
  return { prisma: new PrismaClient({ datasources: { db: { url: u.toString() } } }) };
});

vi.mock("../src/redis.js", () => ({ publishJson: vi.fn(async () => undefined), getRedis: () => ({ get: async () => null, set: async () => "OK", del: async () => 0 }) }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("../src/lib/push/notify.js", () => ({ notifyParentsOfAlert: vi.fn(async () => ({ delivered: 0 })) }));

const { prisma } = await import("../src/db.js");
const { notifyParentsOfAlert } = await import("../src/lib/push/notify.js");
const { setEmailSender } = await import("../src/lib/email/index.js");
const { countRestoreMessages, sendRestoreMessages } = await import("../src/lib/restoreMessage.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const FROM = new Date("2026-12-30T20:05:00Z");
const LOST = new Date("2026-12-31T07:40:00Z");
const RESTORE = { restoreId: "restore-1", from: FROM };
const NOTIFICATIONS = "Notifications and message checks";
const BIRTH_DATES = "Dates of birth";

const outbox: EmailMessage[] = [];
let answer: (message: EmailMessage) => EmailResult;
const send = (parents: number, opts = RESTORE) => sendRestoreMessages({ ...opts, parents, pauseMs: 0 });
const to = () => outbox.map((m) => m.to);

async function family(name: string, opts: { language?: string | null; parents?: number; createdAt?: Date } = {}) {
  const row = await prisma.family.create({ data: { name, region: "EU", timezone: "Asia/Dubai" } });
  const child = await prisma.child.create({ data: { familyId: row.id, displayName: `Child ${name}`, birthYear: 2015 } });
  for (let i = 1; i <= (opts.parents ?? 1); i++) {
    await prisma.parent.create({
      data: {
        familyId: row.id, email: `${name}${i}@example.invalid`, passwordHash: "x", displayName: name,
        language: opts.language === undefined ? "en" : opts.language, createdAt: opts.createdAt ?? new Date("2026-12-01T00:00:00Z"),
      },
    });
  }
  return { id: row.id, childId: child.id };
}
const restored = (lookAgain: object = { everybody: false }, more: object = {}) =>
  prisma.restoreRecordState.update({ where: { id: 1 }, data: { restoreId: "restore-1", lostAt: LOST, openedAt: LOST, lookAgain, ...more } });

describeDatabase("the message after a restore", () => {
  beforeAll(async () => {
    const { PrismaClient } = await import("@prisma/client");
    const admin = new PrismaClient({ datasources: { db: { url: databaseUrl! } } });
    await admin.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await admin.$executeRawUnsafe(`CREATE SCHEMA "${SCHEMA}"`);
    await admin.$disconnect();
    await execFileAsync("npx", ["prisma", "migrate", "deploy"], {
      cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 4 * 1024 * 1024,
    });
  }, 120_000);
  afterAll(async () => {
    setEmailSender(null);
    await prisma.$disconnect();
  });
  beforeEach(async () => {
    vi.mocked(notifyParentsOfAlert).mockClear();
    await prisma.alert.deleteMany();
    await prisma.digestSend.deleteMany();
    await prisma.digestPrefs.deleteMany();
    await prisma.parent.deleteMany();
    await prisma.child.deleteMany();
    await prisma.family.deleteMany();
    await prisma.restoreRecordState.upsert({ where: { id: 1 }, create: { id: 1 }, update: {} });
    await restored();
    outbox.length = 0;
    answer = () => ({ ok: true });
    setEmailSender({ name: "test", send: async (message) => { outbox.push(message); return answer(message); } });
  });

  it("reaches every parent once, in the language of their app, and never a second time", async () => {
    await family("a", { parents: 2 });
    await family("b", { language: "ar" });
    await family("c", { language: null });
    expect(await countRestoreMessages(RESTORE)).toBe(4);
    expect(outbox).toHaveLength(0); // counting sends nothing
    expect(await send(4)).toEqual({ sent: 4, refused: 0, failed: 0 });
    expect(to().sort()).toEqual(["a1@example.invalid", "a2@example.invalid", "b1@example.invalid", "c1@example.invalid"]);
    const subject = (name: string) => outbox.find((m) => m.to === `${name}1@example.invalid`)!.subject;
    expect(subject("a")).toBe("Please check your family's settings");
    expect(subject("b")).toBe("يُرجى مراجعة إعدادات عائلتك");
    expect(subject("c")).toContain("Please check your family's settings");
    expect(subject("c")).toContain("يُرجى مراجعة إعدادات عائلتك");
    expect(await countRestoreMessages(RESTORE)).toBe(0);
    expect(await send(0)).toEqual({ sent: 0, refused: 0, failed: 0 });
    expect(outbox).toHaveLength(4);
  });

  it("puts one notice per family in the app, with the same words, and never a second one", async () => {
    const [two, birth] = [await family("a", { parents: 2 }), await family("birth")];
    await restored({ everybody: false, birth_date_changed: [birth.childId] });
    answer = (m) => (m.to === "a2@example.invalid" ? { ok: false, reason: "busy", retryable: true } : { ok: true });
    await send(3);
    expect(await prisma.alert.count()).toBe(2);
    answer = () => ({ ok: true });
    await send(1); // the parent the email missed: the family's notice is there already
    const alerts = await prisma.alert.findMany();
    expect(alerts).toHaveLength(2);
    expect(notifyParentsOfAlert).toHaveBeenCalledTimes(2);
    const params = { from: FROM.toISOString(), to: LOST.toISOString(), timeZone: "Asia/Dubai", notifications: false };
    const notice = (familyId: string) => alerts.find((a) => a.familyId === familyId)!;
    expect(notice(two.id)).toMatchObject({ childId: null, category: "tamper", title: "Please check your family's settings" });
    expect(notice(two.id).metadata).toEqual({ type: "after_restore_check_settings", bodyKey: "alertBodyAfterRestoreCheckSettings", bodyParams: { ...params, datesOfBirth: false } });
    expect(notice(birth.id).metadata).toMatchObject({ bodyParams: { ...params, datesOfBirth: true } });
    expect(notice(birth.id).body).toMatch(/^We had to restore OSRA from a backup\./);
    expect(notice(birth.id).body).toContain(BIRTH_DATES);
    expect(notice(two.id).body).not.toContain(BIRTH_DATES);
    expect(notice(two.id).body).toMatch(/tap Pair a device\.$/);
  });

  it("goes past the first page of families", async () => {
    await prisma.family.createMany({ data: Array.from({ length: 401 }, (_, i) => ({ id: `f${i}`, name: "Many", region: "EU" })) });
    await prisma.parent.createMany({
      data: Array.from({ length: 401 }, (_, i) => ({ familyId: `f${i}`, email: `m${i}@example.invalid`, passwordHash: "x", displayName: "M", createdAt: FROM })),
    });
    expect(await send(401)).toEqual({ sent: 401, refused: 0, failed: 0 });
    expect(new Set(to()).size).toBe(401);
  });

  it("names both moments in the family's own time, and no child", async () => {
    await family("a");
    await family("b", { language: "ar" });
    await send(2);
    const [english, arabic] = ["a", "b"].map((n) => outbox.find((m) => m.to === `${n}1@example.invalid`)!.text);
    expect(english).toMatch(/Changes made between .*31.*00:05.* and .*31.*11:40.* may be missing/);
    expect(arabic).toContain("بين يوم الخميس");
    expect(arabic).toContain("ويوم الخميس");
    for (const text of [english, arabic]) expect(text).not.toMatch(/Child [ab]|https?:/);
  });

  it("asks about notifications and dates of birth only where the record noted a change", async () => {
    const [contacts, mutes, birth, list] = [await family("contacts"), await family("mutes"), await family("birth"), await family("list")];
    await family("none");
    await prisma.digestPrefs.create({ data: { familyId: list.id, recipientsUnknown: true } });
    await restored({ everybody: false, contacts_changed: [contacts.childId], mutes_changed: [mutes.childId], birth_date_changed: [birth.childId] });
    await send(5);
    const asked = (line: string) => outbox.filter((m) => m.text.includes(line)).map((m) => String(m.to).split("1@")[0]).sort();
    expect(asked(NOTIFICATIONS)).toEqual(["contacts", "list", "mutes"]);
    expect(asked(BIRTH_DATES)).toEqual(["birth"]);
    expect(asked("Rules, time limits and blocked sites")).toHaveLength(5);
    expect(asked("Devices: if you connected a device")).toHaveLength(5);
  });

  it.each([[{ everybody: true }], [{}]])("asks every family about everything when the record has a gap or says nothing: %j", async (lookAgain) => {
    await family("a");
    await restored(lookAgain);
    await send(1);
    expect(outbox[0]!.text).toContain(NOTIFICATIONS);
    expect(outbox[0]!.text).toContain(BIRTH_DATES);
  });

  it("leaves out a parent who signed up after the restore", async () => {
    await family("old");
    await family("new", { createdAt: new Date(LOST.getTime() + 1) });
    await send(1);
    expect(to()).toEqual(["old1@example.invalid"]);
  });

  it("tries again after a passing fault, and the next run sends only what is missing", async () => {
    await family("a");
    await family("b");
    let faults = 2;
    answer = (m) => (m.to === "a1@example.invalid" || faults-- <= 0 ? { ok: true } : { ok: false, reason: "busy", retryable: true });
    expect(await send(2)).toEqual({ sent: 2, refused: 0, failed: 0 });
    await prisma.digestSend.deleteMany();
    outbox.length = 0;
    answer = (m) => (m.to === "a1@example.invalid" ? { ok: true } : { ok: false, reason: "busy", retryable: true });
    expect(await send(2)).toEqual({ sent: 1, refused: 0, failed: 1 });
    expect(to().filter((address) => address === "b1@example.invalid")).toHaveLength(3);
    outbox.length = 0;
    answer = () => { throw new Error("line down"); };
    expect(await send(1)).toEqual({ sent: 0, refused: 0, failed: 1 });
    outbox.length = 0;
    answer = () => ({ ok: true });
    expect(await send(1)).toEqual({ sent: 1, refused: 0, failed: 0 });
    expect(to()).toEqual(["b1@example.invalid"]);
  });

  it("doesn't try an address again that is refused for good", async () => {
    await family("a");
    answer = (m) => ({ ok: false, reason: `not verified: ${m.to}`, retryable: false });
    const log: string[] = [];
    expect(await sendRestoreMessages({ ...RESTORE, parents: 1, log: (line) => log.push(line) })).toEqual({ sent: 0, refused: 1, failed: 0 });
    expect(outbox).toHaveLength(1);
    expect(log.join()).toMatch(/refused for good: not verified: <address>$/); // the log never names a parent
    expect(await prisma.digestSend.findFirst()).toMatchObject({ failedReason: "not verified: a1@example.invalid" });
    expect(await countRestoreMessages(RESTORE)).toBe(0);
  });

  it("stops at once, and remembers nothing, where no email provider is set", async () => {
    await family("a");
    answer = () => ({ ok: true, delivered: false });
    await expect(send(1)).rejects.toThrow("no email provider");
    expect(await countRestoreMessages(RESTORE)).toBe(1);
  });

  it("sends nothing unless the number, the restore and the time of the backup fit", async () => {
    await family("a");
    await expect(send(2)).rejects.toThrow("1 parents are waiting, not 2");
    await expect(send(1, { ...RESTORE, restoreId: "restore-2" })).rejects.toThrow("isn't finished");
    await expect(send(1, { ...RESTORE, from: LOST })).rejects.toThrow("before the loss");
    await restored({}, { openedAt: null });
    await expect(send(1)).rejects.toThrow("no server has opened");
    await restored({}, { restoreId: "", lostAt: null });
    await expect(send(1, { ...RESTORE, restoreId: "" })).rejects.toThrow("isn't finished");
    expect(outbox).toHaveLength(0);
  });

  it("writes to everybody again after the next restore", async () => {
    await family("a");
    await send(1);
    await restored({}, { restoreId: "restore-2" });
    expect(await send(1, { ...RESTORE, restoreId: "restore-2" })).toEqual({ sent: 1, refused: 0, failed: 0 });
  });

  it("runs as a command: the count is printed, a wrong call and a missing provider end with a fault", async () => {
    await family("a");
    const run = (...args: string[]) => execFileAsync("npx", ["tsx", "src/scripts/restore-message.ts", ...args], {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      env: { ...process.env, NODE_ENV: "production", DATABASE_URL: schemaUrl, RESTORE_ID: "restore-1", EMAIL_PROVIDER: "", RESEND_API_KEY: "", EMAIL_FROM: "" },
    }).then((r) => ({ code: 0, out: r.stdout + r.stderr }), (e: { code: number; stdout: string; stderr: string }) => ({ code: e.code, out: e.stdout + e.stderr }));
    const backup = ["--backup-at", FROM.toISOString()];
    const [check, noTime, noZone, nobody, noProvider] = await Promise.all([
      run("check", ...backup), run("check"), run("check", "--backup-at", "2026-12-30T20:05:00"), run("send", ...backup, "--parents", "1"),
      run("send", ...backup, "--parents", "1", "--by", "test"),
    ]);
    expect(check).toMatchObject({ code: 0, out: expect.stringContaining("1 parents are waiting") });
    expect(noTime).toMatchObject({ code: 1, out: expect.stringContaining("usage") });
    expect(noZone).toMatchObject({ code: 1, out: expect.stringContaining("usage") });
    expect(nobody).toMatchObject({ code: 1, out: expect.stringContaining("--by") });
    expect(noProvider).toMatchObject({ code: 1, out: expect.stringContaining("no email provider") });
    expect(noProvider.out).not.toContain("@example.invalid");
  }, 60_000);
});
