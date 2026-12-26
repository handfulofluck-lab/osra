import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #1133: the time zone of a computer and the parents' answer, on a real Postgres. Same loopback, trust-only database as
 * `pin-relock-2248-db.test.ts` (OSRA_TEST_DATABASE_URL), in its own schema. Synthetic rows.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "computer_zone_1133";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The computer time zone tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const u = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  u.searchParams.set("schema", "computer_zone_1133");
  return { prisma: new PrismaClient({ datasources: { db: { url: u.toString() } } }) };
});
vi.mock("../src/redis.js", () => ({ publishJson: vi.fn(async () => undefined) }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("../src/lib/push/notify.js", () => ({ wakeDeviceDetached: vi.fn(), notifyParentsOfAlert: vi.fn(async () => undefined) }));

const { prisma } = await import("../src/db.js");
const { notifyParentsOfAlert } = await import("../src/lib/push/notify.js");
const { answerComputerZone, computerZoneForRules, computerZoneQuestion, recordComputerZone } = await import("../src/lib/computerZone.js");
const { expireEndedCommands } = await import("../src/lib/deviceCommands.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const FAMILY = { timezone: "Asia/Dubai", timezoneSource: "parent" };
const START = Date.now();
const at = (minutes: number) => new Date(START + minutes * 60_000);

async function computer(platform = "windows") {
  const family = await prisma.family.create({ data: { name: "Computer Zone Test", region: "EU", ...FAMILY } });
  const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
  return prisma.device.create({
    data: { childId: child.id, platform, model: "Test Computer", osVersion: "11", pairedAt: at(-9999) },
    include: { child: true },
  });
}
type Computer = Awaited<ReturnType<typeof computer>>;
/** A check-in at this minute: what the clock says, and what the rules follow. */
const says = (d: Computer, now: string, minute = 0, follows = "Asia/Dubai") => recordComputerZone(d, { now, follows }, at(minute));
const row = (d: Computer) => prisma.computerZone.findUnique({ where: { deviceId: d.id } });
const question = async (d: Computer) => computerZoneQuestion(await row(d), FAMILY);
const alerts = (d: Computer) => prisma.alert.findMany({ where: { deviceId: d.id }, orderBy: { createdAt: "asc" } });
const SARA = { id: "parent-sara", name: "Sara" };
const OMAR = { id: "parent-omar", name: "Omar" };

describeDatabase("a computer's time zone and the parents' answer (#1133)", () => {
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
  beforeEach(() => vi.clearAllMocks());

  it("asks nothing while the clock is as it was", async () => {
    const d = await computer();
    await says(d, "Asia/Dubai");
    expect(await question(d)).toBeNull();
    expect(await alerts(d)).toHaveLength(0);
    expect(await computerZoneForRules(d.id)).toEqual({});
  });

  // Mutant: write the reported zone to `chosenZone`.
  it("a change asks with one alert, and by itself changes nothing that the computer follows", async () => {
    const d = await computer();
    await says(d, "Asia/Dubai");
    await says(d, "Asia/Tokyo", 5);
    await says(d, "Asia/Tokyo", 10);
    await says(d, "Asia/Tokyo", 500);
    expect(await question(d)).toEqual({ asked: "Asia/Tokyo", now: "Asia/Tokyo", follows: "Asia/Dubai" });
    const sent = await alerts(d);
    expect(sent).toHaveLength(1);
    expect(sent[0]).toMatchObject({
      category: "tamper", title: "The time zone on this computer was changed",
      body: "The computer now says Tokyo. Bedtime and time limits still follow Dubai. If you've moved or are traveling, switch to the new one.",
      metadata: { type: "computer_zone_changed", bodyKey: "alertBodyComputerZone", bodyParams: { newZone: "Asia/Tokyo", oldZone: "Asia/Dubai" } },
    });
    await vi.waitFor(() => expect(notifyParentsOfAlert).toHaveBeenCalledTimes(1));
    expect(await computerZoneForRules(d.id)).toEqual({});
  });

  // Mutant: no hour between two alerts.
  it("back and forth sends one alert an hour, about the zone that counts then", async () => {
    const d = await computer();
    for (let minute = 0; minute < 55; minute += 5) await says(d, minute % 10 === 0 ? "Asia/Tokyo" : "Asia/Dubai", minute);
    expect(await alerts(d)).toHaveLength(1);
    await says(d, "Europe/London", 58);
    expect(await alerts(d)).toHaveLength(1);
    expect((await question(d))?.asked).toBe("Europe/London");
    await says(d, "Europe/London", 60);
    const sent = await alerts(d);
    expect(sent).toHaveLength(2);
    expect(sent[1].metadata).toMatchObject({ bodyParams: { newZone: "Europe/London" } });
  });

  it("changed back by itself: the question goes away", async () => {
    const d = await computer();
    await says(d, "Asia/Tokyo");
    await says(d, "Asia/Dubai", 5);
    expect(await question(d)).toBeNull();
    expect(await answerComputerZone(d, SARA, "use", "Asia/Tokyo")).toEqual({ ok: false });
  });

  it("use: a computer that was offline finds the zone with its next rules, and it is written down who said so", async () => {
    const d = await computer();
    await says(d, "Asia/Tokyo");
    expect(await answerComputerZone(d, SARA, "use", "Asia/Tokyo", at(3))).toEqual({ ok: true, follows: "Asia/Tokyo" });
    expect(await question(d)).toBeNull();
    // Days later, with nothing heard from it in between.
    expect(await computerZoneForRules(d.id)).toEqual({ computerTimeZone: "Asia/Tokyo" });
    await says(d, "Asia/Tokyo", 5000);
    await says(d, "Asia/Tokyo", 5005, "Asia/Tokyo");
    expect(await question(d)).toBeNull();
    expect(await prisma.computerZoneAnswer.findMany({ where: { deviceId: d.id } })).toMatchObject([
      { askedZone: "Asia/Tokyo", answer: "use", followsZone: "Asia/Tokyo", actorName: "Sara", actorParentId: "parent-sara", answeredAt: at(3) },
    ]);
    const command = await prisma.deviceCommand.findFirst({ where: { deviceId: d.id, type: "rules_updated" } });
    expect(command?.payload).toMatchObject({ reason: "computer_zone", byName: "Sara" });
    expect((await alerts(d)).map((a) => a.acknowledged)).toEqual([true]);
  });

  it("keep: the same zone doesn't ask again, a third one does", async () => {
    const d = await computer();
    await says(d, "Asia/Tokyo");
    expect(await answerComputerZone(d, SARA, "keep", "Asia/Tokyo")).toEqual({ ok: true, follows: "Asia/Dubai" });
    await says(d, "Asia/Dubai", 70);
    await says(d, "Asia/Tokyo", 140);
    expect(await question(d)).toBeNull();
    expect(await alerts(d)).toHaveLength(1);
    await says(d, "Europe/London", 210);
    expect((await question(d))?.asked).toBe("Europe/London");
    expect(await alerts(d)).toHaveLength(2);
  });

  // Mutant: answer about the zone that counts now, not the one the parent saw.
  it("a third zone while the question is open: the answer about the second one is refused", async () => {
    const d = await computer();
    await says(d, "Asia/Tokyo");
    await says(d, "Europe/London", 5);
    for (const answer of ["use", "keep"] as const) expect(await answerComputerZone(d, SARA, answer, "Asia/Tokyo")).toEqual({ ok: false });
    expect(await computerZoneForRules(d.id)).toEqual({});
    expect((await question(d))?.asked).toBe("Europe/London");
    expect(await prisma.computerZoneAnswer.count({ where: { deviceId: d.id } })).toBe(0);
    for (const zone of ["Mars/Base", "+09:00", ""]) expect(await answerComputerZone(d, SARA, "use", zone)).toEqual({ ok: false });
  });

  it("two parents answer differently: the last one counts, in both orders", async () => {
    const d = await computer();
    await says(d, "Asia/Tokyo");
    await answerComputerZone(d, SARA, "use", "Asia/Tokyo", at(1));
    expect(await answerComputerZone(d, OMAR, "keep", "Asia/Tokyo", at(2))).toEqual({ ok: true, follows: "Asia/Dubai" });
    expect(await computerZoneForRules(d.id)).toEqual({ computerTimeZone: "Asia/Dubai" });
    expect(await question(d)).toBeNull();
    expect(await answerComputerZone(d, SARA, "use", "Asia/Tokyo", at(3))).toEqual({ ok: true, follows: "Asia/Tokyo" });
    expect(await computerZoneForRules(d.id)).toEqual({ computerTimeZone: "Asia/Tokyo" });
    const written = await prisma.computerZoneAnswer.findMany({ where: { deviceId: d.id }, orderBy: { answeredAt: "asc" } });
    expect(written.map((a) => `${a.actorName} ${a.answer} ${a.followsZone}`)).toEqual(["Sara use Asia/Tokyo", "Omar keep Asia/Dubai", "Sara use Asia/Tokyo"]);
  });

  it("nothing from a phone, and nothing for a name that is in no list", async () => {
    const phone = await computer("android");
    await says(phone, "Asia/Tokyo");
    expect(await row(phone)).toBeNull();
    const d = await computer();
    for (const bad of [null, "Asia/Tokyo", {}, { now: "Mars/Base", follows: "Asia/Dubai" }, { now: "Asia/Tokyo" }, { now: "Asia/Tokyo", follows: 4 }]) {
      await recordComputerZone(d, bad);
    }
    expect(await row(d)).toBeNull();
    // A third field changes nothing either.
    await recordComputerZone(d, { now: "Asia/Tokyo", follows: "Asia/Dubai", chosenZone: "Asia/Tokyo" });
    expect((await row(d))?.chosenZone).toBeNull();
  });

  it("when protection ends, the value goes; it goes with the computer too", async () => {
    const d = await computer();
    await says(d, "Asia/Tokyo");
    await answerComputerZone(d, SARA, "use", "Asia/Tokyo");
    await expireEndedCommands(d.childId);
    expect(await computerZoneForRules(d.id)).toEqual({});
    await says(d, "Asia/Tokyo", 5);
    await prisma.device.delete({ where: { id: d.id } });
    expect(await row(d)).toBeNull();
    expect(await prisma.computerZoneAnswer.count({ where: { deviceId: d.id } })).toBe(0);
  });
});
