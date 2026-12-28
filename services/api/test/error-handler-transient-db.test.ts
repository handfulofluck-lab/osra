import { beforeEach, describe, expect, it, vi } from "vitest";

// What a replacement does to real connections is tested in db-pool-failover-db.test.ts. Here: when it is asked for.
// Like the real one, the stand-in answers null while a replacement is under way.
const { pool, replace } = vi.hoisted(() => {
  const pool = { busy: false, outcome: async (): Promise<number> => 1 };
  return { pool, replace: vi.fn(() => {
    if (pool.busy) return null;
    pool.busy = true;
    return pool.outcome();
  }) };
});
vi.mock("../src/db.js", () => ({ prisma: {}, replacePrismaPool: replace }));
import Fastify from "fastify";
import { Prisma } from "@prisma/client";
import { isBrokenConnectionError, isPoolTimeoutError, isTransientDbError, registerErrorHandler } from "../src/lib/errorHandler.js";
import { _resetStuckPoolForTests, recordDbSuccess, recordPoolTimeout } from "../src/lib/stuckPool.js";

beforeEach(() => { replace.mockClear(); pool.busy = false; pool.outcome = async () => 1; _resetStuckPoolForTests(); });
const started = () => replace.mock.results.filter((r) => r.value !== null).length;

// 29 Nov 2026 load test: P2028 on pause/resume came back as 400, so clients never retried.
async function replyFor(err: Error) {
  const app = Fastify();
  registerErrorHandler(app);
  app.get("/x", async () => { throw err; });
  const res = await app.inject({ method: "GET", url: "/x" });
  await app.close();
  return { status: res.statusCode, body: res.json() };
}
const known = (code: string) =>
  new Prisma.PrismaClientKnownRequestError(`prisma error ${code}`, { code, clientVersion: "test" });

describe("transient database errors answer 503 so clients retry", () => {
  for (const code of ["P2028", "P2024", "P1001", "P1002", "P1008", "P1017"]) {
    it(`${code} -> 503 temporarily_unavailable`, async () => {
      expect(await replyFor(known(code))).toEqual({ status: 503, body: { error: "temporarily_unavailable" } });
    });
  }

  it("an initialization error (database unreachable at connect) -> 503", async () => {
    const err = new Prisma.PrismaClientInitializationError("Can't reach database server", "test");
    expect(await replyFor(err)).toEqual({ status: 503, body: { error: "temporarily_unavailable" } });
  });

  it("a real input error stays 400 invalid_input", async () => {
    expect(await replyFor(known("P2002"))).toEqual({ status: 400, body: { error: "invalid_input" } });
  });

  it("isTransientDbError ignores unrelated errors", () => {
    expect(isTransientDbError(new Error("boom"))).toBe(false);
    expect(isTransientDbError(null)).toBe(false);
  });
});

describe("a dead connection pool is replaced (chaos B, 29 Nov 2026; #1503)", () => {
  it("a broken-connection error starts one replacement, however many follow", async () => {
    for (let i = 0; i < 5; i++) await replyFor(known("P1017"));
    await vi.waitFor(() => expect(replace).toHaveBeenCalledTimes(5));
    expect(started()).toBe(1);
  });

  it("a busy-pool timeout (P2024/P2028) answers 503 but never replaces a healthy pool (#1327 review)", async () => {
    expect(await replyFor(known("P2024"))).toEqual({ status: 503, body: { error: "temporarily_unavailable" } });
    expect(await replyFor(known("P2028"))).toEqual({ status: 503, body: { error: "temporarily_unavailable" } });
    expect(await replyFor(known("P1008"))).toEqual({ status: 503, body: { error: "temporarily_unavailable" } });
    await new Promise((r) => setTimeout(r, 20));
    expect(replace).not.toHaveBeenCalled();
  });

  it("isBrokenConnectionError covers only broken connections", () => {
    for (const c of ["P1001", "P1002", "P1017"]) expect(isBrokenConnectionError(known(c))).toBe(true);
    for (const c of ["P2024", "P2028", "P1008", "P2002"]) expect(isBrokenConnectionError(known(c))).toBe(false);
    expect(isBrokenConnectionError(new Prisma.PrismaClientInitializationError("down", "test"))).toBe(true);
  });

  it("a real input error does not touch the pool", async () => {
    await replyFor(known("P2002"));
    await new Promise((r) => setTimeout(r, 20));
    expect(replace).not.toHaveBeenCalled();
  });
});

