import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

/**
 * #2024: what a parent PIN on a locked phone does to the commands that wait on the server, on a real Postgres. Runs on
 * the loopback, trust-only osra_test_* database CI provides (OSRA_TEST_DATABASE_URL), in its own schema. Synthetic rows.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "pin_unlock_2024";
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
  const raw = process.env.OSRA_TEST_DATABASE_URL;
  let url = "postgresql://postgres@127.0.0.1:5432/osra_test_unused";
  if (raw) {
    const u = new URL(raw);
    u.searchParams.set("schema", "pin_unlock_2024");
    url = u.toString();
  }
  return { prisma: new PrismaClient({ datasources: { db: { url } } }) };
});
vi.mock("../src/redis.js", () => ({ publishJson: vi.fn(async () => undefined) }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("../src/lib/push/notify.js", () => ({ wakeDeviceDetached: vi.fn(), notifyParentsOfAlert: vi.fn(async () => undefined) }));

const { prisma } = await import("../src/db.js");
const { publishFamilyEvent } = await import("../src/realtime/gateway.js");
const { notifyParentsOfAlert } = await import("../src/lib/push/notify.js");
const { ackDeviceCommand, claimPendingCommands, enqueueDeviceCommand, listDeviceCommands } = await import("../src/lib/deviceCommands.js");
const { requestChildInternet } = await import("../src/lib/childInternet.js");
const { recordPinUnlock } = await import("../src/lib/pinUnlock.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";

const NOW = Date.now();
const ago = (minutes: number) => new Date(NOW - minutes * 60_000);

/** A paired phone the server last heard from `silent` minutes ago. */
async function device(silent: number) {
  const family = await prisma.family.create({ data: { name: "Pin Unlock Test", region: "EU" } });
  const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
  return prisma.device.create({
    data: { childId: child.id, platform: "ios", model: "Test Phone", osVersion: "26", pairedAt: ago(9999), lastSeen: ago(silent) },
    include: { child: true },
  });
}
const command = (deviceId: string, type: string, minutesAgo: number, status = "pending") =>
  prisma.deviceCommand.create({
    data: { deviceId, type, status, createdAt: ago(minutesAgo), expiresAt: new Date(ago(minutesAgo).getTime() + 24 * 3600_000) },
  });
const status = async (id: string) => (await prisma.deviceCommand.findUniqueOrThrow({ where: { id } })).status;
const newest = (deviceId: string, types: string[]) =>
  prisma.deviceCommand.findFirstOrThrow({ where: { deviceId, type: { in: types } }, orderBy: { createdAt: "desc" } });
const unlock = (d: Awaited<ReturnType<typeof device>>, waited: number | undefined, id: string = randomUUID()) =>
  recordPinUnlock(d, { id, ...(waited === undefined ? {} : { waitedMs: waited * 60_000 }) }, new Date(NOW));

