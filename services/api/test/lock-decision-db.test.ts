import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

/**
 * #287 (osra-security#287): the parent's current Lock decision for a pairing, on a real Postgres. Same loopback,
 * trust-only database as `device-commands-coalesce-db.test.ts` (OSRA_TEST_DATABASE_URL), in its own schema.
 * Synthetic rows only.
 *
 * Mutants, one per row:
 * - decision not written with the command -> [a parent's Lock then Unlock] and the pin rows.
 * - revision not the command's server time / not strictly increasing -> [a parent's Lock then Unlock].
 * - a Lock that ran out lifts or locks on its own -> [a Lock that ran out unconfirmed].
 * - an older write wins -> [after a restore only a strictly later time is taken] and the pin row.
 * - a Lock racing a protection end is not refused inside its transaction -> [a Lock waiting on a protection-end
 *   transaction is refused] and a stray pre-start decision survives the restart -> [a stray Lock ...].
 * - the opening's own row is taken for a later parent confirmation when extending -> [the PIN opening's own
 *   completed Unlock at the floor] (extended part).
 * - writeDone ties an earlier decision in the same millisecond -> [a parent Unlock and a PIN row in the same ms].
 * - the opening's own Unlock at the floor is taken for a later parent confirmation -> [the PIN opening's own
 *   completed Unlock at the floor].
 * - the time-over Lock beats a genuinely later parent Unlock -> [another confirmed parent Unlock after the opening].
 * - the relock overtakes a newer waiting parent Lock, or the decision follows an expired waiting Lock -> [the
 *   time-over Lock capped under a newer waiting parent Lock].
 * - a parent Lock and a PIN opening at once lose one decision -> [a parent's Lock and a PIN opening at once].
 * - a rolled-back transaction keeps a decision -> [a rolled-back transaction leaves the decision unchanged].
 * - the computers' wake goes out before the commit (or after a rollback) -> [the waiting computers are woken only
 *   after the commit].
 * - the end does not take the device lifecycle lock -> [a Lock sent in the same moment as the end waits].
 * - the time-zone change takes the Family row before the device locks -> [a time-zone change and a PIN opening at
 *   once do not deadlock].
 * - a payment pause / a plain command expiry writes "unlocked" -> [a plain end of commands does not touch].
 * - the end of protection written without commands, or earlier than the last decision -> [the end of protection].
 * - doubt not unknown after a record gap -> [a record gap makes the decision unknown].
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "lock_decision_287";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The lock decision tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const u = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  u.searchParams.set("schema", "lock_decision_287");
  return { prisma: new PrismaClient({ datasources: { db: { url: u.toString() } } }) };
});
const { publishJsonMock } = vi.hoisted(() => ({ publishJsonMock: vi.fn(async () => undefined) }));
vi.mock("../src/redis.js", () => ({ publishJson: publishJsonMock }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("../src/lib/push/notify.js", () => ({ wakeDeviceDetached: vi.fn(), notifyParentsOfAlert: vi.fn(async () => undefined) }));

const { prisma } = await import("../src/db.js");
const { claimPendingCommands, endCommandWaits, enqueueDeviceCommand, expireCommandsBeforeNewStart, expireEndedCommands, lockDeviceLifecycles } = await import("../src/lib/deviceCommands.js");
const { recordPinRelock, recordPinUnlock } = await import("../src/lib/pinUnlock.js");
const { chooseFamilyTimeZone } = await import("../src/lib/familyTimeZone.js");
const { formatLockDecision, parseLockDecision, writeEndOfProtectionLockDecision, writeLockDecision } = await import("../src/lib/lockDecision.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const NOW = Date.now();
const at = (minutes: number) => new Date(NOW + minutes * 60_000);

async function phone(platform = "android") {
  const family = await prisma.family.create({ data: { name: "Lock Decision Test", region: "EU" } });
  const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
  return prisma.device.create({
    data: { childId: child.id, platform, model: "Test Phone", osVersion: "14", pairedAt: at(-9999), lastSeen: at(-9999) },
    include: { child: true },
  });
}
type Phone = Awaited<ReturnType<typeof phone>>;
const decision = (id: string) => prisma.device.findUnique({ where: { id }, select: { lockState: true, lockDecidedAt: true } });
const header = async (id: string) => formatLockDecision(await decision(id));

describeDatabase("the parent's Lock decision for a pairing, on real Postgres (#287)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      process.platform === "win32" ? process.env.ComSpec ?? "cmd.exe" : pnpm,
      process.platform === "win32" ? ["/d", "/s", "/c", pnpm, ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  it("a fresh pairing has no decision: the header is left out", async () => {
    const d = await phone();
    expect(await header(d.id)).toBeNull();
  });

  it("a parent's Lock then Unlock: the decision follows each command, with its own server time as the revision", async () => {
    const d = await phone();
    const lock = await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => NOW });
    const afterLock = await decision(d.id);
    expect(afterLock.lockState).toBe("locked");
    expect(afterLock.lockDecidedAt?.getTime()).toBe(new Date(lock.ts).getTime());
    expect(parseLockDecision(await header(d.id))).toEqual({
      state: "locked", revision: new Date(lock.ts).getTime(), decidedAt: new Date(lock.ts).toISOString(),
    });

    const unlock = await enqueueDeviceCommand(d.id, "unlock", {}, { requestedBy: "parent-1", now: () => NOW + 5 * 60_000 });
    const afterUnlock = await decision(d.id);
    expect(afterUnlock.lockState).toBe("unlocked");
    expect(afterUnlock.lockDecidedAt?.getTime()).toBe(new Date(unlock.ts).getTime());
    expect(afterUnlock.lockDecidedAt!.getTime()).toBeGreaterThan(afterLock.lockDecidedAt!.getTime());
  });

  it("a Lock that ran out unconfirmed stays the decision until a newer Unlock 25 hours later", async () => {
    const d = await phone();
    const lock = await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => NOW, ttlSeconds: 1 });
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(await claimPendingCommands(d.id, { ackCapable: true })).toHaveLength(0);
    expect((await prisma.deviceCommand.findUnique({ where: { id: lock.id } }))?.status).toBe("expired");
    // The decision still says locked: the field only confirms a Lock the phone holds, it never makes a new one.
    expect((await decision(d.id)).lockState).toBe("locked");

    // The Unlock 25 hours later is the newer decision; the phone opens on its first answer.
    const unlock = await enqueueDeviceCommand(d.id, "unlock", {}, { requestedBy: "parent-1", now: () => NOW + 25 * 60 * 60_000 });
    expect(parseLockDecision(await header(d.id))).toEqual({
      state: "unlocked", revision: new Date(unlock.ts).getTime(), decidedAt: new Date(unlock.ts).toISOString(),
    });
  });

  it("a plain end of commands (the payment pause's expiry) does not touch the decision", async () => {
    const d = await phone();
    await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => NOW });
    const before = await decision(d.id);
    await expireEndedCommands(d.childId);
    expect(await decision(d.id)).toEqual(before);
  });

  it("the end of protection ends the commands and writes unlocked in one transaction, later than every decision", async () => {
    const d = await phone();
    const lock = await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => NOW });
    const endedAt = at(10);
    await prisma.$transaction(async (tx) => {
      await expireEndedCommands(d.childId, tx);
      await writeEndOfProtectionLockDecision(tx, d.childId, endedAt);
    });
    const afterEnd = await decision(d.id);
    expect(afterEnd.lockState).toBe("unlocked");
    expect(afterEnd.lockDecidedAt!.getTime()).toBeGreaterThan(new Date(lock.ts).getTime());
    expect((await prisma.deviceCommand.findUnique({ where: { id: lock.id } }))?.status).toBe("expired");
    // A Lock that arrived in the same millisecond as the end cannot come back over it: the end is one ms later.
    expect(await writeLockDecision(prisma, d.id, "locked", endedAt)).toBe(0);
  });

  it("a PIN opening for a chosen time writes unlocked; an older answer changes nothing; its end writes a newer locked", async () => {
    const d = await phone();
    await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => at(-10) });
    const lockTime = (await decision(d.id)).lockDecidedAt!.getTime();

    const report = randomUUID();
    await recordPinUnlock(d, { id: report, waitedMs: 0, openMinutes: 15 }, at(0));
    const afterOpen = await decision(d.id);
    expect(afterOpen.lockState).toBe("unlocked");
    expect(afterOpen.lockDecidedAt!.getTime()).toBeGreaterThan(lockTime);
    expect(parseLockDecision(await header(d.id))?.state).toBe("unlocked");

    // An answer from before the opening (an older server time) cannot close the phone or reopen the question.
    expect(await writeLockDecision(prisma, d.id, "locked", new Date(lockTime))).toBe(0);
    expect((await decision(d.id)).lockState).toBe("unlocked");

    // The chosen time is over: the PIN's Lock closes again with a newer revision.
    await recordPinRelock(d, { id: report, locked: true, waitedMs: 0 }, at(15));
    const afterRelock = await decision(d.id);
    expect(afterRelock.lockState).toBe("locked");
    expect(afterRelock.lockDecidedAt!.getTime()).toBeGreaterThan(afterOpen.lockDecidedAt!.getTime());

    // A late report of an older opening does not beat the newer Lock.
    const late = randomUUID();
    await recordPinUnlock(d, { id: late, waitedMs: 30 * 60_000, openMinutes: 5 }, at(20));
    expect((await decision(d.id)).lockState).toBe("locked");
    expect((await decision(d.id)).lockDecidedAt!.getTime()).toBe(afterRelock.lockDecidedAt!.getTime());
  });

  it("a parent Unlock and a PIN row in the same millisecond still get two different times", async () => {
    const d = await phone();
    // A parent's Lock is in force; the PIN opens the phone at NOW and the parent's Unlock is sent in that same ms.
    await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => NOW - 60_000 });
    const report = randomUUID();
    await recordPinUnlock(d, { id: report, waitedMs: 0 }, new Date(NOW));
    const parentUnlock = await enqueueDeviceCommand(d.id, "unlock", {}, { requestedBy: "parent-1", now: () => NOW });
    expect(new Date(parentUnlock.ts).getTime()).toBe(NOW + 1);
    const rows = await prisma.deviceCommand.findMany({
      where: { deviceId: d.id, type: { in: ["lock", "unlock"] } },
      orderBy: { createdAt: "asc" },
      select: { createdAt: true },
    });
    expect(rows.length).toBe(3);
    expect(new Set(rows.map((r) => r.createdAt.getTime())).size).toBe(rows.length);
    const after = await decision(d.id);
    expect(after.lockState).toBe("unlocked");
    expect(after.lockDecidedAt!.getTime()).toBe(Math.max(...rows.map((r) => r.createdAt.getTime())));
  });

  it("the time-over Lock capped under a newer waiting parent Lock does not overtake it; an old unlock cannot reopen", async () => {
    const d = await phone();
    // The parent's Lock ten minutes ago is what the PIN opening ends (and what writes its unlock row).
    await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => at(-10) });
    const report = randomUUID();
    await recordPinUnlock(d, { id: report, waitedMs: 0, openMinutes: 15 }, at(0));
    const openedAt = (await prisma.deviceCommand.findFirst({
      where: { deviceId: d.id, type: "unlock" },
      orderBy: { createdAt: "desc" },
    }))!.createdAt.getTime();
    // The parent sends a Lock one millisecond after the opening: it waits for the phone and is newer.
    const waiting = await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => openedAt + 1 });
    expect((await decision(d.id)).lockState).toBe("locked");
    expect((await decision(d.id)).lockDecidedAt!.getTime()).toBe(new Date(waiting.ts).getTime());

    // The chosen time is over: the relock is capped below the waiting Lock and decides nothing.
    await recordPinRelock(d, { id: report, locked: true, waitedMs: 0 }, at(15));
    const afterRelock = await decision(d.id);
    expect(afterRelock.lockState).toBe("locked");
    expect(afterRelock.lockDecidedAt!.getTime()).toBe(new Date(waiting.ts).getTime());
    // The waiting Lock runs out unconfirmed: the decision stays the parent's last word, and an old unlock answer
    // (from before it) cannot reopen the phone.
    expect((await prisma.deviceCommand.findUnique({ where: { id: waiting.id } }))?.status).toBe("pending");
    expect(await writeLockDecision(prisma, d.id, "unlocked", new Date(openedAt))).toBe(0);
    expect((await decision(d.id)).lockState).toBe("locked");
  });

  it("a parent's Unlock and a PIN opening at once, both serial orders: two rows, distinct times, the later is the decision", async () => {
    for (const pinFirst of [true, false]) {
      const d = await phone();
      // A prior Lock so both writers have something to write/end (Codex 8249668239: seed the prior Lock).
      await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => NOW - 60_000 });
      const report = randomUUID();
      if (pinFirst) {
        await recordPinUnlock(d, { id: report, waitedMs: 0, openMinutes: 15 }, new Date(NOW));
        await enqueueDeviceCommand(d.id, "unlock", {}, { requestedBy: "parent-1", now: () => NOW });
      } else {
        await enqueueDeviceCommand(d.id, "unlock", {}, { requestedBy: "parent-1", now: () => NOW });
        await recordPinUnlock(d, { id: report, waitedMs: 0, openMinutes: 15 }, new Date(NOW));
      }
      const rows = await prisma.deviceCommand.findMany({
        where: { deviceId: d.id, type: { in: ["lock", "unlock"] } },
        select: { createdAt: true },
      });
      expect(rows.length, `pinFirst=${pinFirst}`).toBeGreaterThanOrEqual(2);
      expect(new Set(rows.map((r) => r.createdAt.getTime())).size, `distinct times pinFirst=${pinFirst}`).toBe(rows.length);
      const newest = Math.max(...rows.map((r) => r.createdAt.getTime()));
      const stored = await decision(d.id);
      expect(stored.lockState).toBe("unlocked");
      expect(stored.lockDecidedAt!.getTime()).toBe(newest);
    }
  });

  it("the PIN opening's own completed Unlock at the floor is not a later parent confirmation: time-over locks again", async () => {
    for (const [label, lockAt, expectedLock] of [
      ["floor at the opening time (was mistaken for a later confirmation)", at(0), at(15)],
      ["control, floor before the opening", at(-1), at(15)],
    ] as const) {
      const d = await phone();
      // A Lock command before the opening, and (for the floor case) a stored decision at the opening's millisecond:
      // a Lock row in the very same millisecond does not count as before the opening (createdAt < opened) and
      // stays locked, which is the careful side (Ahmed 8250218583).
      await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => at(-1).getTime() });
      await prisma.device.update({ where: { id: d.id }, data: { lockDecidedAt: lockAt } });
      const report = randomUUID();
      // Chosen PIN opening at minute 0; at the floor case the opening's own row moves one ms later.
      await recordPinUnlock(d, { id: report, waitedMs: 0, openMinutes: 15 }, at(0));
      expect((await decision(d.id)).lockState, label).toBe("unlocked");
      // The chosen time is over: the PIN's Lock closes again at the physical time-over.
      await recordPinRelock(d, { id: report, locked: true, waitedMs: 0 }, at(15));
      const afterRelock = await decision(d.id);
      expect(afterRelock.lockState, label).toBe("locked");
      expect(afterRelock.lockDecidedAt!.getTime(), label).toBe(expectedLock.getTime());

      // #287 F3 (Antigravity 8254170552): extending the opening keeps "lock" in ended (its own floor-bumped row is
      // not a later parent confirmation), so the extended time-over locks again.
      const extended = randomUUID();
      await recordPinUnlock(d, { id: extended, waitedMs: 0, openMinutes: 60 }, at(5));
      await recordPinRelock(d, { id: extended, locked: true, waitedMs: 0 }, at(65));
      expect((await decision(d.id)).lockState, label).toBe("locked");
      expect((await decision(d.id)).lockDecidedAt!.getTime(), label).toBe(at(65).getTime());
    }
  });

  it("another confirmed parent Unlock after the opening still wins over the time-over Lock", async () => {
    const d = await phone();
    await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => at(-1).getTime() });
    const report = randomUUID();
    await recordPinUnlock(d, { id: report, waitedMs: 0, openMinutes: 15 }, at(0));
    // The parent confirms an Unlock one minute into the chosen time.
    const parentUnlock = await enqueueDeviceCommand(d.id, "unlock", {}, { requestedBy: "parent-1", now: () => at(1).getTime() });
    await prisma.deviceCommand.update({ where: { id: parentUnlock.id }, data: { status: "acked", ackedAt: at(1) } });
    await recordPinRelock(d, { id: report, locked: true, waitedMs: 0 }, at(15));
    const afterRelock = await decision(d.id);
    expect(afterRelock.lockState).toBe("unlocked");
    expect(afterRelock.lockDecidedAt!.getTime()).toBe(new Date(parentUnlock.ts).getTime());
  });

  it("a rolled-back transaction keeps no decision of its own", async () => {
    const d = await phone();
    await writeLockDecision(prisma, d.id, "locked", at(0));
    await expect(prisma.$transaction(async (tx) => {
      await writeLockDecision(tx, d.id, "unlocked", at(5));
      throw new Error("simulated failure");
    })).rejects.toThrow("simulated failure");
    const after = await decision(d.id);
    expect(after.lockState).toBe("locked");
    expect(after.lockDecidedAt!.getTime()).toBe(at(0).getTime());
  });

  it("the waiting computers are woken only after the commit, and not at all after a rollback", async () => {
    const d = await phone("macos");
    await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => NOW });
    publishJsonMock.mockClear();
    await expect(prisma.$transaction(async (tx) => {
      await lockDeviceLifecycles(tx, d.childId);
      await expireEndedCommands(d.childId, tx);
      await writeEndOfProtectionLockDecision(tx, d.childId, at(1));
      expect(publishJsonMock).not.toHaveBeenCalled(); // nothing is sent before the commit
      throw new Error("rollback");
    })).rejects.toThrow("rollback");
    expect(publishJsonMock).not.toHaveBeenCalled(); // a rolled-back end wakes nobody
    expect((await decision(d.id)).lockState).toBe("locked"); // and writes no decision

    await prisma.$transaction(async (tx) => {
      await lockDeviceLifecycles(tx, d.childId);
      await expireEndedCommands(d.childId, tx);
      await writeEndOfProtectionLockDecision(tx, d.childId, at(2));
    });
    expect(publishJsonMock).not.toHaveBeenCalled(); // even a committed end sends nothing until the caller wakes
    await endCommandWaits(d.childId);
    expect(publishJsonMock).toHaveBeenCalledWith(`device:${d.id}:commands`, expect.objectContaining({ type: "protection_changed" }));
  });

  it("a Lock sent in the same moment as the end waits for the end's transaction and lands after it, never beside it", async () => {
    const d = await phone();
    const endTime = at(5);
    let release!: () => void;
    const gate = new Promise<void>((resolve) => { release = resolve; });
    let inTx!: () => void;
    const started = new Promise<void>((resolve) => { inTx = resolve; });
    const ending = prisma.$transaction(async (tx) => {
      await lockDeviceLifecycles(tx, d.childId);
      await expireEndedCommands(d.childId, tx);
      await writeEndOfProtectionLockDecision(tx, d.childId, endTime);
      inTx();
      await gate;
    }, { timeout: 20_000 });
    await started;
    // The parent's Lock arrives while the end is not yet committed: it waits on the device lifecycle lock.
    const lock = enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => endTime.getTime() });
    await new Promise((resolve) => setTimeout(resolve, 200));
    release();
    await ending;
    const created = await lock;
    const after = await decision(d.id);
    expect(after.lockState).toBe("locked");
    expect(after.lockDecidedAt!.getTime()).toBe(new Date(created.ts).getTime());
    expect(after.lockDecidedAt!.getTime()).toBeGreaterThan(endTime.getTime());
  });

  it("a time-zone change and a PIN opening at once do not deadlock: the device lifecycle locks come before the Family row", async () => {
    const d = await phone();
    await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => at(-10) });
    const report = randomUUID();
    const [zone, pin] = await Promise.all([
      chooseFamilyTimeZone({ familyId: d.child.familyId, parentId: randomUUID(), timezone: "Asia/Dubai" }),
      recordPinUnlock(d, { id: report, waitedMs: 0 }, at(0)),
    ]);
    expect(zone).toMatchObject({ ok: true });
    expect(pin.deduplicated).toBe(false);
    expect((await decision(d.id)).lockState).toBe("unlocked");
  });

  it("a Lock waiting on a protection-end transaction is refused inside its own transaction (F2)", async () => {
    const d = await phone();
    let release!: () => void;
    const gate = new Promise<void>((resolve) => { release = resolve; });
    let started!: () => void;
    const begun = new Promise<void>((resolve) => { started = resolve; });
    const ending = prisma.$transaction(async (tx) => {
      await lockDeviceLifecycles(tx, d.childId);
      await tx.consentRecord.updateMany({ where: { childId: d.childId, revokedAt: null }, data: { revokedAt: new Date() } });
      await expireEndedCommands(d.childId, tx);
      await writeEndOfProtectionLockDecision(tx, d.childId, at(1));
      started();
      await gate;
    }, { timeout: 20_000 });
    await begun;
    // The parent's Lock passed the route check before the end committed and now waits on the lifecycle lock.
    const attempt = enqueueDeviceCommand(d.id, "lock", {}, {
      requestedBy: "parent-1", now: () => at(2).getTime(), requireActiveProtection: true,
    });
    await new Promise((resolve) => setTimeout(resolve, 200));
    release();
    await ending;
    await expect(attempt).rejects.toMatchObject({ statusCode: 428 });
    const after = await decision(d.id);
    expect(after.lockState).toBe("unlocked");
    expect(after.lockDecidedAt!.getTime()).toBe(at(1).getTime());
    expect(await prisma.deviceCommand.count({ where: { deviceId: d.id, type: "lock" } })).toBe(0);
  });

  it("a stray Lock that raced past the end cannot survive a new protection start (F2 defence)", async () => {
    const d = await phone();
    // Stray pre-start state: a pending Lock row and a "locked" decision newer than the end.
    const stray = await enqueueDeviceCommand(d.id, "lock", {}, { requestedBy: "parent-1", now: () => NOW });
    await prisma.device.update({ where: { id: d.id }, data: { lockState: "locked", lockDecidedAt: new Date(NOW + 5_000) } });
    await expireCommandsBeforeNewStart(d.childId);
    const after = await decision(d.id);
    expect(after.lockState).toBe("unlocked");
    expect(after.lockDecidedAt!.getTime()).toBeGreaterThan(NOW + 5_000);
    expect((await prisma.deviceCommand.findUnique({ where: { id: stray.id } }))?.status).toBe("expired");
  });

  it("after a restore only a strictly later recorded time is taken, both directions; a record gap makes it unknown", async () => {
    const d = await phone();
    // The backup holds a Lock; the record has a newer Unlock: replay takes the Unlock.
    await writeLockDecision(prisma, d.id, "locked", at(0));
    expect(await writeLockDecision(prisma, d.id, "unlocked", at(5))).toBe(1);
    expect((await decision(d.id)).lockState).toBe("unlocked");
    // An older Lock act replayed after it changes nothing.
    expect(await writeLockDecision(prisma, d.id, "locked", at(2))).toBe(0);
    expect((await decision(d.id)).lockState).toBe("unlocked");

    // The other direction: the backup holds an older Unlock, the record a newer Lock.
    expect(await writeLockDecision(prisma, d.id, "locked", at(6))).toBe(1);
    expect(await writeLockDecision(prisma, d.id, "unlocked", at(4))).toBe(0);
    expect((await decision(d.id)).lockState).toBe("locked");

    // A record gap: doubt means unknown; the header is left out until a fresh decision with a newer time.
    await prisma.device.updateMany({ where: { id: d.id }, data: { lockState: null, lockDecidedAt: null } });
    expect(await header(d.id)).toBeNull();
    const fresh = await enqueueDeviceCommand(d.id, "unlock", {}, { requestedBy: "parent-1", now: () => NOW + 60 * 60_000 });
    expect(parseLockDecision(await header(d.id))).toEqual({
      state: "unlocked", revision: new Date(fresh.ts).getTime(), decidedAt: new Date(fresh.ts).toISOString(),
    });
  });
});
