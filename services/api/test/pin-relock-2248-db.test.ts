import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

/**
 * #2248: a phone opened with the parent PIN for a chosen time, on a real Postgres. Same loopback, trust-only database as
 * `pin-unlock-2024-db.test.ts` (OSRA_TEST_DATABASE_URL), in its own schema. Synthetic rows.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "pin_relock_2248";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The device command tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const u = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  u.searchParams.set("schema", "pin_relock_2248");
  return { prisma: new PrismaClient({ datasources: { db: { url: u.toString() } } }) };
});
vi.mock("../src/redis.js", () => ({ publishJson: vi.fn(async () => undefined) }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("../src/lib/push/notify.js", () => ({ wakeDeviceDetached: vi.fn(), notifyParentsOfAlert: vi.fn(async () => undefined) }));

const { prisma } = await import("../src/db.js");
const { publishFamilyEvent } = await import("../src/realtime/gateway.js");
const { notifyParentsOfAlert, wakeDeviceDetached } = await import("../src/lib/push/notify.js");
const { ackDeviceCommand, claimPendingCommands, enqueueDeviceCommand, expireEndedCommands } = await import("../src/lib/deviceCommands.js");
const { recordPinRelock, recordPinState, recordPinUnlock } = await import("../src/lib/pinUnlock.js");
const { runPinReturnWake } = await import("../src/jobs/pinReturnWake.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const NOW = Date.now();
const at = (minutes: number) => new Date(NOW + minutes * 60_000);

/** A paired phone with these commands confirmed 70 minutes ago; the server last heard from it `silent` minutes ago. */
async function phone(on: string[], silent = 0) {
  const family = await prisma.family.create({ data: { name: "Pin Relock Test", region: "EU" } });
  const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
  const d = await prisma.device.create({
    data: { childId: child.id, platform: "ios", model: "Test Phone", osVersion: "26", pairedAt: at(-9999), lastSeen: at(-silent) },
    include: { child: true },
  });
  for (const type of on) await command(d.id, type, -70, "acked");
  return d;
}
type Phone = Awaited<ReturnType<typeof phone>>;
const command = (deviceId: string, type: string, minute: number, status = "pending") =>
  prisma.deviceCommand.create({
    data: {
      deviceId, type, status, createdAt: at(minute), expiresAt: at(minute + 24 * 60),
      // Offered again two minutes after the phone fetched it.
      ...(status === "delivered" ? { deliveredAt: at(-4), attempts: 1 } : {}),
    },
  });

/** The phone was opened at minute `opened` and the report arrives at minute `arrives`. */
async function open(d: Phone, opened: number, arrives = opened, openMinutes: number | undefined = 15, id: string = randomUUID()) {
  await recordPinUnlock(d, { id, waitedMs: (arrives - opened) * 60_000, ...(openMinutes ? { openMinutes } : {}) }, at(arrives));
  return id;
}
const relock = (d: Phone, id: string, minute: number, arrives = minute, locked = true) =>
  recordPinRelock(d, { id, locked, waitedMs: (arrives - minute) * 60_000 }, at(arrives));
const changed = (d: Phone, id: string, minute: number, on: { screen?: boolean; internet?: boolean }, arrives = minute) =>
  recordPinState(d, { id, ...on, waitedMs: (arrives - minute) * 60_000 }, at(arrives));
/** A parent's command that the phone runs and confirms now. */
async function confirmed(d: Phone, type: string) {
  const message = await enqueueDeviceCommand(d.id, type);
  await claimPendingCommands(d.id, { ackCapable: true });
  await ackDeviceCommand(d.id, message.id, "ok");
}
/** The opening the Parent app shows; a closed one is none. */
const opening = (d: Phone) => prisma.pinOpening.findFirst({ where: { deviceId: d.id, closedAt: null } });
/** The state the Parent app reads: the newest confirmed command of the pair. */
const state = async (d: Phone, pair: string[]) =>
  prisma.deviceCommand.findFirst({ where: { deviceId: d.id, type: { in: pair }, status: "acked" }, orderBy: { createdAt: "desc" } });
