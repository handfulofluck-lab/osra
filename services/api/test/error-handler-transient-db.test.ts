import { beforeEach, describe, expect, it, vi } from "vitest";

const { disconnect } = vi.hoisted(() => ({ disconnect: vi.fn(async () => undefined) }));
vi.mock("../src/db.js", async () => {
  const actual = await vi.importActual<typeof import("../src/db.js")>("../src/db.js");
  actual.prisma.$disconnect = disconnect as never;
  return actual;
});
import Fastify from "fastify";
import { Prisma } from "@prisma/client";
import { isBrokenConnectionError, isTransientDbError, registerErrorHandler } from "../src/lib/errorHandler.js";
import { _resetPoolThrottleForTests, resetPrismaPool } from "../src/db.js";

beforeEach(() => { disconnect.mockClear(); _resetPoolThrottleForTests(); });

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

  it("resets again after the throttle window", () => {
    expect(resetPrismaPool(1_000_000)).toBe(true);
    expect(resetPrismaPool(1_005_000)).toBe(false);
    expect(resetPrismaPool(1_016_000)).toBe(true);
    expect(disconnect).toHaveBeenCalledTimes(2);
  });
});
