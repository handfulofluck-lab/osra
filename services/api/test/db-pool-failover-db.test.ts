import { readFileSync } from "node:fs";
import net from "node:net";
import Fastify from "fastify";
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from "vitest";

/**
 * #1503: the process gets a working connection pool back after the database went away, on a real Postgres. A small
 * TCP relay stands between Prisma and Postgres. `cut()` does what an RDS failover does to a client: open sockets go
 * silent for good (no close, no reset), and new ones are refused or left without an answer until `restore()`.
 * Runs on the loopback, trust-only osra_test_* database CI provides. Only `SELECT`s, no table is touched.
 *
 * Mutant: let `replacePrismaPool` call `$disconnect()` on the client in use, as #1327 did. The first two tests then
 * fail, because no query of the process is answered again.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The pool failover tests require a dedicated, trust-only osra_test_* database on loopback");
}
const describeDatabase = target ? describe.sequential : describe.skip;

const POOL = 3;
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

class Relay {
  private links = new Set<{ silent: boolean; drop: () => void }>();
  private sockets = new Set<net.Socket>();
  private newConnections: "relay" | "silent" | "refuse" = "relay";
  private server = net.createServer((client) => {
    client.on("error", () => undefined);
    this.sockets.add(client);
    if (this.newConnections === "refuse") { client.destroy(); return; }
    const link = { silent: this.newConnections === "silent", drop: () => { client.destroy(); } };
    this.links.add(link);
    if (link.silent) return;
    const upstream = net.connect(Number(target!.port || 5432), target!.hostname);
    upstream.on("error", () => undefined);
    client.on("data", (d) => { if (!link.silent) upstream.write(d); });
    upstream.on("data", (d) => { if (!link.silent) client.write(d); });
    client.on("close", () => upstream.destroy());
    upstream.on("close", () => { if (!link.silent) client.destroy(); });
  });
  async start(): Promise<number> {
    await new Promise<void>((r) => this.server.listen(0, "127.0.0.1", r));
    return (this.server.address() as net.AddressInfo).port;
  }
  cut(newConnections: "silent" | "refuse"): void {
    this.newConnections = newConnections;
    for (const link of this.links) link.silent = true;
  }
  restore(): void { this.newConnections = "relay"; }
  /** What the system does in the end with a socket that nobody answers. */
  dropSilent(): void { for (const link of this.links) if (link.silent) link.drop(); }
  /** Really closes every socket, so that no client is left waiting when the test worker ends. */
  stop(): void { this.server.close(); for (const s of this.sockets) s.destroy(); }
}