const LOCK = ["lock", "unlock"], PAUSE = ["pause", "resume"], INTERNET = ["pause_internet", "resume_internet"];
const messages = (d: Phone) => vi.mocked(publishFamilyEvent).mock.calls
  .map(([, event]) => event as { type: string; payload: Record<string, unknown> })
  .filter((m) => m.payload.deviceId === d.id && m.type !== "alert");

describeDatabase("a phone opened with the parent PIN for a chosen time, on real Postgres (#2248)", () => {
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

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  /** Mutant: count the time from the arrival -> a late report promises the parent minutes that are long over. */
  it("counts the time from the tap, also when the report comes late", async () => {
    const d = await phone(["lock"], 60);
    await open(d, -10, 0);
    expect(await opening(d)).toMatchObject({ openedAt: at(-10), openUntil: at(5), ended: ["lock"], lockedAgainAt: null, wokenAt: null });
    const alert = await prisma.alert.findFirstOrThrow({ where: { deviceId: d.id } });
    expect(alert.metadata).toMatchObject({ openUntil: at(5).toISOString() });
  });

  it("without a time it stays open until a parent locks it, and a bedtime alone leaves nothing to lock", async () => {
    const d = await phone(["lock"]);
    await open(d, 0, 0, 0);
    expect(await opening(d)).toMatchObject({ openUntil: null, ended: ["lock"] });
    const bedtime = await phone([]);
    await open(bedtime, 0, 0, 0);
    expect(await opening(bedtime)).toBeNull();
    // Mutant: say `openUntil: null` here too -> the alert reads "Open until a parent locks it again" after a bedtime.
    expect((await prisma.alert.findFirstOrThrow({ where: { deviceId: bedtime.id } })).metadata).not.toHaveProperty("openUntil");
    expect((await prisma.alert.findFirstOrThrow({ where: { deviceId: d.id } })).metadata).toMatchObject({ openUntil: null });
    await open(bedtime, 1);
    expect(await opening(bedtime)).toMatchObject({ openUntil: at(16), ended: [] });
  });

  /** Mutant: keep the chosen end -> "Open until" a time in the future for a phone that locked itself at the restart. */
  it("a restart ends the chosen time", async () => {
    const d = await phone(["lock"], 5);
    await recordPinUnlock(d, { id: randomUUID(), openMinutes: 60 }, at(0));
    expect((await opening(d))!.openUntil).toEqual(at(0));
  });

  /** Ahmed, point 1. Mutant: fold a second opening into the first alert. */
  it("each opening tells the parents, also twice within the hour", async () => {
    const d = await phone(["lock"]);
    const first = await open(d, 0);
    await relock(d, first, 15);
    await open(d, 16);
    expect(await prisma.alert.count({ where: { deviceId: d.id } })).toBe(2);
    await vi.waitFor(() => expect(vi.mocked(notifyParentsOfAlert).mock.calls.filter(([, a]) => a.deviceId === d.id)).toHaveLength(2));
    expect(await opening(d)).toMatchObject({ openUntil: at(31), lockedAgainAt: null, ended: ["lock"] });
  });

  /** Ahmed on #2268. Mutant: write the row without looking -> the older one takes over, and the newer return is dropped. */
  it("the late report of an older opening never replaces a newer one", async () => {
    const d = await phone(["lock"], 60);
    const newer = await open(d, -10, 0, 60);
    await open(d, -40, 1, 15);
    expect(await opening(d)).toMatchObject({ reportId: newer, openedAt: at(-10), openUntil: at(50) });
    expect(await prisma.alert.count({ where: { deviceId: d.id } })).toBe(2);
    expect(await state(d, LOCK)).toMatchObject({ type: "unlock", createdAt: at(-10) });
    await relock(d, newer, 50);
    expect((await opening(d))!.lockedAgainAt).toEqual(at(50));
    expect(await state(d, LOCK)).toMatchObject({ type: "lock", createdAt: at(50) });
  });

  /** Mutant: delete the row of an opening that is over -> the older one stands as "Not confirmed yet" for ever. */
  it("nor does it come back after the newer one is over", async () => {
    const d = await phone([], 60);
    const newer = await open(d, -20, -20);
    await relock(d, newer, -5);
    expect(await opening(d)).toBeNull();
    await open(d, -50, 0);
    expect(await opening(d)).toBeNull();
    await prisma.pinOpening.updateMany({ where: { deviceId: d.id }, data: { openUntil: at(-5), wokenAt: null } });
    expect(await runPinReturnWake(at(0))).not.toContain(d.id);
  });

  /** Codex on #2268. Mutant: forget the earlier opening -> the phone is locked, and the Parent app reads "open". */
  it("a second choice while the time runs moves the end, and what the first PIN ended still comes back", async () => {
    const d = await phone(["lock"]);
    const first = await open(d, 0);
    const second = await open(d, 5, 5, 60);
    expect(await opening(d)).toMatchObject({ reportId: second, openUntil: at(65), ended: ["lock"] });
    await relock(d, first, 15);
    expect((await opening(d))!.lockedAgainAt).toBeNull();
    await relock(d, second, 65);
    expect((await opening(d))!.lockedAgainAt).toEqual(at(65));
    expect(await state(d, LOCK)).toMatchObject({ type: "lock", createdAt: at(65) });
    // The second choice can also be "until a parent locks it again".
    const until = await phone(["lock"]);
    await open(until, 0);
    await open(until, 5, 5, 0);
    expect(await opening(until)).toMatchObject({ openUntil: null, ended: ["lock"] });
  });

  /** Mutants: carry over whatever the row names; carry over from one that was closed or had no time. */
  it("a second choice brings back nothing the parent ended since, and nothing of an opening that is over", async () => {
    const d = await phone(["lock", "pause_internet"], 60);
    await open(d, -30, -30, 60);
    const message = await enqueueDeviceCommand(d.id, "resume_internet", {}, { now: () => NOW - 20 * 60_000 });
    await claimPendingCommands(d.id, { ackCapable: true });
    await ackDeviceCommand(d.id, message.id, "ok");
    const second = await open(d, -10);
    expect(await opening(d)).toMatchObject({ ended: ["lock"] });
    await relock(d, second, 5);
    expect(await state(d, INTERNET)).toMatchObject({ type: "resume_internet" });
    expect(await state(d, LOCK)).toMatchObject({ type: "lock" });

    const unlocked = await phone(["lock"], 60);
    await open(unlocked, -30, -30, 60);
    const unlock = await enqueueDeviceCommand(unlocked.id, "unlock", {}, { now: () => NOW - 20 * 60_000 });
    await claimPendingCommands(unlocked.id, { ackCapable: true });
    await ackDeviceCommand(unlocked.id, unlock.id, "ok");
    await open(unlocked, -10);
    expect(await opening(unlocked)).toMatchObject({ ended: [] });

    const nothingLeft = await phone(["lock"]);
    await relock(nothingLeft, await open(nothingLeft, 0), 15, 15, false);
    await open(nothingLeft, 20);
    expect(await opening(nothingLeft)).toMatchObject({ ended: [] });

    const untimed = await phone(["lock"]);
    await open(untimed, 0, 0, 0);
    await open(untimed, 20);
    expect(await opening(untimed)).toMatchObject({ ended: [] });
  });

  it("everything the PIN ended is on again, once, and open Parent apps hear it", async () => {
    const d = await phone(["lock", "pause", "pause_internet"]);
    const id = await open(d, 0);
    vi.mocked(publishFamilyEvent).mockClear();
    await relock(d, id, 15, 20);
    for (const [pair, type] of [[LOCK, "lock"], [PAUSE, "pause"], [INTERNET, "pause_internet"]] as const) {
      expect(await state(d, [...pair])).toMatchObject({ type, createdAt: at(15), result: { reason: "pin_time_over" } });
    }
    expect((await opening(d))!.lockedAgainAt).toEqual(at(15));
    expect(messages(d).map((m) => [m.type, m.payload.type])).toEqual([
      ["command_acked", "lock"], ["command_acked", "pause"], ["command_acked", "pause_internet"], ["pin_opening_changed", undefined],
    ]);
    const count = await prisma.deviceCommand.count({ where: { deviceId: d.id } });
    await relock(d, id, 16, 21);
    expect(await prisma.deviceCommand.count({ where: { deviceId: d.id } })).toBe(count);
    expect((await opening(d))!.lockedAgainAt).toEqual(at(15));
    expect(messages(d)).toHaveLength(4);
    expect(await claimPendingCommands(d.id, { ackCapable: true })).toEqual([]);
  });

  /** Mutant: write "locked" anyway -> the Parent app offers Unlock for a phone that is open. */
  it("nothing left to come back: the opening goes and the phone reads as open", async () => {
    const d = await phone(["lock"]);
    const id = await open(d, 0);
    await relock(d, id, 15, 15, false);
    expect(await opening(d)).toBeNull();
    expect(await state(d, LOCK)).toMatchObject({ type: "unlock" });
  });

  it("a bedtime or a paused internet alone isn't called locked", async () => {
    for (const on of [[], ["pause_internet"]]) {
      const d = await phone(on);
      const id = await open(d, 0);
      vi.mocked(publishFamilyEvent).mockClear();
      await relock(d, id, 15);
      expect(await opening(d)).toBeNull();
      expect(messages(d).map((m) => m.type)).toEqual([...on.map(() => "command_acked"), "pin_opening_changed"]);
      if (on.length) expect(await state(d, INTERNET)).toMatchObject({ type: "pause_internet" });
    }
  });

  /** Mutant: forget to remove the opening -> a late "locked again" undoes the parent's Unlock in the Parent app. */
  it.each([["lock", "lock"], ["unlock", "unlock"], ["pause", "unlock"], ["resume", "unlock"]])(
    "a confirmed %s from a parent ends the opening, and a later report changes nothing", async (sent, reads) => {
      const d = await phone(["lock"]);
      const id = await open(d, -5);
      const message = await enqueueDeviceCommand(d.id, sent);
      expect(await opening(d)).not.toBeNull();
      await claimPendingCommands(d.id, { ackCapable: true });
      await ackDeviceCommand(d.id, message.id, "ok");
      expect(await opening(d)).toBeNull();
      await relock(d, id, 10);
      expect(await state(d, LOCK)).toMatchObject({ type: reads });
    });

  it("a refused Lock, a Ring and the late answer to an older command leave the opening", async () => {
    const d = await phone(["lock"]);
    const old = await command(d.id, "resume", -60, "delivered");
    await open(d, -5, -5, 0);
    await ackDeviceCommand(d.id, old.id, "ok");
    for (const [type, outcome] of [["lock", "failed"], ["ring", "ok"]] as const) {
      const message = await enqueueDeviceCommand(d.id, type);
      await claimPendingCommands(d.id, { ackCapable: true });
      await ackDeviceCommand(d.id, message.id, outcome);
    }
    expect(await opening(d)).not.toBeNull();
  });

  it("internet on again while the time runs: only the Lock comes back", async () => {
    const d = await phone(["lock", "pause_internet"]);
    const id = await open(d, -5);
    const message = await enqueueDeviceCommand(d.id, "resume_internet");
    await claimPendingCommands(d.id, { ackCapable: true });
    await ackDeviceCommand(d.id, message.id, "ok");
    await relock(d, id, 10);
    expect(await state(d, INTERNET)).toMatchObject({ type: "resume_internet" });
    expect(await state(d, LOCK)).toMatchObject({ type: "lock" });
  });

  /** Mutant: give the return its own time -> it stays newer than the Unlock, and the app says "locked" for an open phone. */
  it("an Unlock sent meanwhile to a phone without internet still opens it, and reads so", async () => {
    const d = await phone(["lock"], 60);
    const unlock = await command(d.id, "unlock", 5);
    const id = await open(d, 0, 30);
    await relock(d, id, 15, 30);
    expect(await state(d, LOCK)).toMatchObject({ type: "lock" });
    expect((await claimPendingCommands(d.id, { ackCapable: true })).map((c) => c.id)).toEqual([unlock.id]);
    await ackDeviceCommand(d.id, unlock.id, "ok");
    expect(await state(d, LOCK)).toMatchObject({ type: "unlock" });
    expect(await opening(d)).toBeNull();
  });

  /** Mutant: let it wait -> it arrives after the return and opens the phone for good. */
  it("an Unlock from before the PIN ends when a time was chosen, and only then", async () => {
    for (const [minutes, expected] of [[15, "expired"], [0, "pending"]] as const) {
      const d = await phone(["lock"], 60);
      const unlock = await command(d.id, "unlock", -30);
      await open(d, 0, 0, minutes);
      expect((await prisma.deviceCommand.findUniqueOrThrow({ where: { id: unlock.id } })).status).toBe(expected);
    }
  });

  /** Mutant: count that Unlock as done -> the app reads "locked" while the phone is open, and hears of no return. */
  it("the Lock that a waiting Unlock never ended opens with the PIN and comes back", async () => {
    const d = await phone(["lock"], 60);
    await command(d.id, "unlock", -30);
    const id = await open(d, 0);
    expect(await opening(d)).toMatchObject({ ended: ["lock"], openUntil: at(15) });
    // The newest of the pair is the opening itself, not the Unlock that ran out.
    const newest = await prisma.deviceCommand.findFirst({ where: { deviceId: d.id, type: { in: LOCK } }, orderBy: { createdAt: "desc" } });
    expect(newest).toMatchObject({ type: "unlock", status: "acked", result: { reason: "parent_pin" } });
    await relock(d, id, 15);
    expect(await state(d, LOCK)).toMatchObject({ type: "lock", createdAt: at(15) });
    expect((await opening(d))!.lockedAgainAt).toEqual(at(15));

    // Fetched but not confirmed: the phone may have run it, so nothing says that a Lock was left.
    const fetched = await phone(["lock"], 60);
    await command(fetched.id, "unlock", -30, "delivered");
    await open(fetched, 0);
    expect(await opening(fetched)).toMatchObject({ ended: [] });
  });

  /** Mutant: `locked` counts for everything -> a Lock whose own end was over reads as on, with no way to see it is not. */
  it("only what came back reads as on, when the phone says which", async () => {
    for (const on of [{ screen: false, internet: true }, { screen: true, internet: false }]) {
      const d = await phone(["lock", "pause_internet"]);
      const id = await open(d, 0);
      await recordPinRelock(d, { id, locked: true, ...on, waitedMs: 0 }, at(15));
      expect(await state(d, LOCK)).toMatchObject({ type: on.screen ? "lock" : "unlock" });
      expect(await state(d, INTERNET)).toMatchObject({ type: on.internet ? "pause_internet" : "resume_internet" });
      expect((await opening(d)) !== null).toBe(on.screen);
    }
  });

  /** Mutant: take only one report per opening -> the parent reads "locked" for a phone that is open. */
  it("a Lock that came back and was lifted later reads as open, once", async () => {
    const d = await phone(["lock", "pause", "pause_internet"]);
    const id = await open(d, 0);
    await relock(d, id, 15);
    vi.mocked(publishFamilyEvent).mockClear();
    await changed(d, id, 30, { screen: false }, 40);
    expect(await state(d, LOCK)).toMatchObject({ type: "unlock", createdAt: at(30), result: { reason: "pin_return_ended" } });
    expect(await state(d, PAUSE)).toMatchObject({ type: "resume" });
    expect(await state(d, INTERNET)).toMatchObject({ type: "pause_internet" });
    expect(await opening(d)).toBeNull();
    expect(messages(d).map((m) => [m.type, m.payload.type])).toEqual([
      ["command_acked", "unlock"], ["command_acked", "resume"], ["pin_opening_changed", undefined],
    ]);
    const count = () => prisma.deviceCommand.count({ where: { deviceId: d.id } });
    const before = await count();
    await changed(d, id, 30, { screen: false }, 45);
    expect(await count()).toBe(before);
    expect(await claimPendingCommands(d.id, { ackCapable: true })).toEqual([]);
    // Both arrive together, and the internet reaches its own end after the opening is closed.
    await changed(d, id, 60, { internet: false });
    expect(await state(d, INTERNET)).toMatchObject({ type: "resume_internet" });
  });

  /** Codex on #2084, both shields. Mutant: nothing counts once the Unlock closed the opening -> the internet reads as on. */
  it("an Unlock before the whole return was reported: the internet reads as paused, and later as on", async () => {
    const d = await phone(["lock", "pause_internet"]);
    const id = await open(d, -20);
    expect(await state(d, INTERNET)).toMatchObject({ type: "resume_internet" });
    await confirmed(d, "unlock");
    await changed(d, id, -1, { internet: true }, 1);
    expect(await state(d, INTERNET)).toMatchObject({ type: "pause_internet", result: { reason: "pin_time_over" } });
    expect(await state(d, LOCK)).toMatchObject({ type: "unlock" });
    await changed(d, id, 60, { internet: false });
    expect(await state(d, INTERNET)).toMatchObject({ type: "resume_internet" });
  });

  /** Mutant: drop the look at a later word -> a late report takes back what the parent did since. */
  it("never goes against a parent's later confirmed word, a newer PIN or what the PIN didn't end", async () => {
    for (const [sent, pair] of [["lock", LOCK], ["pause", PAUSE]] as const) {
      const d = await phone(["lock"]);
      const id = await open(d, -30);
      await relock(d, id, -15);
      await confirmed(d, sent);
      await changed(d, id, -5, { screen: false }, 5);
      expect(await state(d, LOCK), sent).toMatchObject({ type: "lock" });
      expect(await state(d, [...pair])).toMatchObject({ type: sent });
    }
    const d = await phone(["lock"]);
    const first = await open(d, -30);
    await relock(d, first, -15);
    await changed(d, first, -14, { internet: true });
    expect(await state(d, INTERNET)).toBeNull();
    const second = await open(d, -10);
    await relock(d, second, 5);
    await changed(d, first, 6, { screen: false });
    await changed(d, randomUUID(), 6, { screen: false });
    expect(await state(d, LOCK)).toMatchObject({ type: "lock" });
    expect((await opening(d))!.lockedAgainAt).toEqual(at(5));
  });

  /** Mutant: give the report its own time -> it stays newer than the waiting Lock, which then reads as open. */
  it("a Lock that still waits stays the newest", async () => {
    const d = await phone(["lock"], 60);
    const id = await open(d, -60, 30);
    await relock(d, id, -45, 30);
    const lock = await command(d.id, "lock", -10);
    await changed(d, id, 0, { screen: false }, 30);
    expect(await state(d, LOCK)).toMatchObject({ type: "unlock" });
    expect((await claimPendingCommands(d.id, { ackCapable: true })).map((c) => c.id)).toEqual([lock.id]);
    await ackDeviceCommand(d.id, lock.id, "ok");
    expect(await state(d, LOCK)).toMatchObject({ type: "lock", id: lock.id });
  });

  /**
   * Codex on #2708: a confirmed screen command stops every older one that waits, also of the other name.
   * Mutant: look at one pair only -> the parent's Pause never reaches the phone.
   */
  it("neither report takes a waiting Lock, Pause, Unlock or Resume away from the phone", async () => {
    for (const on of ["lock", "pause"]) for (const sent of ["lock", "pause", "unlock", "resume"]) for (const status of ["pending", "delivered"]) {
      const name = `${on}, ${sent} ${status}`;
      // The return itself arrives after the parent's command.
      const first = await phone([on], 60);
      const a = await open(first, -40, 0);
      const early = await command(first.id, sent, -30, status);
      expect(await relock(first, a, -20, 0), name).toBe(true);
      expect((await claimPendingCommands(first.id, { ackCapable: true })).map((c) => c.id), name).toEqual([early.id]);
      // And the later report.
      const d = await phone([on], 60);
      const id = await open(d, -40, 0);
      await relock(d, id, -25, 0);
      const waiting = await command(d.id, sent, -10, status);
      expect(await changed(d, id, -5, { screen: false }, 0), name).toBe(true);
      expect(await state(d, on === "lock" ? LOCK : PAUSE), name).toMatchObject({ type: on === "lock" ? "unlock" : "resume" });
      expect((await claimPendingCommands(d.id, { ackCapable: true })).map((c) => c.id), name).toEqual([waiting.id]);
    }
  });

  /** Mutant: write it anyway -> a tie, and the waiting command is gone. */
  it("without a millisecond between them nothing is written, and the phone asks again", async () => {
    const ms = (minute: number, more: number) => new Date(at(minute).getTime() + more);
    const d = await phone(["lock"], 60);
    const id = await open(d, -40, 0);
    await relock(d, id, -25, 0);
    const waiting = await command(d.id, "pause", -25);
    await prisma.deviceCommand.update({ where: { id: waiting.id }, data: { createdAt: ms(-25, 1) } });
    const count = () => prisma.deviceCommand.count({ where: { deviceId: d.id } });
    const before = await count();
    expect(await changed(d, id, -5, { screen: false }, 0)).toBe(false);
    expect(await count()).toBe(before);
    expect((await opening(d))!.lockedAgainAt).toEqual(at(-25));
    expect((await claimPendingCommands(d.id, { ackCapable: true })).map((c) => c.id)).toEqual([waiting.id]);
    // Once that command has run out, the report finds its place.
    await prisma.deviceCommand.update({ where: { id: waiting.id }, data: { status: "expired" } });
    expect(await changed(d, id, -5, { screen: false }, 1)).toBe(true);
    expect(await state(d, LOCK)).toMatchObject({ type: "unlock" });

    const r = await phone(["lock"], 60);
    const opened = await open(r, -40, 0);
    const soon = await command(r.id, "pause", -40);
    await prisma.deviceCommand.update({ where: { id: soon.id }, data: { createdAt: ms(-40, 1) } });
    expect(await relock(r, opened, -25, 0)).toBe(false);
    expect((await opening(r))!.lockedAgainAt).toBeNull();
    expect((await claimPendingCommands(r.id, { ackCapable: true })).map((c) => c.id)).toEqual([soon.id]);
  });

  /** Mutant: only a later confirmation counts -> the report wins a tie against the parent. */
  it("a parent's confirmation at the same moment wins", async () => {
    const d = await phone(["lock"]);
    const id = await open(d, -30);
    await relock(d, id, -15);
    const sent = await command(d.id, "lock", -6, "acked");
    await prisma.deviceCommand.update({ where: { id: sent.id }, data: { ackedAt: at(-5) } });
    await changed(d, id, -5, { screen: false });
    expect(await state(d, LOCK)).toMatchObject({ type: "lock", id: sent.id });
  });

  /**
   * Codex and Ahmed on #2708: after a restart the phone has no running clock, so its report says no time.
   * Mutant: count it from the last contact -> the parent reads "open" for a phone that a parent closed.
   */
  it("a report without a time never goes against a parent's confirmed word", async () => {
    for (const type of ["lock", "pause"]) {
      const d = await phone([type], 60);
      const id = await open(d, -45, 0);
      await relock(d, id, -30, 0);
      await confirmed(d, type);
      const seen = { ...d, lastSeen: at(1) };
      await recordPinState(seen, { id, screen: false }, at(2));
      expect(await state(d, type === "lock" ? LOCK : PAUSE), type).toMatchObject({ type });
      // Without a parent's word it counts.
      const alone = await phone([type], 60);
      const opened = await open(alone, -45, 0);
      await relock(alone, opened, -30, 0);
      await recordPinState({ ...alone, lastSeen: at(1) }, { id: opened, screen: false }, at(2));
      expect(await state(alone, type === "lock" ? LOCK : PAUSE), type).toMatchObject({ type: type === "lock" ? "unlock" : "resume" });
    }
  });

  /** Two parts of the app can send the same report at once. Mutant: no check -> "internet paused" after its end. */
  it("a late copy of an earlier report doesn't bring back what ended", async () => {
    const d = await phone(["pause_internet"], 60);
    const id = await open(d, -40, 0);
    await changed(d, id, -25, { internet: true }, 0);
    await changed(d, id, -5, { internet: false }, 0);
    await changed(d, id, -1, { internet: true }, 0);
    await relock(d, id, -25, 1);
    expect(await state(d, INTERNET)).toMatchObject({ type: "resume_internet" });
  });

  /** The phone's order after a return without a place: first the return, then its end (`PinReports.flush`). */
  it("a return that had to wait and then its end leave the phone open", async () => {
    const d = await phone(["lock"], 60);
    const id = await open(d, -40, 0);
    const waiting = await command(d.id, "pause", -40);
    await prisma.deviceCommand.update({ where: { id: waiting.id }, data: { createdAt: new Date(at(-40).getTime() + 1) } });
    expect(await relock(d, id, -25, 0)).toBe(false);
    await prisma.deviceCommand.update({ where: { id: waiting.id }, data: { status: "expired" } });
    expect(await relock(d, id, -25, 1)).toBe(true);
    expect(await changed(d, id, -5, { screen: false }, 1)).toBe(true);
    expect(await state(d, LOCK)).toMatchObject({ type: "unlock" });
    expect(await opening(d)).toBeNull();
  });

  it("an unknown id changes nothing, and the end of protection removes the opening", async () => {
    const d = await phone(["lock"]);
    await open(d, 0);
    await relock(d, randomUUID(), 15);
    expect((await opening(d))!.lockedAgainAt).toBeNull();
    await expireEndedCommands(d.childId);
    expect(await opening(d)).toBeNull();
  });

  it("wakes the phone once at the end of its time, and not after it reported", async () => {
    await prisma.pinOpening.deleteMany();
    const due = await phone(["lock"]), later = await phone(["lock"]), done = await phone(["lock"]), open4ever = await phone(["lock"]), late = await phone(["lock"], 60);
    await open(due, 0);
    await open(later, 5);
    await relock(done, await open(done, 0), 14);
    await open(open4ever, 0, 0, 0);
    await open(late, -30, 0);
    vi.mocked(wakeDeviceDetached).mockClear();
    expect(await runPinReturnWake(at(14))).toEqual([]);
    const both = await Promise.all([runPinReturnWake(at(15)), runPinReturnWake(at(15))]);
    expect(both.flat()).toEqual([due.id]);
    expect(await runPinReturnWake(at(16))).toEqual([]);
    expect(vi.mocked(wakeDeviceDetached).mock.calls).toEqual([[due.id]]);
  });
});
