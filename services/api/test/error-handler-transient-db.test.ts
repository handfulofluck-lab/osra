import { beforeEach, describe, expect, it, vi } from "vitest";

const { disconnect } = vi.hoisted(() => ({ disconnect: vi.fn(async () => undefined) }));
vi.mock("../src/db.js", async () => {
  const actual = await vi.importActual<typeof import("../src/db.js")>("../src/db.js");
  actual.prisma.$disconnect = disconnect as never;
  return actual;
});
import Fastify from "fastify";
import { Prisma } from "@prisma/client";
import { isBrokenConnectionError, isPoolTimeoutError, isTransientDbError, registerErrorHandler } from "../src/lib/errorHandler.js";
import { _resetPoolThrottleForTests, resetPrismaPool } from "../src/db.js";
import { _resetStuckPoolForTests, recordDbSuccess, recordPoolTimeout } from "../src/lib/stuckPool.js";

beforeEach(() => { disconnect.mockClear(); _resetPoolThrottleForTests(); _resetStuckPoolForTests(); });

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

describe("a dead connection pool is dropped so it can heal (chaos B, 29 Nov 2026)", () => {
  it("a broken-connection error resets the pool once, however many follow", async () => {
    for (let i = 0; i < 5; i++) await replyFor(known("P1017"));
    await vi.waitFor(() => expect(disconnect).toHaveBeenCalledTimes(1));
    await new Promise((r) => setTimeout(r, 20));
    expect(disconnect).toHaveBeenCalledTimes(1);
  });

  it("a busy-pool timeout (P2024/P2028) answers 503 but never resets a healthy pool (#1327 review)", async () => {
    expect(await replyFor(known("P2024"))).toEqual({ status: 503, body: { error: "temporarily_unavailable" } });
    expect(await replyFor(known("P2028"))).toEqual({ status: 503, body: { error: "temporarily_unavailable" } });
    expect(await replyFor(known("P1008"))).toEqual({ status: 503, body: { error: "temporarily_unavailable" } });
    await new Promise((r) => setTimeout(r, 20));
    expect(disconnect).not.toHaveBeenCalled();
  });

  it("isBrokenConnectionError covers only broken connections", () => {
    for (const c of ["P1001", "P1002", "P1017"]) expect(isBrokenConnectionError(known(c))).toBe(true);
    for (const c of ["P2024", "P2028", "P1008", "P2002"]) expect(isBrokenConnectionError(known(c))).toBe(false);
    expect(isBrokenConnectionError(new Prisma.PrismaClientInitializationError("down", "test"))).toBe(true);
  });

  it("a real input error does not touch the pool", async () => {
    await replyFor(known("P2002"));
    await new Promise((r) => setTimeout(r, 20));
    expect(disconnect).not.toHaveBeenCalled();
  });

  it("resets again after the throttle window", async () => {
    expect(await resetPrismaPool(1_000_000)).toBe("reset");
    expect(await resetPrismaPool(1_005_000)).toBe("throttled");
    expect(await resetPrismaPool(1_016_000)).toBe("reset");
    expect(disconnect).toHaveBeenCalledTimes(2);
  });
});

describe("a pool stuck on timeouts after a failover is reset (#1503, 3 Dec 2026 load test)", () => {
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

  it("the error handler resets the pool once when P2024s pile up with no success", async () => {
    _resetStuckPoolForTests(Date.now() - 60_000); // last completed query a minute ago
    for (let i = 0; i < 25; i++) await replyFor(known("P2024"));
    await vi.waitFor(() => expect(disconnect).toHaveBeenCalledTimes(1));
    await new Promise((r) => setTimeout(r, 20));
    expect(disconnect).toHaveBeenCalledTimes(1); // throttled
  });
});

describe("reset outcome and trigger scope (#1509 Codex review)", () => {
  async function logsFor(err: Error, times: number) {
    const lines: Array<{ level: number; msg: string; reason?: string }> = [];
    const stream = { write: (l: string) => { lines.push(JSON.parse(l)); } };
    const app = Fastify({ logger: { level: "info", stream } });
    registerErrorHandler(app);
    app.get("/x", async () => { throw err; });
    const statuses: number[] = [];
    for (let i = 0; i < times; i++) statuses.push((await app.inject({ method: "GET", url: "/x" })).statusCode);
    await new Promise((r) => setTimeout(r, 30));
    await app.close();
    return { statuses, msgs: lines.map((l) => l.msg) };
  }

  it("a rejected disconnect logs a reset failure, never a reset success, and still answers 503", async () => {
    disconnect.mockImplementationOnce(async () => { throw new Error("disconnect failed"); });
    const { statuses, msgs } = await logsFor(known("P1017"), 1);
    expect(statuses).toEqual([503]);
    expect(disconnect).toHaveBeenCalledTimes(1);
    expect(msgs).toContain("Prisma connection pool reset failed");
    expect(msgs).not.toContain("transient database error: Prisma connection pool reset");
  });

  it("a completed disconnect logs the reset once; throttled attempts log nothing", async () => {
    const { msgs } = await logsFor(known("P1017"), 3);
    expect(msgs.filter((m) => m === "transient database error: Prisma connection pool reset")).toHaveLength(1);
    expect(msgs).not.toContain("Prisma connection pool reset failed");
  });

  it("the resetter reports a rejected disconnect as failed", async () => {
    disconnect.mockImplementationOnce(async () => { throw new Error("disconnect failed"); });
    expect(await resetPrismaPool(5_000_000)).toBe("failed");
  });

  it("operation timeouts (P1008) answer 503 but never count toward the stuck-pool reset", async () => {
    _resetStuckPoolForTests(Date.now() - 60_000); // last completed query a minute ago
    const { statuses } = await logsFor(known("P1008"), 25);
    expect(statuses.every((s) => s === 503)).toBe(true);
    expect(disconnect).not.toHaveBeenCalled();
    // The streak is still empty: 19 more pool timeouts are below the 20 needed, so the counter saw no P1008.
    for (let i = 0; i < 19; i++) expect(recordPoolTimeout()).toBe(false);
  });

  it("only P2024 and P2028 are pool timeouts", () => {
    for (const c of ["P2024", "P2028"]) expect(isPoolTimeoutError(known(c))).toBe(true);
    for (const c of ["P1001", "P1002", "P1008", "P1017", "P2002"]) expect(isPoolTimeoutError(known(c))).toBe(false);
  });
});
