import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #2297 on a real Postgres: the nightly job takes the location out of old alerts in small pages, reads only the
 * alerts that still have one, and passes over a row that fails. Runs on the loopback, trust-only osra_test_*
 * database CI provides, in its own schema. Synthetic rows only. The session's time zone is not UTC on purpose:
 * the cutoff must not move with it.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "retention_pages_2297";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The retention page tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "retention_pages_2297");
  url.searchParams.set("options", "-c TimeZone=Asia/Dubai");
  const client = new PrismaClient({ datasources: { db: { url: url.toString() } } });
  // The job's own reads, seen from outside: how many rows each page brought.
  const pages: number[] = [];
  const prisma = new Proxy(client, {
    get(_target, key) {
      const value = Reflect.get(client, key) as unknown;
      if (key !== "$queryRaw") return value;
      return async (...args: unknown[]) => {
        const rows = await (value as (...a: unknown[]) => Promise<unknown[]>).apply(client, args);
        // The names of ADR-0097 and the fields removed with them have their own test file.
        if (!/lastActivityAt|windowTitle|child_deleted/.test(String(args[0]))) pages.push(rows.length);
        return rows;
      };
    },
  });
  return { prisma, client, pages };
});
vi.mock("../src/redis.js", () => ({ getRedis: () => ({}), publishJson: vi.fn(async () => undefined) }));

const { client, pages } = (await import("../src/db.js")) as unknown as {
  client: import("@prisma/client").PrismaClient;
  pages: number[];
};
const { applyRetention, RetentionError, RETENTION_PAGE_SIZE } = await import("../src/lib/usageModel.js");

type Tx = import("@prisma/client").Prisma.TransactionClient;
const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const NOW = new Date("2026-12-26T02:00:00.000Z");
const DAY_MS = 86_400_000;
const CUTOFF = NOW.getTime() - 30 * DAY_MS;
const PLACE = { lat: 25.2769, lng: 51.5211, accuracyM: 12, takenAt: "2026-11-01T10:00:00.000Z", ageSeconds: 60 };
const run = () => applyRetention(NOW, {} as NodeJS.ProcessEnv);