describeDatabase("a new pool after the database went away (#1503)", () => {
  const relay = new Relay();
  let db: typeof import("../src/db.js");
  let handler: typeof import("../src/lib/errorHandler.js");
  const before = process.env.DATABASE_URL;

  beforeAll(async () => {
    const url = new URL(target!.toString());
    url.hostname = "127.0.0.1";
    url.port = String(await relay.start());
    url.search = `?connection_limit=${POOL}&pool_timeout=1&connect_timeout=1`;
    process.env.DATABASE_URL = url.toString();
    db = await import("../src/db.js");
    handler = await import("../src/lib/errorHandler.js");
  });
  afterEach(() => relay.restore());
  afterAll(async () => {
    relay.stop();
    await db.prisma.$disconnect();
    await sleep(500);
    if (before === undefined) delete process.env.DATABASE_URL; else process.env.DATABASE_URL = before;
  });

  const answers = (ms: number) => Promise.race([
    db.prisma.$queryRaw`SELECT 1`.then(() => "answer", (e: { code?: string }) => e.code ?? "error"),
    sleep(ms).then(() => "no answer"),
  ]);
  /** Every slot of the pool waits for an answer when the sockets go silent. */
  async function cutWithWorkInProgress(newConnections: "silent" | "refuse"): Promise<void> {
    for (let i = 0; i < POOL; i++) void db.prisma.$queryRaw`SELECT pg_sleep(0.5)::text`.catch(() => undefined);
    await sleep(200);
    relay.cut(newConnections);
  }

  // Mutants: silence the driver, double count P2024, or drift from the live alarm filter.
  it("emits exactly one fixed alarm line for a pool wait outside a request", async () => {
    const tf = readFileSync(new URL("../../../infra/terraform/env/load_test_alarms.tf", import.meta.url), "utf8");
    const filter = tf.split('resource "aws_cloudwatch_log_metric_filter" "prisma_pool_timeout" {')[1].split("metric_transformation")[0];
    const pattern = JSON.parse(filter.match(/^\s*pattern\s*=\s*(.+)$/m)![1]) as string;
    const output = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      // Each transaction holds one slot. Only the last arrival tries a query outside its transaction.
      let entered = 0;
      let release!: () => void;
      const done = new Promise<void>((resolve) => { release = resolve; });
      const attempts = Array.from({ length: POOL }, () => db.prisma.$transaction(async () => {
        if (++entered < POOL) return done;
        try {
          await expect(db.prisma.$queryRaw`SELECT 1`).rejects.toMatchObject({ code: "P2024" });
        } finally { release(); }
      }));
      await Promise.all(attempts);
      expect(output.mock.calls).toEqual([[JSON.parse(pattern)]]);
    } finally { output.mockRestore(); }
  }, 10_000);

  it("a pool whose sockets all went silent stays stuck by itself, and a replacement answers at once", async () => {
    expect(await answers(2_000)).toBe("answer");
    await cutWithWorkInProgress("silent");
    const replacement = db.replacePrismaPool({ probeTimeoutMs: 1_500, probePauseMs: 100, retireAfterMs: 300 });
    expect(replacement).not.toBeNull();
    expect(db.replacePrismaPool()).toBeNull(); // one at a time
    await sleep(1_500);
    // While the database is away, requests still get their error instead of hanging.
    expect(await answers(3_000)).toBe("P2024");
    relay.restore();
    expect(await replacement).toBeGreaterThan(1);
    expect(await answers(1_000)).toBe("answer");
    expect(await Promise.all(Array.from({ length: POOL * 2 }, () => answers(1_000)))).toEqual(Array(POOL * 2).fill("answer"));
    // The old pool still waits for its silent sockets. It counts until they are gone, however long that takes.
    await sleep(1_000);
    expect(db.replacePrismaPool()).toBeNull();
    relay.dropSilent();
    await sleep(500); // closed now, so the next test may replace again
  }, 15_000);

  it("a transaction still running on the old pool finishes and commits after the switch", async () => {
    let switched = false;
    const running = db.prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT 1`;
      switched = (await db.replacePrismaPool({ retireAfterMs: 1_000 })) === 1;
      expect(db.replacePrismaPool()).toBeNull(); // never a third pool while the old one is open
      return tx.$queryRaw<Array<{ n: number }>>`SELECT 7 AS n`;
    });
    expect(await running).toEqual([{ n: 7 }]);
    expect(switched).toBe(true);
    await sleep(1_300); // the old client is closed now; the one in use is not affected
    expect(await answers(1_000)).toBe("answer");
  }, 10_000);

  it("the error handler starts it: 503 while the database is away, 200 soon after it is back", async () => {
    const lines: string[] = [];
    const app = Fastify({ logger: { level: "warn", stream: { write: (l: string) => { lines.push(JSON.parse(l).msg); } } } });
    handler.registerErrorHandler(app);
    app.get("/x", async () => db.prisma.$queryRaw`SELECT 1 AS ok`);
    await cutWithWorkInProgress("refuse");
    const { PrismaClientInitializationError } = (await import("@prisma/client")).Prisma;
    app.get("/refused", async () => { throw new PrismaClientInitializationError("Can't reach database server", "5", "P1001"); });
    expect((await app.inject({ url: "/refused" })).statusCode).toBe(503);
    expect((await app.inject({ url: "/x" })).statusCode).toBe(503);
    relay.restore();
    const back = Date.now();
    let status = 0;
    while (status !== 200 && Date.now() - back < 10_000) {
      status = (await app.inject({ url: "/x" })).statusCode;
      if (status !== 200) await sleep(100);
    }
    expect(status).toBe(200);
    await vi.waitFor(() => expect(lines.filter((l) => l.startsWith("Prisma connection pool")))
      .toEqual(["Prisma connection pool: replacement started", "Prisma connection pool: replaced"]), { timeout: 8_000 });
    await app.close();
  }, 25_000);
});
