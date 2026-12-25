import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * ADR-0091 (#1430) on a real Postgres: up to three different messages of one person notify at once in ten minutes, the
 * rest come in one summary, and the same message notifies once. Runs on the loopback, trust-only osra_test_* database
 * CI provides, in its own schema. Redis is a small stand-in that knows expiry, NX and XX. Made-up words only.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "three_person_1430";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The three-per-person tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "three_person_1430");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});
const clock = vi.hoisted(() => ({ now: Date.parse("2026-12-26T10:00:00.000Z"), down: false }));
const store = vi.hoisted(() => new Map<string, { value: string; until: number }>());
vi.mock("../src/redis.js", () => {
  const read = (key: string) => {
    const entry = store.get(key);
    return entry && entry.until > clock.now ? entry.value : null;
  };
  const write = (key: string, value: string, seconds: number) => {
    store.set(key, { value, until: clock.now + seconds * 1000 });
  };
  return {
    getRedis: () => ({
      get: async (key: string) => {
        if (clock.down && /^social:(told|person):/.test(key)) throw new Error("redis down");
        return read(key);
      },
      set: async (key: string, value: string, _ex: string, seconds: number, mode?: string) => {
        if ((mode === "NX" && read(key) !== null) || (mode === "XX" && read(key) === null)) return null;
        write(key, value, seconds);
        return "OK";
      },
      del: async (key: string) => (store.delete(key) ? 1 : 0),
      eval: async (script: string, _keys: number, key: string, ...args: string[]) => {
        if (script.includes("LRANGE")) { write(key, args[1]!, Number(args[2])); return []; }
        if (script.includes("'DEL'")) return read(key) === args[0] && store.delete(key) ? 1 : 0;
        // The rollover after a summary.
        const now = read(key);
        if (now !== null && !now.includes(args[0]!)) return 0;
        write(key, args[1]!, Number(args[2]));
        return 1;
      },
      lrange: async () => [],
    }),
    publishJson: vi.fn(async () => undefined), getJson: vi.fn(async () => null),
    setJson: vi.fn(async () => undefined), setJsonNx: vi.fn(async () => undefined),
  };
});
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

