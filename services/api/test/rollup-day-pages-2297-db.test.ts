import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #2297 on a real Postgres: the nightly rollup goes child by child in small pages and writes exactly the minutes
 * that one read of the whole day gave. Runs on the loopback, trust-only osra_test_* database CI provides, in its
 * own schema. Synthetic rows only.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "rollup_pages_2297";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The rollup page tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "rollup_pages_2297");
  url.searchParams.set("options", "-c TimeZone=Asia/Dubai");
  const client = new PrismaClient({ datasources: { db: { url: url.toString() } } });
  // The job's own reads, seen from outside: how many rows each page brought.
  const pages: Record<string, number[]> = { child: [], activityEvent: [] };
  const counted = (model: "child" | "activityEvent") => new Proxy(client[model], {
    get(target, key) {
      if (key !== "findMany") return Reflect.get(target, key) as unknown;
      return async (args: never) => {
        const rows = (await (client[model].findMany as (a: never) => Promise<unknown[]>)(args));
        pages[model]!.push(rows.length);
        return rows;
      };
    },
  });
  const models = { child: counted("child"), activityEvent: counted("activityEvent") };
  const prisma = new Proxy(client, {
    get: (_target, key) => (key in models ? models[key as keyof typeof models] : Reflect.get(client, key) as unknown),
  });
  return { prisma, client, pages };
});
vi.mock("../src/redis.js", () => ({ getRedis: () => ({}), publishJson: vi.fn(async () => undefined) }));