describeDatabase("a parent PIN on a locked phone, on real Postgres (#2024)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const throughCmd = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      throughCmd ? process.env.ComSpec ?? "cmd.exe" : pnpm,
      throughCmd ? ["/d", "/s", "/c", pnpm, ...args] : args,
      { cwd: apiRoot, env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  /** Mutants: end every waiting Lock; end none. */
  it("ends the Lock, Pause and paused internet from before the PIN, and leaves a newer one", async () => {
    const d = await device(120);
    const old = [await command(d.id, "lock", 60), await command(d.id, "pause", 60), await command(d.id, "pause_internet", 60, "delivered")];
    const other = await command(d.id, "ring", 5);
    const newer = await command(d.id, "lock", 10);
    await unlock(d, 30);
    for (const c of old) expect(await status(c.id)).toBe("expired");
    expect((await claimPendingCommands(d.id, { ackCapable: true })).map((c) => c.id)).toEqual([newer.id, other.id]);
    expect((await newest(d.id, ["lock", "unlock"])).type).toBe("lock");
    expect(await newest(d.id, ["pause", "resume"])).toMatchObject({ type: "resume", status: "acked" });
    expect(await newest(d.id, ["pause_internet", "resume_internet"])).toMatchObject({ type: "resume_internet", status: "acked" });
  });

  it("a Lock the phone already ran reads as ended, and nothing is written where nothing was on", async () => {
    const d = await device(60);
    const lock = await command(d.id, "lock", 70, "acked");
    await unlock(d, 30);
    expect(await status(lock.id)).toBe("acked");
    expect(await newest(d.id, ["lock", "unlock"])).toMatchObject({ type: "unlock", status: "acked", result: { reason: "parent_pin" } });
    expect(await prisma.deviceCommand.count({ where: { deviceId: d.id } })).toBe(2);
    expect(await claimPendingCommands(d.id, { ackCapable: true })).toEqual([]);
  });

  /** Mutant: skip every command past its `expiresAt` -> the Parent app says "locked" for ever. */
  it("a Lock confirmed two days ago gets its ending, also behind one that never reached the phone", async () => {
    const d = await device(60);
    await command(d.id, "lock", 48 * 60, "acked");
    await command(d.id, "lock", 40 * 60);
    await command(d.id, "pause", 48 * 60);
    await unlock(d, 30);
    expect(await newest(d.id, ["lock", "unlock"])).toMatchObject({ type: "unlock", status: "acked", result: { reason: "parent_pin" } });
    expect((await newest(d.id, ["pause", "resume"])).type).toBe("pause"); // it never ran, so nothing ended
  });

  /** Mutant: run the ending again for a known id -> the parent's new Lock is lost. */
  it("a repeated report changes nothing and pushes once, also when both arrive together", async () => {
    const d = await device(60);
    const id = randomUUID();
    const both = await Promise.all([unlock(d, 30, id), unlock(d, 30, id)]);
    expect(both.map((r) => r.deduplicated).sort()).toEqual([false, true]);
    const lock = await command(d.id, "lock", 5);
    await unlock(d, 0, id);
    expect(await status(lock.id)).toBe("pending");
    expect(await prisma.alert.count({ where: { deviceId: d.id } })).toBe(1);
    // Pushes leave after the answer, so one of an earlier test may still arrive: count this phone's.
    const pushes = () => vi.mocked(notifyParentsOfAlert).mock.calls.filter(([, alert]) => alert.deviceId === d.id);
    await vi.waitFor(() => expect(pushes()).toHaveLength(1));
    // The family can switch pushes off; this one still arrives, like the disconnect with the PIN.
    expect(pushes()[0][3]).toEqual({ bypassPrefs: true });
  });

  /** The `command_acked` messages of this phone, in the order of `ENDS`. */
  const acked = (deviceId: string) =>
    vi.mocked(publishFamilyEvent).mock.calls
      .map(([familyId, event]) => ({ familyId, ...(event as { type: string; payload: Record<string, unknown> }) }))
      .filter((m) => m.type === "command_acked" && m.payload.deviceId === deviceId);

  /** #2249. Mutants: send nothing -> an open Parent app keeps "Lock"; send it for every pair; send it again on a repeat. */
  it("tells an open Parent app each ending once, and nothing where nothing was on", async () => {
    const d = await device(60);
    await command(d.id, "lock", 70, "acked");
    await command(d.id, "pause_internet", 70, "acked");
    const id = randomUUID();
    await unlock(d, 30, id);
    const endings = [await newest(d.id, ["lock", "unlock"]), await newest(d.id, ["pause_internet", "resume_internet"])];
    expect(endings.map((c) => c.type)).toEqual(["unlock", "resume_internet"]);
    const messages = endings.map((c) => ({
      familyId: d.child.familyId,
      type: "command_acked",
      payload: { deviceId: d.id, commandId: c.id, type: c.type, status: "acked", childId: d.childId },
    }));
    expect(acked(d.id)).toHaveLength(2);
    expect(acked(d.id)).toEqual(expect.arrayContaining(messages));
    await unlock(d, 30, id);
    expect(acked(d.id)).toHaveLength(2);

    const open = await device(60);
    await unlock(open, 30);
    expect(acked(open.id)).toEqual([]);
  });

  /** #2249. Mutants: wait for the message -> the phone's report hangs; let its error through -> the report fails. */
  it("a message that fails or never ends doesn't hold up the report", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const plain = vi.mocked(publishFamilyEvent).getMockImplementation()!;
    try {
      for (const broken of [() => Promise.reject(new Error("no redis")), () => new Promise<number>(() => undefined)]) {
        vi.mocked(publishFamilyEvent).mockImplementation(broken);
        const d = await device(60);
        await command(d.id, "lock", 70, "acked");
        expect(await unlock(d, 30)).toEqual({ deduplicated: false });
        expect(acked(d.id)).toHaveLength(1);
        expect(await newest(d.id, ["lock", "unlock"])).toMatchObject({ type: "unlock", status: "acked" });
      }
      await vi.waitFor(() => expect(warn).toHaveBeenCalledWith(expect.stringContaining("errorKind=Error")));
    } finally {
      vi.mocked(publishFamilyEvent).mockImplementation(plain);
      warn.mockRestore();
    }
  });

  it("after a restart it counts from the last contact, so a Lock sent since then stays", async () => {
    const d = await device(60);
    const before = await command(d.id, "lock", 70, "delivered");
    const since = await command(d.id, "lock", 50);
    await unlock(d, undefined);
    expect(await status(before.id)).toBe("expired");
    expect(await status(since.id)).toBe("pending");
  });

  /** Mutant: compare the commands with the shown time -> an SOS sent just before this report ends the newer Lock. */
  it("shows parents no time before the last contact, and a contact just before does not end a newer Lock", async () => {
    const d = await device(1);
    const newer = await command(d.id, "lock", 10);
    await unlock(d, 30);
    expect(await status(newer.id)).toBe("pending");
    const alert = await prisma.alert.findFirstOrThrow({ where: { deviceId: d.id } });
    expect(alert).toMatchObject({ category: "tamper", severity: "warning" });
    expect(alert.metadata).toMatchObject({
      type: "unlocked_by_parent_pin",
      unlockedAt: ago(1).toISOString(),
      bodyKey: "alertBodyUnlockedByParentPin",
      bodyParams: { model: "Test Phone" },
    });
  });

  const poll = async (deviceId: string) => (await claimPendingCommands(deviceId, { ackCapable: true })).map((c) => c.type);
  /** Five minutes pass: everything handed out and not confirmed is due again. */
  const later = (deviceId: string) =>
    prisma.deviceCommand.updateMany({ where: { deviceId, deliveredAt: { not: null } }, data: { deliveredAt: new Date(Date.now() - 300_000) } });
  /** The phone takes it and doesn't run it, until the server gives up. */
  const skipUntilGivenUp = async (deviceId: string, type: string) => {
    for (let i = 0; i < 3; i++) {
      expect(await poll(deviceId)).toEqual([type]);
      await later(deviceId);
    }
    expect(await poll(deviceId)).toEqual([]);
  };

  /** Mutants: leave the tries as they are; reset them again for the same report; do nothing on a repeat. */
  it("a Lock the phone skipped while the report waited runs after it, with new tries once per report", async () => {
    const d = await device(60);
    const id = randomUUID();
    await enqueueDeviceCommand(d.id, "lock");
    await skipUntilGivenUp(d.id, "lock");
    await unlock(d, 30, id);
    await skipUntilGivenUp(d.id, "lock");
    await unlock(d, 30, id);
    expect(await poll(d.id)).toEqual([]);
    // The answer got lost, so the phone skipped this one as well.
    await enqueueDeviceCommand(d.id, "pause_internet");
    await skipUntilGivenUp(d.id, "pause_internet");
    await unlock(d, 30, id);
    expect(await poll(d.id)).toEqual(["pause_internet"]);
  });

  /** Mutant: remember only the newest report -> a late copy of an earlier one gives a third round of tries. */
  it.each(["lock", "pause", "pause_internet"])("a late copy of an earlier report gives a newer %s no extra tries", async (type) => {
    const d = await device(60);
    const [first, second] = [randomUUID(), randomUUID()];
    await enqueueDeviceCommand(d.id, type);
    await skipUntilGivenUp(d.id, type);
    await unlock(d, 40, first);
    await skipUntilGivenUp(d.id, type);
    await unlock(d, 30, second);
    await skipUntilGivenUp(d.id, type);
    await unlock(d, 40, first);
    expect(await poll(d.id)).toEqual([]);
    await unlock(d, 30, second);
    expect(await poll(d.id)).toEqual([]);
    expect(await prisma.alert.count({ where: { deviceId: d.id } })).toBe(2);
  });

  /** Mutant: a repeat renews only what no report has renewed -> the second report's answer got lost, and so does the Lock. */
  it.each(["lock", "pause", "pause_internet"])("a repeated report renews a %s once that only another report has renewed", async (type) => {
    const d = await device(60);
    const [first, second] = [randomUUID(), randomUUID()];
    await unlock(d, 30, second);
    await enqueueDeviceCommand(d.id, type);
    await skipUntilGivenUp(d.id, type);
    await unlock(d, 40, first);
    await skipUntilGivenUp(d.id, type);
    await unlock(d, 30, second);
    await skipUntilGivenUp(d.id, type);
    await unlock(d, 30, second);
    await unlock(d, 40, first);
    expect(await poll(d.id)).toEqual([]);
  });

  it("the same report twice at the same time renews a Lock once", async () => {
    const d = await device(60);
    const id = randomUUID();
    await enqueueDeviceCommand(d.id, "lock");
    await skipUntilGivenUp(d.id, "lock");
    await Promise.all([unlock(d, 30, id), unlock(d, 30, id)]);
    const [row] = await prisma.deviceCommand.findMany({ where: { deviceId: d.id, type: "lock" } });
    expect(row.result).toEqual({ pinReports: [id] });
    await skipUntilGivenUp(d.id, "lock");
    await unlock(d, 30, id);
    expect(await poll(d.id)).toEqual([]);
  });

  /** Mutants: leave the older one open -> two minutes later the phone closes, or opens, again; do it one way only. */
  const pairs = [["lock", "unlock"], ["pause", "resume"], ["pause_internet", "resume_internet"]];
  it.each([...pairs, ...pairs.map(([held, ending]) => [ending, held])])(
    "an older %s never comes after %s", async (held, ending) => {
      const together = await device(60);
      await enqueueDeviceCommand(together.id, held);
      await enqueueDeviceCommand(together.id, ending);
      expect(await poll(together.id)).toEqual([ending]);
      const [open] = await listDeviceCommands(together.id);
      await ackDeviceCommand(together.id, open.id, "ok");
      await later(together.id);
      expect(await poll(together.id)).toEqual([]);

      const lostAnswer = await device(60);
      await enqueueDeviceCommand(lostAnswer.id, held);
      expect(await poll(lostAnswer.id)).toEqual([held]);
      await enqueueDeviceCommand(lostAnswer.id, ending);
      await later(lostAnswer.id);
      expect(await poll(lostAnswer.id)).toEqual([ending]);
    });

  it("the internet switch of the whole child does the same, on every phone", async () => {
    const d = await device(60);
    await requestChildInternet(d.childId, true);
    expect(await poll(d.id)).toEqual(["pause_internet"]);
    await requestChildInternet(d.childId, false);
    await later(d.id);
    expect(await poll(d.id)).toEqual(["resume_internet"]);
  });

  /** Mutant: leave the time to the database -> two taps in one millisecond have no order, and either can come out newest. */
  it.each([["lock", "unlock"], ["pause", "resume"], ["pause_internet", "resume_internet"]])(
    "%s and %s sent in the same millisecond, or by a server whose clock is behind, keep the order they were sent in",
    async (held, ending) => {
      const d = await device(60);
      const at = Date.now();
      for (const [type, now] of [[held, at], [ending, at], [held, at - 5000], [ending, at - 5000]] as const) {
        await enqueueDeviceCommand(d.id, type, {}, { now: () => now });
        expect((await listDeviceCommands(d.id))[0].type).toBe(type);
      }
      const rows = await listDeviceCommands(d.id);
      expect(rows.map((c) => c.createdAt.getTime() - at)).toEqual([3, 2, 1, 0]);
      expect(await poll(d.id)).toEqual([ending]);
    });

  /** Mutant: write the Unlock as done -> the Parent app says "open" while the phone is offline and locked. */
  it("an Unlock for a phone without internet reads as waiting", async () => {
    const d = await device(60);
    await enqueueDeviceCommand(d.id, "lock");
    await poll(d.id);
    await enqueueDeviceCommand(d.id, "unlock");
    expect((await listDeviceCommands(d.id)).map((c) => [c.type, c.status])).toEqual([["unlock", "pending"], ["lock", "expired"]]);
  });

  /** Mutant: refuse the late answer -> the phone is locked and the Parent app doesn't say so. */
  it("a Lock the phone confirms after the Unlock was sent still counts as run, until the Unlock is confirmed", async () => {
    const d = await device(60);
    const lock = await enqueueDeviceCommand(d.id, "lock");
    await poll(d.id);
    await enqueueDeviceCommand(d.id, "unlock");
    expect(await ackDeviceCommand(d.id, lock.id, "ok")).toMatchObject({ status: "acked" });
    expect(await ackDeviceCommand(d.id, lock.id, "failed")).toBeNull();
    expect((await listDeviceCommands(d.id)).map((c) => [c.type, c.status])).toEqual([["unlock", "pending"], ["lock", "acked"]]);
    expect(await poll(d.id)).toEqual(["unlock"]);
  });
});