describeDatabase("the nightly removal of locations from old alerts (#2297)", () => {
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
    await client.alert.deleteMany();
    pages.length = 0;
  });

  const alert = (id: string, metadata: unknown, createdAt = new Date(CUTOFF - DAY_MS)) =>
    ({ id, severity: "critical", category: "sos", title: "t", body: "b", createdAt, metadata: metadata as object });
  const metadataOf = async (id: string) => (await client.alert.findUniqueOrThrow({ where: { id } })).metadata;

  // Mutants: stop after the first page; no LIMIT; `after` never moves; leave the key filter out of the read.
  it("cleans more rows than two pages, holds one page at most, and reads none of them again", async () => {
    const many = RETENTION_PAGE_SIZE * 2 + 7;
    await client.alert.createMany({
      data: Array.from({ length: many }, (_, i) => alert(`p${i}`, { ...PLACE, note: i })),
    });
    expect((await run()).alertLocations).toBe(many);
    expect(pages).toEqual([RETENTION_PAGE_SIZE, RETENTION_PAGE_SIZE, 7]);
    const left = await client.alert.findMany({ select: { id: true, metadata: true } });
    expect(left).toHaveLength(many);
    for (const row of left) expect(row.metadata).toEqual({ note: Number(row.id.slice(1)) });

    pages.length = 0;
    expect((await run()).alertLocations).toBe(0);
    expect(pages).toEqual([0]);
  });

  it("ends when the last page is exactly full", async () => {
    await client.alert.createMany({ data: Array.from({ length: RETENTION_PAGE_SIZE }, (_, i) => alert(`p${i}`, PLACE)) });
    expect((await run()).alertLocations).toBe(RETENTION_PAGE_SIZE);
    expect(pages).toEqual([RETENTION_PAGE_SIZE, 0]);
  });

  // Mutants: compare with the session's time zone; `<=`; look for `lat` only.
  it("keeps the 30 days to the millisecond, finds each of the five keys, and leaves other shapes alone", async () => {
    const others = { text: "lat", list: ["lat", "x"], empty: {}, nested: { place: PLACE } };
    await client.alert.createMany({
      data: [
        alert("young", PLACE, new Date(CUTOFF)),
        alert("old", PLACE, new Date(CUTOFF - 1)),
        ...Object.keys(PLACE).map((key) => alert(`only-${key}`, { [key]: null, keep: true })),
        ...Object.entries(others).map(([id, metadata]) => alert(id, metadata)),
      ],
    });
    expect((await run()).alertLocations).toBe(6);
    expect(await metadataOf("young")).toEqual(PLACE);
    expect(await metadataOf("old")).toEqual({});
    for (const key of Object.keys(PLACE)) expect(await metadataOf(`only-${key}`), key).toEqual({ keep: true });
    for (const [id, metadata] of Object.entries(others)) expect(await metadataOf(id), id).toEqual(metadata);
  });

  // Mutant: let the first failure end the loop, or swallow it.
  it("passes over a row that fails, cleans the others, and the run still says it failed", async () => {
    await client.alert.createMany({ data: ["a", "b", "c"].map((id) => alert(id, PLACE)) });
    await client.$executeRawUnsafe(`CREATE FUNCTION "${SCHEMA}".refuse_b() RETURNS trigger LANGUAGE plpgsql AS
      $$ BEGIN IF NEW.id = 'b' THEN RAISE EXCEPTION 'canary'; END IF; RETURN NEW; END $$`);
    await client.$executeRawUnsafe(`CREATE TRIGGER refuse_b BEFORE UPDATE ON "${SCHEMA}"."Alert"
      FOR EACH ROW EXECUTE FUNCTION "${SCHEMA}".refuse_b()`);
    try {
      const error = await run().catch((err: unknown) => err);
      expect(error).toBeInstanceOf(RetentionError);
      expect((error as InstanceType<typeof RetentionError>).failed).toEqual(["alert_locations"]);
      expect(JSON.stringify(error)).not.toContain("canary");
      expect(await metadataOf("a")).toEqual({});
      expect(await metadataOf("b")).toEqual(PLACE);
      expect(await metadataOf("c")).toEqual({});
    } finally {
      await client.$executeRawUnsafe(`DROP FUNCTION "${SCHEMA}".refuse_b() CASCADE`);
    }
    // The repeat takes only the row that was left.
    pages.length = 0;
    expect((await run()).alertLocations).toBe(1);
    expect(pages).toEqual([1]);
  });

  /** Runs the job while another transaction holds the rows it wants, and ends that transaction once the job waits. */
  async function runAgainst(change: (tx: Tx) => Promise<unknown>) {
    let release!: () => void;
    const held = new Promise<void>((resolve) => { release = resolve; });
    let locked!: () => void;
    const ready = new Promise<void>((resolve) => { locked = resolve; });
    const other = client.$transaction(async (tx) => {
      await change(tx);
      locked();
      await held;
    }, { timeout: 20_000 });
    await ready;
    const job = run();
    // The job has read its page and waits for a row the other transaction holds.
    await vi.waitFor(async () => {
      const [{ n }] = await client.$queryRaw<{ n: bigint }[]>`
        SELECT count(*) AS n FROM pg_stat_activity
        WHERE datname = current_database() AND wait_event_type = 'Lock' AND query LIKE '%UPDATE "Alert" SET metadata%'`;
      expect(Number(n)).toBe(1);
    }, { timeout: 10_000 });
    release();
    await other;
    return job;
  }

  // Mutant: write back the metadata that was read before the other change.
  it("keeps a change made to the alert while the job runs, also when the alert is gone", async () => {
    await client.alert.createMany({ data: ["a", "gone"].map((id) => alert(id, { ...PLACE, state: "open" })) });
    const out = await runAgainst(async (tx) => {
      await tx.alert.update({ where: { id: "a" }, data: { acknowledged: true, metadata: { ...PLACE, state: "answered" } } });
      await tx.alert.delete({ where: { id: "gone" } });
    });
    expect(out.alertLocations).toBe(1);
    const row = await client.alert.findUniqueOrThrow({ where: { id: "a" } });
    expect(row).toMatchObject({ acknowledged: true, metadata: { state: "answered" } });
    expect(await client.alert.count()).toBe(1);
  });

  // Mutant: leave the key filter out of the UPDATE.
  it("doesn't count an alert whose location was already gone when its turn came", async () => {
    await client.alert.create({ data: alert("a", { ...PLACE, state: "open" }) });
    const out = await runAgainst((tx) => tx.alert.update({ where: { id: "a" }, data: { metadata: { state: "answered" } } }));
    expect(out.alertLocations).toBe(0);
    expect(await metadataOf("a")).toEqual({ state: "answered" });
  });
});