const { client, pages } = (await import("../src/db.js")) as unknown as {
  client: import("@prisma/client").PrismaClient;
  pages: { child: number[]; activityEvent: number[] };
};
const { bucketEvents, rollupDay, RETENTION_PAGE_SIZE } = await import("../src/lib/usageModel.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const DAY = new Date("2026-12-25T00:00:00.000Z");
const DAY_MS = 86_400_000;

describeDatabase("the nightly rollup of app minutes in pages (#2297)", () => {
  beforeAll(async () => {
    await client.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await promisify(execFile)(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: target!.toString() }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);
  afterAll(async () => {
    await client.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await client.$disconnect();
  });
  beforeEach(async () => {
    await client.activityEvent.deleteMany();
    await client.appUsageDaily.deleteMany();
    await client.child.deleteMany();
    await client.family.deleteMany();
    await client.family.create({ data: { id: "fam", name: "Test", region: "EU" } });
    forget();
  });

  const forget = () => { pages.child.length = 0; pages.activityEvent.length = 0; };
  const children = (ids: string[]) => client.child.createMany({
    data: ids.map((id) => ({ id, familyId: "fam", displayName: id, birthYear: 2015 })),
  });
  const use = (childId: string, deviceId: string | null, at: number, payload: object, over: object = {}) =>
    ({ childId, deviceId, ts: new Date(DAY.getTime() + at), type: "app_usage", payload, ...over });
  const stored = async () => Object.fromEntries((await client.appUsageDaily.findMany({ where: { day: DAY } }))
    .map((row) => [`${row.childId}|${row.deviceId}|${row.app}`, row.minutes]));

  /** The minutes as before #2297: the whole day read once, bucketed per child and device. */
  async function inOneRead() {
    const events = await client.activityEvent.findMany({
      where: { type: "app_usage", usageLocalDay: null, ts: { gte: DAY, lt: new Date(DAY.getTime() + DAY_MS) } },
    });
    const out: Record<string, number> = {};
    for (const key of new Set(events.map((e) => `${e.childId}|${e.deviceId ?? ""}`))) {
      const own = events.filter((e) => `${e.childId}|${e.deviceId ?? ""}` === key)
        .map((e) => ({ ts: e.ts.toISOString(), type: e.type, payload: e.payload as Record<string, unknown> }));
      for (const { app, minutes } of bucketEvents(own).usage.values()) out[`${key}|${app}`] = minutes;
    }
    return out;
  }

  // Mutants: stop after the first page; no `take`; move on by time alone (rows of one instant are lost); `lte` midnight;
  // drop `usageLocalDay`; add to the old minutes instead of replacing them.
  it("one very full day gives exactly the minutes of one read, at most one page held", async () => {
    await children(["full", "other"]);
    const many = RETENTION_PAGE_SIZE * 2 + 207;
    await client.activityEvent.createMany({
      data: [
        // Seven rows share each instant, so page ends fall inside an instant.
        ...Array.from({ length: many }, (_, i) =>
          use("full", ["d1", "d2", null][i % 3]!, Math.floor(i / 7) * 60_000, { app: `app${i % 5}`, minutes: (i % 4) + 0.4 })),
        use("other", "d9", DAY_MS - 1, { app: "app0", minutes: 9 }),
        use("other", "d9", DAY_MS, { app: "app0", minutes: 100 }),
        use("other", "d9", -1, { app: "app0", minutes: 100 }),
        use("other", "d9", 1, { app: "app0", minutes: 100 }, { usageLocalDay: DAY }),
        use("other", "d9", 1, { app: "app0", minutes: 100, live: true }),
        use("other", "d9", 1, { minutes: 3 }),
        use("other", "d9", 1, { url: "x.example" }, { type: "url" }),
      ],
    });
    await client.appUsageDaily.createMany({
      data: [{ childId: "full", deviceId: "d1", day: DAY, app: "app0", minutes: 5 }, { childId: "full", deviceId: "d1", day: DAY, app: "*", minutes: 77 }],
    });
    const expected = await inOneRead();
    expect(Object.keys(expected)).toHaveLength(17);

    expect(await rollupDay(new Date(DAY.getTime() + 5 * 3_600_000))).toBe(17);
    expect(await stored()).toEqual({ ...expected, "full|d1|*": 77 });
    expect(expected).toMatchObject({ "other|d9|app0": 9, "other|d9|unknown": 3 });
    expect(pages.activityEvent).toEqual([RETENTION_PAGE_SIZE, RETENTION_PAGE_SIZE, 207, 3]);

    expect(await rollupDay(DAY)).toBe(17);
    expect(await stored()).toEqual({ ...expected, "full|d1|*": 77 });
  });

  // Mutant: one page of children only.
  it("reaches every child when there are more than one page of them", async () => {
    const ids = Array.from({ length: RETENTION_PAGE_SIZE + 7 }, (_, i) => `k${i}`);
    await children(ids);
    await client.activityEvent.createMany({ data: ids.map((id, i) => use(id, "d", i, { app: "a", minutes: i + 1 })) });
    expect(await rollupDay(DAY)).toBe(ids.length);
    expect(pages.child).toEqual([RETENTION_PAGE_SIZE, 7]);
    expect(await stored()).toEqual(Object.fromEntries(ids.map((id, i) => [`${id}|d|a`, i + 1])));
  });

  // Mutant: let the first failure end the loop, or swallow it.
  it("one child that fails doesn't stop the others, and the run still fails", async () => {
    await children(["a", "b", "c"]);
    await client.activityEvent.createMany({ data: ["a", "b", "c"].map((id) => use(id, "d", 1, { app: "x", minutes: 2 })) });
    await client.$executeRawUnsafe(`CREATE FUNCTION "${SCHEMA}".refuse_b() RETURNS trigger LANGUAGE plpgsql AS
      $$ BEGIN IF NEW."childId" = 'b' THEN RAISE EXCEPTION 'canary'; END IF; RETURN NEW; END $$`);
    await client.$executeRawUnsafe(`CREATE TRIGGER refuse_b BEFORE INSERT ON "${SCHEMA}"."AppUsageDaily"
      FOR EACH ROW EXECUTE FUNCTION "${SCHEMA}".refuse_b()`);
    try {
      await expect(rollupDay(DAY)).rejects.toThrow();
      expect(await stored()).toEqual({ "a|d|x": 2, "c|d|x": 2 });
    } finally {
      await client.$executeRawUnsafe(`DROP FUNCTION "${SCHEMA}".refuse_b() CASCADE`);
    }
    expect(await rollupDay(DAY)).toBe(3);
  });
});