describe("a pool stuck on timeouts after a failover is replaced (#1503, 3 Dec 2026 load test)", () => {
  const opts = { minTimeouts: 20, quietMs: 10_000 };

  it("many timeouts with no query completing for the quiet window -> stuck", () => {
    const t0 = 1_000_000;
    _resetStuckPoolForTests(t0);
    let stuck = false;
    for (let i = 0; i < 19; i++) stuck = recordPoolTimeout(t0 + 11_000, opts);
    expect(stuck).toBe(false); // not enough timeouts yet
    expect(recordPoolTimeout(t0 + 11_000, opts)).toBe(true);
  });

  it("a busy but healthy pool (queries still completing) is never declared stuck", () => {
    const t0 = 2_000_000;
    _resetStuckPoolForTests(t0);
    for (let i = 0; i < 1_000; i++) {
      const now = t0 + i * 100;
      if (i % 10 === 0) recordDbSuccess(now); // some queries keep finishing
      expect(recordPoolTimeout(now, opts)).toBe(false);
    }
  });

  it("many timeouts inside the quiet window are not enough on their own", () => {
    const t0 = 3_000_000;
    _resetStuckPoolForTests(t0);
    for (let i = 0; i < 500; i++) expect(recordPoolTimeout(t0 + 5_000, opts)).toBe(false);
  });

  it("the error handler replaces the pool once when P2024s pile up with no success", async () => {
    _resetStuckPoolForTests(Date.now() - 60_000); // last completed query a minute ago
    for (let i = 0; i < 25; i++) await replyFor(known("P2024"));
    await vi.waitFor(() => expect(replace).toHaveBeenCalled());
    await new Promise((r) => setTimeout(r, 20));
    expect(started()).toBe(1);
  });
});

describe("replacement log lines and trigger scope (#1509 Codex review)", () => {
  async function logsFor(err: Error, times: number) {
    const lines: Array<Record<string, unknown> & { msg: string }> = [];
    const stream = { write: (l: string) => { lines.push(JSON.parse(l)); } };
    const app = Fastify({ logger: { level: "info", stream } });
    registerErrorHandler(app);
    app.get("/x", async () => { throw err; });
    const statuses: number[] = [];
    for (let i = 0; i < times; i++) statuses.push((await app.inject({ method: "GET", url: "/x" })).statusCode);
    await new Promise((r) => setTimeout(r, 30));
    await app.close();
    return { statuses, lines, msgs: lines.map((l) => l.msg) };
  }

  it("logs start and end once, and the tries it took", async () => {
    pool.outcome = async () => 4;
    const { statuses, msgs } = await logsFor(known("P1017"), 3);
    expect(statuses).toEqual([503, 503, 503]);
    expect(msgs.filter((m) => m.startsWith("Prisma connection pool")))
      .toEqual(["Prisma connection pool: replacement started", "Prisma connection pool: replaced"]);
  });

  it("while the database stays away the 503 goes out at once and nothing claims a replaced pool", async () => {
    pool.outcome = () => new Promise(() => undefined);
    const { statuses, msgs } = await logsFor(known("P1017"), 1);
    expect(statuses).toEqual([503]);
    expect(msgs).toContain("Prisma connection pool: replacement started");
    expect(msgs).not.toContain("Prisma connection pool: replaced");
  });

  it("a replacement that throws is logged as a failure, never as replaced", async () => {
    pool.outcome = async () => { throw new Error("no engine"); };
    const { statuses, msgs } = await logsFor(known("P1017"), 1);
    expect(statuses).toEqual([503]);
    expect(msgs).toContain("Prisma connection pool: replacement failed");
    expect(msgs).not.toContain("Prisma connection pool: replaced");
  });

  // Codex on #2171. Mutant: pass `err` to the logger again.
  it("the failure line carries a fixed word and nothing of the error", async () => {
    for (const [err, failure] of [
      [new Error("Can't reach database server at db.internal.example:5432"), "unexpected"],
      [Object.assign(new Error("db.internal.example"), { code: "P1001", meta: { query: "SELECT secret" } }), "unexpected"],
      [Object.assign(new Error("db.internal.example"), { code: "TOO_MANY_OPEN_CLIENTS" }), "too_many_open_clients"],
    ] as const) {
      pool.busy = false;
      pool.outcome = async () => { throw err; };
      const { lines } = await logsFor(known("P1017"), 1);
      const [line, ...more] = lines.filter((l) => l.msg === "Prisma connection pool: replacement failed");
      expect(more).toEqual([]);
      const { level, time: _time, pid: _pid, hostname: _hostname, reqId: _reqId, ...rest } = line!;
      expect(level).toBe(50);
      expect(rest).toEqual({ reason: "broken_connection", failure, msg: "Prisma connection pool: replacement failed" });
    }
  });

  it("operation timeouts (P1008) answer 503 but never count toward the stuck pool", async () => {
    _resetStuckPoolForTests(Date.now() - 60_000); // last completed query a minute ago
    const { statuses } = await logsFor(known("P1008"), 25);
    expect(statuses.every((s) => s === 503)).toBe(true);
    expect(replace).not.toHaveBeenCalled();
    // The streak is still empty: 19 more pool timeouts are below the 20 needed, so the counter saw no P1008.
    for (let i = 0; i < 19; i++) expect(recordPoolTimeout()).toBe(false);
  });

  it("only P2024 and P2028 are pool timeouts", () => {
    for (const c of ["P2024", "P2028"]) expect(isPoolTimeoutError(known(c))).toBe(true);
    for (const c of ["P1001", "P1002", "P1008", "P1017", "P2002"]) expect(isPoolTimeoutError(known(c))).toBe(false);
  });
});