const { prisma } = await import("../src/db.js");
const { recordFlaggedSocialAlert } = await import("../src/lib/socialAlertWindow.js");
const { runSocialAlertSummarySweep } = await import("../src/jobs/socialAlertSummary.js");
const { setPushProviders } = await import("../src/lib/push/notify.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
type Severity = "info" | "warning" | "critical";

describeDatabase("up to three per person, each message once (ADR-0091)", () => {
  let pushes = 0;
  let line = 0;

  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await promisify(execFile)(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: target!.toString() }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);
  afterAll(async () => {
    setPushProviders(null);
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });
  beforeEach(async () => {
    store.clear();
    clock.now = Date.parse("2026-12-26T10:00:00.000Z");
    clock.down = false;
    pushes = 0;
    line = 0;
    await prisma.alert.deleteMany();
    await prisma.child.deleteMany();
    await prisma.parent.deleteMany();
    await prisma.family.deleteMany();
    await prisma.family.create({ data: { id: "fam", name: "Test", region: "EU" } });
    await prisma.child.create({ data: { id: "kid", familyId: "fam", displayName: "Kid", birthYear: 2015 } });
    await prisma.parent.create({
      data: { id: "p", familyId: "fam", email: "p@example.com", displayName: "p", passwordHash: "x", role: "owner" },
    });
    await prisma.parentPushToken.create({ data: { parentId: "p", token: "p", platform: "android" } });
    setPushProviders([{ platform: "android", send: async () => { pushes += 1; return { ok: true }; } }]);
  });

  /** One flagged message, [seconds] after the one before. Returns how many notifications it caused. */
  async function message(contact: string, text: string, over: {
    severity?: Severity; seconds?: number; uncertain?: boolean; secondCopy?: boolean; app?: string;
  } = {}) {
    clock.now += (over.seconds ?? 10) * 1000;
    const before = pushes;
    line += 1;
    const result = await recordFlaggedSocialAlert({
      childId: "kid", familyId: "fam", sourceEventId: `e${line}`, childName: "Kid", appName: over.app ?? "whatsapp", contact, text,
      contactUncertain: over.uncertain ?? false, secondCopy: over.secondCopy ?? false,
      category: "social_concern", severity: over.severity ?? "warning", concernTypes: ["cyberbullying"], now: new Date(clock.now),
    });
    expect(result.throttled).toBe(pushes === before);
    return pushes - before;
  }
  const sweep = async (minutes: number) => {
    clock.now += minutes * 60_000;
    const run = await runSocialAlertSummarySweep(new Date(clock.now), {} as NodeJS.ProcessEnv);
    return run.pushed.map(({ delta }) => delta);
  };
  const cards = async () => (await prisma.alert.findMany({ orderBy: { createdAt: "asc" } }))
    .map((a) => ({ id: a.id, count: a.attemptCount, meta: a.metadata as Record<string, any> }));

  // Mutants: another number of places; the summary counts the first three too; a summary although nothing waits.
  it("rules 1 and 2: three at once, the rest in one summary, and none when nothing waits", async () => {
    const told = [];
    for (const text of ["one", "two", "three", "four", "five"]) told.push(await message("Ali", text));
    expect(told).toEqual([1, 1, 1, 0, 0]);
    expect((await cards()).map((c) => [c.count, c.meta.waitingSourceEventIds])).toEqual([[5, ["e4", "e5"]]]);
    expect(await sweep(8)).toEqual([]);
    expect(await sweep(2)).toEqual([2]);
    expect(pushes).toBe(4);

    await message("Sara", "one", { app: "telegram" });
    await message("Sara", "two", { app: "telegram" });
    expect(pushes).toBe(6);
    expect(await sweep(11)).toEqual([]);
    expect(pushes).toBe(6);
  });

  // Mutants: three new places after a summary; none.
  it("rule 3: the summary is the first of the next three", async () => {
    for (const text of ["1", "2", "3", "4"]) await message("Ali", text);
    expect(await sweep(10)).toEqual([1]);
    expect([await message("Ali", "5"), await message("Ali", "6"), await message("Ali", "7")]).toEqual([1, 1, 0]);
    expect(await sweep(10)).toEqual([1]);
  });

  // Mutants: the serious message waits; it covers the waiting ones, which are then never told.
  it("rule 4: a more serious message notifies after the third, and the waiting one still gets its summary", async () => {
    for (const text of ["1", "2", "3", "4"]) await message("Ali", text);
    expect(await message("Ali", "5", { severity: "critical" })).toBe(1);
    expect(await message("Ali", "6", { severity: "critical" })).toBe(0);
    expect((await cards())[0]!.meta.waitingSourceEventIds).toEqual(["e4", "e6"]);
    expect(await sweep(10)).toEqual([2]);
  });

  // Mutants: a repeat notifies, takes a place, or waits for the summary; the ten minutes never end.
  it("rule 5: the same message notifies once in ten minutes and takes no place", async () => {
    expect(await message("Ali", "same  words")).toBe(1);
    expect(await message("Ali", " same words ")).toBe(0);
    expect(await message("Ali", "same words")).toBe(0);
    expect([await message("Ali", "2"), await message("Ali", "3"), await message("Ali", "4")]).toEqual([1, 1, 0]);
    expect((await cards()).map((c) => c.count)).toEqual([6]);
    expect(await sweep(10)).toEqual([1]);
    expect(await message("Ali", "same words")).toBe(1);
  });

  // Mutant: the same words from somebody else keep the first person's ten minutes open.
  it("each person's ten minutes end on their own", async () => {
    expect(await message("Ali", "x")).toBe(1);
    expect(await message("Sara", "x", { seconds: 360 })).toBe(1);
    expect(await message("Ali", "x", { seconds: 300 })).toBe(1);
    expect(await message("Sara", "x")).toBe(0);
  });

  // Mutant: digits are left out of the comparison, as in the mute template.
  it("other words, another app or the second copy of the app is another message", async () => {
    expect(await message("Ali", "meet me at 5")).toBe(1);
    expect(await message("Ali", "meet me at 6")).toBe(1);
    expect(await message("Ali", "meet me at 5", { app: "telegram" })).toBe(1);
    expect(await message("Ali", "meet me at 5", { secondCopy: true })).toBe(1);
  });

  // Mutants: a person past the places gets three of their own; second messages take places of new people.
  it("rule 6: three new people, whatever each writes; the fourth only comes in the summary", async () => {
    for (const who of ["A", "B", "C"]) {
      expect(await message(who, `hello ${who}`)).toBe(1);
      expect(await message(who, `again ${who}`)).toBe(1);
    }
    expect([await message("D", "d1"), await message("D", "d2"), await message("D", "d3")]).toEqual([0, 0, 0]);
    expect(await sweep(10)).toEqual([3]);
    expect([await message("D", "d4"), await message("D", "d5"), await message("D", "d6")]).toEqual([1, 1, 0]);
  });

  // Mutants: the review is ignored; the reviewed message counts as waiting again.
  it("after a review only later messages wait", async () => {
    for (const text of ["1", "2", "3", "4"]) await message("Ali", text);
    const [card] = await cards();
    await prisma.alert.update({
      where: { id: card!.id },
      data: { acknowledged: true, metadata: { ...card!.meta, reviewedFlaggedCount: 4 } },
    });
    expect(await message("Ali", "5", { severity: "critical" })).toBe(1);
    expect(await message("Ali", "6")).toBe(0);
    expect((await cards())[0]!.meta.waitingSourceEventIds).toEqual(["e6"]);
    expect(await sweep(10)).toEqual([1]);
  });

  // Ahmed, row 1 (24 Dec, 14:39): six reads of two messages, some without the name of the chat.
  // Mutant: only the same name is a repeat, which gives a third card, a third notification and a follow-up.
  it("six reads of two messages give two notifications and no follow-up", async () => {
    const told = [
      await message("Ali", "A", { uncertain: true }),
      await message("Ali", "B"),
      await message("", "B", { uncertain: true }),
      await message("", "A", { uncertain: true }),
      await message("", "B", { uncertain: true }),
      await message("", "A", { uncertain: true }),
    ];
    expect(told).toEqual([1, 1, 0, 0, 0, 0]);
    expect((await cards()).map((c) => c.count)).toEqual([3, 3]);
    expect(await sweep(11)).toEqual([]);
  });

  // Ahmed, row 2. Mutants: the words alone decide; a read without a name covers every name.
  it("the same words from two people are two messages, also when one read had no name", async () => {
    expect([await message("Ali", "x"), await message("Sara", "x")]).toEqual([1, 1]);
    expect(await message("", "y")).toBe(1);
    expect(await message("Ali", "y")).toBe(0);
    expect(await message("Sara", "y")).toBe(1);
    expect((await cards()).map((c) => [c.meta.contact, c.count])).toEqual([["Ali", 2], ["Sara", 2], ["", 1]]);
  });

  // Ahmed on #2239, limit 1. Mutant: an unconfirmed name is another name than the confirmed one.
  it("the same name, once unconfirmed and once confirmed, is one message", async () => {
    expect([await message("Ali", "x", { uncertain: true }), await message("Ali", "x")]).toEqual([1, 0]);
    expect([await message("Ali", "y"), await message("Ali", "y", { uncertain: true })]).toEqual([1, 0]);
    expect(await message("Sara", "x", { uncertain: true })).toBe(1);
    expect(await sweep(11)).toEqual([]);
  });

  // Limit 2. Mutant: no name counts as a different name, whichever read comes first.
  it("no name is not a different name", async () => {
    expect([await message("Ali", "x"), await message("", "x")]).toEqual([1, 0]);
    expect([await message("", "y"), await message("Ali", "y")]).toEqual([1, 0]);
    expect([await message("Ali", "z"), await message("(2 messages)", "z"), await message("\u200f ", "z")]).toEqual([1, 0, 0]);
  });

  // Limit 3. Mutants: marks, inner spaces or the count stay in the name; any bracket is cut off.
  it("names are compared without invisible marks, extra spaces and a message count", async () => {
    expect(await message("Ali Hassan", "x")).toBe(1);
    for (const same of [
      "\u200eAli Hassan\u200f", "\u2068Ali\u2069 Hassan", " Ali \u00a0 Hassan ", "Ali Hassan (2 messages)", "Ali Hassan (3 new messages)",
      "Ali Hassan (2 nouveaux messages)", "Ali Hassan (4 yeni mesaj)", "Ali Hassan (2 pesan baru)", "Ali Hassan (2 mesej)",
      "Ali Hassan (٣ رسائل)", "Ali Hassan (رسالتان)", "Ali Hassan (2 پیغامات)",
    ]) expect([same, await message(same, "x", { seconds: 1 })]).toEqual([same, 0]);
    expect(await message("Ali Hassan (work)", "x")).toBe(1);
    expect(await message("Ali Hassan (2)", "x")).toBe(1);
  });

  // Ahmed, row 3. Mutants: a repeat never notifies; every repeat of the serious message does.
  it("a more serious repeat notifies at once, and once", async () => {
    expect(await message("Ali", "x")).toBe(1);
    expect(await message("", "x", { severity: "critical" })).toBe(1);
    expect(await message("", "x", { severity: "critical" })).toBe(0);
    expect(await message("Ali", "x")).toBe(0);
    const all = await prisma.alert.findMany();
    expect(all.map((a) => [a.severity, a.attemptCount])).toEqual([["critical", 4]]);
  });

  // Codex on #2239 (8073086721): the phone reads one name in two ways, which gives two alerts for one person.
  // Mutants: each alert counts for itself; the second alert takes a place for new people, or ends ten minutes after
  // its own first message; the repeat between them matters.
  it("one person has three places over all alerts with that name, and one summary", async () => {
    const reads: Record<string, [string, boolean][]> = {
      "never changes": [["Ali", true], ["Ali", true]],
      "unconfirmed, then confirmed": [["Ali", true], ["Ali", false]],
      "confirmed, then unconfirmed": [["Ali", false], ["Ali", true]],
      "gains a message count": [["Ali", false], ["Ali (2 messages)", false]],
      "loses a message count": [["Ali (2 messages)", false], ["Ali", false]],
      "invisible marks": [["Ali", false], ["\u200eAli\u200f", true]],
    };
    for (const [row, [first, second]] of Object.entries(reads)) {
      for (const replay of [true, false]) {
        store.clear();
        await prisma.alert.deleteMany();
        const read = ([name, uncertain]: [string, boolean], text: string) => message(name, text, { uncertain });
        const told = [];
        for (const text of ["A", "B", "C"]) told.push(await read(first!, text));
        if (replay) told.push(await read(second!, "B"));
        for (const text of ["D", "E", "F"]) told.push(await read(second!, text));
        expect([row, replay, told]).toEqual([row, replay, replay ? [1, 1, 1, 0, 0, 0, 0] : [1, 1, 1, 0, 0, 0]]);
        // The first notification was 60 or 50 seconds ago.
        expect([row, await sweep(8.9)]).toEqual([row, []]);
        expect([row, replay, await sweep(0.3)]).toEqual([row, replay, [3]]);
        // The summary was the first of the next three, on whichever alert the next message lands.
        expect([row, await read(first!, "G"), await read(second!, "H"), await read(first!, "I")]).toEqual([row, 1, 1, 0]);
        expect([row, await sweep(10)]).toEqual([row, [1]]);
      }
    }
  });

  // Mutants: the first level is not remembered for the person; a second name shares the count.
  it("a higher level under the other reading notifies, and another person keeps their own three", async () => {
    for (const text of ["1", "2", "3"]) await message("Ali", text, { uncertain: true, severity: "info" });
    expect(await message("Ali", "4", { severity: "warning" })).toBe(1);
    expect(await message("Ali", "5", { severity: "warning" })).toBe(0);
    expect(await message("Ali", "6", { severity: "critical" })).toBe(1);
    const told = [];
    for (const text of ["1", "2", "3", "4"]) told.push(await message("Ali Hassan", text));
    expect(told).toEqual([1, 1, 1, 0]);
  });

  // Mutant: a person past the places for new people gets places under the other reading of the name.
  it("the second alert of a person is no new person", async () => {
    await message("A", "a");
    await message("B", "b");
    expect([await message("Ali", "1"), await message("Ali", "2", { uncertain: true })]).toEqual([1, 1]);
    expect([await message("D", "1"), await message("D", "2", { uncertain: true })]).toEqual([0, 0]);
    expect(await sweep(10)).toEqual([2]);
  });

  // Mutant: two reads in one upload count at the same time and both take the last place.
  it("messages in one upload under both readings share the places", async () => {
    await Promise.all(["1", "2", "3", "4", "5", "6"].map((text, i) => recordFlaggedSocialAlert({
      childId: "kid", familyId: "fam", sourceEventId: `u${i}`, appName: "whatsapp", contact: "Ali", contactUncertain: i % 2 === 0,
      text, category: "social_concern", severity: "warning", concernTypes: ["cyberbullying"], now: new Date(clock.now),
    })));
    expect(pushes).toBe(3);
  });

  // Mutant: an unreadable count silences.
  it("when the shared count is lost, each alert goes on with its own", async () => {
    for (const text of ["1", "2"]) await message("Ali", text);
    for (const key of store.keys()) if (key.startsWith("social:person:")) store.delete(key);
    expect([await message("Ali", "3"), await message("Ali", "4"), await message("Ali", "5", { uncertain: true })]).toEqual([1, 0, 0]);
    expect(await sweep(10)).toEqual([2]);
    // Mutant: a count that can't be read is taken for a full one.
    for (const text of ["6", "7"]) await message("Ali", text);
    clock.now += 11 * 60_000;
    for (const text of ["a", "b", "c"]) await message("Ali", text);
    clock.down = true;
    expect(await message("Ali", "d", { uncertain: true })).toBe(1);
  });

  // Mutant: the late summary gives the person new places in ten minutes that a newer message had opened.
  it("a summary that comes late does not reset newer ten minutes", async () => {
    for (const text of ["1", "2", "3", "4"]) await message("Ali", text);
    clock.now += 10 * 60_000;
    expect([await message("Ali", "5"), await message("Ali", "6"), await message("Ali", "7")]).toEqual([1, 1, 1]);
    expect(await sweep(0)).toEqual([1]);
    expect([await message("Ali", "8"), await message("Ali", "9", { uncertain: true })]).toEqual([0, 0]);
  });

  // Mutant: the older, silent alert keeps its own end, so its summary comes before the person's ten minutes are over.
  it("an alert that began with a repeat joins the ten minutes of the person", async () => {
    await message("", "x");
    expect(await message("Ali", "x")).toBe(0);
    expect(await message("Ali", "1", { uncertain: true, seconds: 300 })).toBe(1);
    expect([await message("Ali", "2"), await message("Ali", "3"), await message("Ali", "4")]).toEqual([1, 1, 0]);
    expect(await sweep(6)).toEqual([]);
    expect(await sweep(4)).toEqual([1]);
  });

  // Mutant: both copies of the app share the count.
  it("the second copy of the app counts for itself", async () => {
    for (const text of ["1", "2", "3"]) await message("Ali", text);
    expect([await message("Ali", "4", { secondCopy: true }), await message("Ali", "5")]).toEqual([1, 0]);
  });

  // Mutants: the silent card uses up places, or its first real message skips the places for new people.
  it("a card that began with a repeat still has all its places, from its first notification on", async () => {
    await message("", "x");
    expect(await message("Ali", "x")).toBe(0);
    clock.now += 5 * 60_000;
    const told = [];
    for (const text of ["1", "2", "3", "4"]) told.push(await message("Ali", text));
    expect(told).toEqual([1, 1, 1, 0]);
    expect(await sweep(6)).toEqual([]);
    // Mutant: the ten minutes on the card move, but not those in Redis: this message opens a second card.
    expect(await message("Ali", "5")).toBe(0);
    expect(await sweep(4)).toEqual([2]);

    await prisma.alert.deleteMany();
    store.clear();
    for (const who of ["", "B", "C"]) await message(who, `new ${who}`);
    expect(await message("Ali", "new ")).toBe(0);
    expect(await message("Ali", "other")).toBe(0);
    expect(await sweep(11)).toEqual([1]);
  });

  // Mutants: the words are noted before the alert is stored; two reads in one upload don't wait for each other.
  it("a try that broke off does not silence the next one, and two reads at once notify once", async () => {
    await prisma.$executeRawUnsafe(`ALTER TABLE "${SCHEMA}"."Alert" RENAME TO "AlertGone"`);
    try {
      await expect(message("Ali", "x")).rejects.toThrow();
    } finally {
      await prisma.$executeRawUnsafe(`ALTER TABLE "${SCHEMA}"."AlertGone" RENAME TO "Alert"`);
    }
    expect(await message("Ali", "x")).toBe(1);

    const input = (contact: string, id: string) => recordFlaggedSocialAlert({
      childId: "kid", familyId: "fam", sourceEventId: id, appName: "whatsapp", contact, text: "at once", category: "social_concern",
      severity: "warning", concernTypes: ["cyberbullying"], now: new Date(clock.now),
    });
    pushes = 0;
    await Promise.all([input("Sara", "s1"), input("", "s2"), input("Sara", "s3")]);
    expect(pushes).toBe(1);
  });

  // Codex on #2232. Mutants: the seen lines are counted by position instead of by the waiting ids; all lines of the
  // alert must be seen; or any one seen line is enough. The urgent fifth message stands behind the waiting one, so
  // positions would name the wrong lines.
  it("with seen lines on, only having seen the waiting message spares the summary", async () => {
    const on = { SUMMARY_SKIPS_SEEN_LINES_ENABLED: "true" } as NodeJS.ProcessEnv;
    for (const [saw, rounds] of [[["e1", "e2", "e3"], 1], [["e1", "e2", "e3", "e5"], 1], [["e1"], 1], [["e4"], 0]] as const) {
      store.clear();
      line = 0;
      await prisma.alert.deleteMany();
      await prisma.socialEvent.deleteMany();
      for (const id of ["e1", "e2", "e3", "e4", "e5"]) {
        await prisma.socialEvent.create({ data: { id, childId: "kid", app: "whatsapp" } });
      }
      for (const text of ["1", "2", "3", "4"]) await message("Ali", text);
      expect(await message("Ali", "5", { severity: "critical" })).toBe(1);
      // An urgent alert is never skipped, whoever saw what. Take the level back to test the lines alone.
      await prisma.alert.updateMany({ data: { severity: "warning" } });
      await prisma.socialLineSeen.createMany({ data: saw.map((socialEventId) => ({ parentId: "p", socialEventId })) });
      pushes = 0;
      clock.now += 10 * 60_000;
      await runSocialAlertSummarySweep(new Date(clock.now), on);
      expect(pushes).toBe(rounds);
    }
  });

  // Rule 8. Mutant: an unreadable note counts as a repeat, or stops the alert.
  it("when Redis can't say whether the words were told, the parent is notified", async () => {
    expect(await message("Ali", "x")).toBe(1);
    clock.down = true;
    expect(await message("Ali", "x")).toBe(1);
  });

  it("a row from before this change: the first was told, the rest was waiting", async () => {
    for (const text of ["1", "2", "3", "4"]) await message("Ali", text);
    const [card] = await cards();
    const { noticesLeft: _left, waitingSourceEventIds: _ids, ...old } = card!.meta;
    await prisma.alert.update({ where: { id: card!.id }, data: { metadata: { ...old, pushedCount: 1 } } });
    // The old server didn't count by person.
    for (const key of store.keys()) if (key.startsWith("social:person:")) store.delete(key);
    expect(await message("Ali", "5")).toBe(1);
    expect((await cards())[0]!.meta).toMatchObject({ waitingSourceEventIds: ["e2", "e3", "e4"], noticesLeft: 1, pushedCount: 2 });
    expect(await sweep(10)).toEqual([3]);
  });

  // Mutant: the key or the note holds the words or the name.
  it("the note holds no words and no name", async () => {
    await message("Alibaba", "secretwords");
    const told = [...store].filter(([key]) => /^social:(told|person):/.test(key));
    expect(told).toHaveLength(2);
    expect(JSON.stringify(told).toLowerCase()).not.toMatch(/alibaba|secretwords/);
    expect(told.map(([, { until }]) => until - clock.now)).toEqual([600_000, 600_000]);
  });
});
