import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #624: the update a Windows computer registers, on a real Postgres. Same loopback, trust-only database as
 * `computer-zone-1133-db.test.ts` (OSRA_TEST_DATABASE_URL), in its own schema. Synthetic rows.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "computer_update_624";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The computer update tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const u = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  u.searchParams.set("schema", "computer_update_624");
  return { prisma: new PrismaClient({ datasources: { db: { url: u.toString() } } }) };
});
vi.mock("../src/redis.js", () => ({
  publishJson: vi.fn(async () => undefined),
  getRedis: () => ({ get: async () => null, set: async () => "OK", del: async () => 0, smembers: async () => [] }),
}));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("../src/lib/push/notify.js", () => ({ wakeDeviceDetached: vi.fn(), wakeRevokedDeviceDetached: vi.fn(), notifyParentsOfAlert: vi.fn(async () => undefined) }));

const { prisma } = await import("../src/db.js");
const { notifyParentsOfAlert } = await import("../src/lib/push/notify.js");
const { publishFamilyEvent } = await import("../src/realtime/gateway.js");
const { confirmUpdate, registerUpdateStart } = await import("../src/lib/computerUpdate.js");
const { runUnconfirmedUpdateCheck } = await import("../src/jobs/unconfirmedUpdates.js");
const { expireEndedCommands } = await import("../src/lib/deviceCommands.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const START = Date.now();
const at = (minutes: number) => new Date(START + minutes * 60_000);

async function computer(over: Record<string, unknown> = {}) {
  const family = await prisma.family.create({ data: { name: "Computer Update Test", region: "EU" } });
  const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
  const parent = await prisma.parent.create({ data: { familyId: family.id, role: "owner", displayName: "Owner", email: `${family.id}@example.test`, passwordHash: "x" } });
  await prisma.consentRecord.create({ data: { childId: child.id, parentId: parent.id, method: "checkbox_attestation", jurisdiction: "EU" } });
  return prisma.device.create({
    data: { childId: child.id, platform: "windows", model: "Test Computer", osVersion: "11", pairedAt: at(-9999), ...over },
    include: { child: true },
  });
}
type Computer = Awaited<ReturnType<typeof computer>>;
const start = (d: Computer, updateId: string, minute = 0) => registerUpdateStart(d, { updateId, build: 7 }, at(minute));
const alerts = (d: Computer) => prisma.alert.findMany({ where: { deviceId: d.id }, orderBy: { createdAt: "asc" } });
const row = (d: Computer) => prisma.computerUpdate.findUnique({ where: { deviceId: d.id } });

describeDatabase("an update of OSRA Kids that nobody confirms (#624)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
    const args = ["exec", "prisma", "migrate", "deploy"];
    const throughCmd = process.platform === "win32";
    await execFileAsync(
      throughCmd ? process.env.ComSpec ?? "cmd.exe" : pnpm,
      throughCmd ? ["/d", "/s", "/c", pnpm, ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);
  afterAll(async () => { await prisma.$disconnect(); });
  beforeEach(async () => { await prisma.computerUpdate.deleteMany({}); vi.clearAllMocks(); });

  // Mutants: another time than ten minutes; tell at every sweep.
  it("tells the parents once, ten minutes after the start and not before", async () => {
    const d = await computer({ displayName: "Maya's laptop" });
    expect(await start(d, randomUUID())).toBe("started");
    expect(await runUnconfirmedUpdateCheck(new Date(at(10).getTime() - 1))).toBe(0);
    expect(await alerts(d)).toHaveLength(0);
    expect(await runUnconfirmedUpdateCheck(at(10))).toBe(1);
    expect(await runUnconfirmedUpdateCheck(at(11))).toBe(0);
    const sent = await alerts(d);
    expect(sent).toHaveLength(1);
    expect(sent[0]).toMatchObject({
      category: "tamper", severity: "critical", acknowledged: false, title: "Update not confirmed on Maya's laptop",
      body: "OSRA Kids is being updated on Maya's laptop and hasn't reported back yet. Until it does, Lock, the web filter and SOS may not work there. If this message stays, restart the computer.",
      metadata: { type: "update_not_confirmed", build: 7, bodyKey: "alertBodyUpdateNotConfirmed", bodyParams: { computer: "Maya's laptop" } },
    });
    expect(notifyParentsOfAlert).toHaveBeenCalledTimes(1);
  });

  // Mutant: leave the row as it is when the confirmation comes.
  it("says nothing when the update is confirmed in time, also when the confirmation comes twice", async () => {
    const d = await computer();
    const id = randomUUID();
    await start(d, id);
    await confirmUpdate(d, id, at(2));
    await confirmUpdate(d, id, at(3));
    expect((await row(d))?.confirmedAt).toEqual(at(2));
    expect(await runUnconfirmedUpdateCheck(at(60))).toBe(0);
    expect(await alerts(d)).toHaveLength(0);
  });

  // Mutant: don't close the alert.
  it("a late confirmation closes the message, on every parent's phone", async () => {
    const d = await computer();
    const id = randomUUID();
    await start(d, id);
    await runUnconfirmedUpdateCheck(at(10));
    vi.mocked(publishFamilyEvent).mockClear();
    await confirmUpdate(d, id, at(25));
    expect((await alerts(d)).map((a) => a.acknowledged)).toEqual([true]);
    expect(publishFamilyEvent).toHaveBeenCalledWith(d.child.familyId, expect.objectContaining({ type: "alert" }));
  });

  // Mutant: confirm without comparing the id.
  it("the late answer of an earlier try doesn't confirm the one that is running", async () => {
    const d = await computer();
    const [first, second] = [randomUUID(), randomUUID()];
    await start(d, first);
    await start(d, second, 5);
    await confirmUpdate(d, first, at(6));
    expect((await row(d))?.confirmedAt).toBeNull();
    expect(await runUnconfirmedUpdateCheck(at(10))).toBe(1);
  });

  // Mutant: count from the newest try.
  it("tries close together don't keep the message away: the first one that nobody confirmed counts", async () => {
    const d = await computer();
    await start(d, randomUUID());
    await start(d, randomUUID(), 9);
    expect(await runUnconfirmedUpdateCheck(new Date(at(10).getTime() - 1))).toBe(0);
    expect(await runUnconfirmedUpdateCheck(at(10))).toBe(1);
    expect(await alerts(d)).toHaveLength(1);
  });

  // Mutant: count from the last start also after a confirmation.
  it("after a confirmation the time begins anew", async () => {
    const d = await computer();
    const first = randomUUID();
    await start(d, first);
    await confirmUpdate(d, first, at(3));
    await start(d, randomUUID(), 9);
    expect(await runUnconfirmedUpdateCheck(at(18))).toBe(0);
    expect(await runUnconfirmedUpdateCheck(at(19))).toBe(1);
  });

  // Mutant: write the message without looking at consent again.
  it("consent that ended while the start was stored: no message, and the row goes", async () => {
    const d = await computer();
    await start(d, randomUUID());
    await prisma.consentRecord.updateMany({ where: { childId: d.childId }, data: { revokedAt: new Date() } });
    expect(await runUnconfirmedUpdateCheck(at(10))).toBe(0);
    expect(await alerts(d)).toHaveLength(0);
    expect(await row(d)).toBeNull();
  });

  // Mutant: write a new start time for a repeat.
  it("a repeated start keeps the first time, and a confirmed id can't start again", async () => {
    const d = await computer();
    const id = randomUUID();
    await start(d, id);
    expect(await start(d, id, 9)).toBe("started");
    expect((await row(d))?.startedAt).toEqual(at(0));
    await confirmUpdate(d, id, at(9));
    expect(await start(d, id, 20)).toBe("ended");
    expect((await row(d))?.confirmedAt).toEqual(at(9));
  });

  // Mutant: forget `alertedAt` at a new try.
  it("tries that fail one after the other are one message, and after a confirmation there can be a new one", async () => {
    const d = await computer();
    await start(d, randomUUID());
    await runUnconfirmedUpdateCheck(at(10));
    const second = randomUUID();
    await start(d, second, 100);
    expect(await runUnconfirmedUpdateCheck(at(120))).toBe(0);
    expect(await alerts(d)).toHaveLength(1);
    await confirmUpdate(d, second, at(130));
    expect((await alerts(d)).map((a) => a.acknowledged)).toEqual([true]);
    await start(d, randomUUID(), 200);
    expect(await runUnconfirmedUpdateCheck(at(210))).toBe(1);
    expect(await alerts(d)).toHaveLength(2);
  });

  // Mutant: take the lock or the second read out.
  it("several servers that look in the same second write one message", async () => {
    const d = await computer();
    await start(d, randomUUID());
    const told = await Promise.all(Array.from({ length: 4 }, () => runUnconfirmedUpdateCheck(at(10))));
    expect(told.reduce((a, b) => a + b, 0)).toBe(1);
    expect(await alerts(d)).toHaveLength(1);
    expect(notifyParentsOfAlert).toHaveBeenCalledTimes(1);
  });

  it("nothing about a computer whose protection a parent has ended", async () => {
    const removed = await computer({ protectionRemovedAt: at(-1) });
    await start(removed, randomUUID());
    const ended = await computer();
    await start(ended, randomUUID());
    await expireEndedCommands(ended.childId);
    expect(await row(ended)).toBeNull();
    expect(await runUnconfirmedUpdateCheck(at(60))).toBe(0);
  });

  describe("after a restore", () => {
    const restored = async (lostAt: Date | null, openedAt: Date | null) => {
      await prisma.restoreRecordState.upsert({ where: { id: 1 }, create: { id: 1, lostAt, openedAt }, update: { lostAt, openedAt } });
    };
    afterEach(() => restored(null, null));

    // Mutants: leave the restore out; keep the old row, or its time, for the next try.
    it("nothing about an update from before it", async () => {
      const [before, after, again] = [await computer(), await computer(), await computer()];
      await start(before, randomUUID(), 0);
      await start(again, randomUUID(), 0);
      await restored(at(1), at(5));
      await start(after, randomUUID(), 6);
      await start(again, randomUUID(), 8);
      expect(await runUnconfirmedUpdateCheck(at(16))).toBe(1);
      expect(await alerts(before)).toHaveLength(0);
      expect(await row(before)).toBeNull();
      expect((await row(again))?.startedAt).toEqual(at(8));
      expect(await alerts(after)).toHaveLength(1);
      expect(await runUnconfirmedUpdateCheck(at(18))).toBe(1);
      expect(await alerts(again)).toHaveLength(1);
    });

    // Mutant: answer "started" for the same id before looking at the restore. The row would go at the next look.
    it("a repeat of the same id is stored anew, so its 204 has a row that is looked at", async () => {
      const d = await computer();
      const id = randomUUID();
      await start(d, id, 0);
      await restored(at(1), at(5));
      expect(await start(d, id, 8)).toBe("started");
      expect(await runUnconfirmedUpdateCheck(at(16))).toBe(0);
      expect((await row(d))?.startedAt).toEqual(at(8));
      expect(await runUnconfirmedUpdateCheck(at(18))).toBe(1);
      expect(await alerts(d)).toHaveLength(1);
    });

    it("without a restore, a repeat of the same id keeps the first time", async () => {
      const d = await computer();
      const id = randomUUID();
      await start(d, id, 0);
      expect(await start(d, id, 8)).toBe("started");
      expect((await row(d))?.startedAt).toEqual(at(0));
    });

    // Mutant: ask only for a restore of the last 24 hours.
    it("the first look may come more than a day later", async () => {
      const [before, after] = [await computer(), await computer()];
      await start(before, randomUUID(), 0);
      await restored(at(1), at(5));
      await start(after, randomUUID(), 6);
      expect(await runUnconfirmedUpdateCheck(at(5 + 24 * 60 + 1))).toBe(1);
      expect(await alerts(before)).toHaveLength(0);
      expect(await row(before)).toBeNull();
      expect(await alerts(after)).toHaveLength(1);
    });

    // Mutant: the same, for the next try.
    it("a try more than a day later doesn't take over the time from before", async () => {
      const d = await computer();
      await start(d, randomUUID(), 0);
      await restored(at(1), at(5));
      const late = 5 + 24 * 60 + 1;
      await start(d, randomUUID(), late);
      expect((await row(d))?.startedAt).toEqual(at(late));
      expect(await runUnconfirmedUpdateCheck(at(late + 1))).toBe(0);
    });
  });

  it("goes with its computer", async () => {
    const d = await computer();
    await start(d, randomUUID());
    await prisma.device.delete({ where: { id: d.id } });
    expect(await row(d)).toBeNull();
  });
});
