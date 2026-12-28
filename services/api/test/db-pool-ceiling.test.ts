import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * How many database clients one process may hold while it replaces its pool (Codex on #2171), with a stand-in for
 * PrismaClient and a fake clock. What happens to real connections is tested in db-pool-failover-db.test.ts.
 * Mutants: set `retiring = false` when the close is asked for instead of when it is done (first test red); drop the
 * `silentTriesOpen` limit (second test red).
 */
type Answer = "yes" | "error" | "never";
const world = vi.hoisted(() => ({
  clients: [] as Array<{ closeAsked: boolean; closed: boolean; finishClose: () => void }>,
  answer: "yes" as Answer,
  closeHangs: true,
}));
vi.mock("@prisma/client", () => ({
  Prisma: {},
  PrismaClient: class {
    state = { closeAsked: false, closed: false, finishClose: () => undefined as void };
    constructor() { world.clients.push(this.state); }
    $on() { /* no query events here */ }
    $queryRaw() {
      if (world.answer === "yes") return Promise.resolve([{ ok: 1 }]);
      return world.answer === "error" ? Promise.reject(new Error("refused")) : new Promise(() => undefined);
    }
    $disconnect() {
      this.state.closeAsked = true;
      return new Promise<void>((resolve) => {
        this.state.finishClose = () => { this.state.closed = true; resolve(); };
        if (!world.closeHangs) this.state.finishClose();
      });
    }
  },
}));

const open = () => world.clients.filter((c) => !c.closed).length;
const FAST = { probeTimeoutMs: 6, probePauseMs: 2, retireAfterMs: 100 };

describe("clients open at the same time while the pool is replaced", () => {
  let db: typeof import("../src/db.js");
  beforeEach(async () => {
    vi.useFakeTimers();
    vi.resetModules();
    world.clients.length = 0;
    world.answer = "yes";
    world.closeHangs = true;
    db = await import("../src/db.js");
  });
  afterEach(() => { vi.useRealTimers(); });

  it("an old pool whose close never finishes blocks the next replacement, and no request waits for it", async () => {
    expect(await db.replacePrismaPool(FAST)).toBe(1);
    await vi.advanceTimersByTimeAsync(10_000);
    expect(world.clients[0]).toMatchObject({ closeAsked: true, closed: false });
    expect(db.replacePrismaPool(FAST)).toBeNull();
    expect(world.clients).toHaveLength(2);
    await expect(db.prisma.$queryRaw`SELECT 1`).resolves.toEqual([{ ok: 1 }]);

    world.clients[0]!.finishClose();
    await vi.advanceTimersByTimeAsync(0);
    expect(await db.replacePrismaPool(FAST)).toBe(1);
    expect(open()).toBe(2);
  });

  it("tries that get no answer stop at two, and the replacement gives up instead of opening more", async () => {
    world.answer = "never";
    const failed = expect(db.replacePrismaPool(FAST)).rejects.toMatchObject({ code: "TOO_MANY_OPEN_CLIENTS" });
    await vi.advanceTimersByTimeAsync(10_000);
    await failed;
    expect(open()).toBe(3); // the one in use and two tries
    expect(db.replacePrismaPool(FAST)).toBeNull();
    expect(world.clients).toHaveLength(3);

    // One of them is really closed: a later error may try again, and still holds at most two tries.
    world.clients[1]!.finishClose();
    world.answer = "yes";
    await vi.advanceTimersByTimeAsync(0);
    expect(await db.replacePrismaPool(FAST)).toBe(1);
    expect(open()).toBe(3); // the old pool, the new pool and one try
  });

  it("refused tries keep using one client, however long the outage lasts", async () => {
    world.answer = "error";
    const replacement = db.replacePrismaPool(FAST);
    await vi.advanceTimersByTimeAsync(5_000);
    expect(world.clients).toHaveLength(2);
    world.answer = "yes";
    await vi.advanceTimersByTimeAsync(10);
    expect(await replacement).toBeGreaterThan(1_000);
    expect(world.clients).toHaveLength(2);
  });

  it("a close that finishes frees the place at once", async () => {
    world.closeHangs = false;
    for (let i = 0; i < 5; i++) {
      expect(await db.replacePrismaPool(FAST)).toBe(1);
      expect(db.replacePrismaPool(FAST)).toBeNull();
      await vi.advanceTimersByTimeAsync(FAST.retireAfterMs);
      expect(open()).toBe(1);
    }
  });
});
