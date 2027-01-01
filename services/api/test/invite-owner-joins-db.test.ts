import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import type { Prisma } from "@prisma/client";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { requireDataUrl } from "./prisma-test-urls.js";

/**
 * An owner who accepts an invitation to another family, on a real Postgres: refused while the own family still needs them,
 * and otherwise the empty family goes in the same step. Runs on the loopback, trust-only osra_test_* database CI provides
 * (OSRA_TEST_DATABASE_URL), in its own schema. Synthetic rows only.
 *
 * Mutants: leave out the children, the other parents or the purchases in `ownFamilyRefusal`; count a grant, the
 * free days or an ended purchase as paid; end the open reset before the check; leave out `FOR UPDATE` on the families; leave out
 * `eraseEmptyFamily`; look for the inviting family only for owners; leave out `holdForDeletion`. Each turns the row of its name red.
 */
const databaseUrl = requireDataUrl(process.env.OSRA_TEST_DATABASE_URL);
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const SCHEMA = "invite_owner_joins";
const schemaUrl = databaseUrl ? `${databaseUrl}?schema=${SCHEMA}` : "";

const store = vi.hoisted(() => new Map<string, string>());
vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = `${process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused"}?schema=invite_owner_joins&connection_limit=8`;
  return { prisma: new PrismaClient({ datasources: { db: { url } } }) };
});
vi.mock("../src/redis.js", async (original) => ({
  ...(await original<typeof import("../src/redis.js")>()),
  getJson: async (key: string) => JSON.parse(store.get(key) ?? "null"),
}));
vi.mock("../src/lib/sessions.js", async (original) => ({
  ...(await original<typeof import("../src/lib/sessions.js")>()),
  invalidateSessionsBefore: vi.fn(async () => {}),
}));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

const { prisma } = await import("../src/db.js");
const { acceptInvite } = await import("../src/routes/invites.js");
const { eraseFamilyData, eraseParentAccount } = await import("../src/lib/accountDeletion.js");
const { invalidateSessionsBefore } = await import("../src/lib/sessions.js");

const DAY = 24 * 60 * 60_000;
const log = { warn: () => {} } as never;
const describeDatabase = databaseUrl ? describe.sequential : describe.skip;

async function family(role = "owner") {
  const row = await prisma.family.create({ data: { name: "Made-up", region: "EU", membersChangedAt: new Date(0) } });
  return { id: row.id, parent: await parentIn(row.id, role) };
}
const parentIn = (familyId: string, role: string) =>
  prisma.parent.create({ data: { familyId, role, email: `${randomUUID()}@example.test`, displayName: "Made-up", passwordHash: "x", emailVerifiedAt: new Date() } });
const childData = (familyId: string) => ({ familyId, displayName: "Made-up", birthYear: 2015 });

async function invite(target: string, email: string, role = "co-parent") {
  const row = await prisma.familyInvite.create({ data: { familyId: target, email, role, permissions: ["alerts"], status: "pending" } });
  store.set(`invite:${row.id}`, JSON.stringify({ familyId: target, email, role, permissions: ["alerts"] }));
  return row.id;
}
const purchase = (familyId: string, over: Record<string, unknown> = {}) =>
  prisma.familyPurchase.create({
    data: {
      familyId, source: "app_store", productId: "made-up", storeRefHash: `${randomUUID()}${randomUUID()}`.replaceAll("-", ""), status: "active",
      expiresAt: new Date(Date.now() + 10 * DAY), autoRenews: true, lastVerifiedAt: new Date(), cause: "test", ...over,
    },
  });

type Family = Awaited<ReturnType<typeof family>>;
const accept = (id: string, who: Family) => acceptInvite(id, who.parent, "session", log);

/** Everything a refusal must leave as it was. */
async function expectUntouched(own: Family, id: string) {
  expect(await prisma.parent.findUnique({ where: { id: own.parent.id } })).toEqual(own.parent);
  expect(await prisma.family.count({ where: { id: own.id } })).toBe(1);
  expect((await prisma.familyInvite.findUnique({ where: { id } }))!.status).toBe("pending");
  expect(invalidateSessionsBefore).not.toHaveBeenCalled();
}
async function expectJoined(own: Family, target: Family) {
  expect(await prisma.parent.findUnique({ where: { id: own.parent.id } })).toMatchObject({ familyId: target.id, role: "co-parent", permissions: ["alerts"] });
  expect(await prisma.family.count({ where: { id: own.id } })).toBe(0);
}

/** Waits until `n` connections of this schema wait for a lock. */
async function waiting(n: number) {
  await vi.waitFor(async () => {
    const [row] = await prisma.$queryRaw<{ n: number }[]>`
      SELECT count(DISTINCT w.pid)::int AS n FROM pg_locks w WHERE NOT w.granted AND EXISTS (
        SELECT 1 FROM pg_locks r JOIN pg_class c ON c.oid = r.relation JOIN pg_namespace s ON s.oid = c.relnamespace
        WHERE r.pid = w.pid AND s.nspname = ${SCHEMA})`;
    expect(row!.n).toBe(n);
  }, { timeout: 5_000, interval: 20 });
}

describeDatabase("an owner accepts an invitation to another family", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$executeRawUnsafe(`CREATE SCHEMA "${SCHEMA}"`);
    const args = ["exec", "prisma", "migrate", "deploy"];
    const windows = process.platform === "win32";
    await promisify(execFile)(windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm", windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args, {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      env: { ...process.env, DATABASE_URL: schemaUrl },
    });
  }, 180_000);
  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });
  beforeEach(() => void vi.mocked(invalidateSessionsBefore).mockClear());

  it("is refused while the own family has a child, and an open reset goes on", async () => {
    const [own, target] = [await family(), await family()];
    await prisma.child.create({ data: childData(own.id) });
    const reset = await prisma.mfaResetRequest.create({ data: { parentId: own.parent.id, familyId: own.id } });
    const id = await invite(target.id, own.parent.email);
    expect(await accept(id, own)).toEqual({ ok: false, status: 409, error: "own_family_in_use" });
    await expectUntouched(own, id);
    expect((await prisma.mfaResetRequest.findUnique({ where: { id: reset.id } }))!.state).toBe("requested");
  });

  it("is refused while the own family has another parent", async () => {
    const [own, target] = [await family(), await family()];
    await parentIn(own.id, "co-parent");
    const id = await invite(target.id, own.parent.email);
    expect(await accept(id, own)).toEqual({ ok: false, status: 409, error: "own_family_in_use" });
    await expectUntouched(own, id);
  });

  it("is told that they are in it already, for an invitation to the family they own", async () => {
    const own = await family();
    const id = await invite(own.id, own.parent.email);
    expect(await accept(id, own)).toEqual({ ok: false, status: 409, error: "already_in_this_family" });
    await expectUntouched(own, id);
  });

  it.each([
    ["renews", {}],
    ["is cancelled and still paid", { autoRenews: false }],
    ["is in the store's grace", { status: "grace", expiresAt: new Date(Date.now() - DAY) }],
    ["is on hold at the store", { status: "on_hold", expiresAt: new Date(Date.now() - DAY) }],
    ["is paused at the store", { status: "paused", expiresAt: new Date(Date.now() - DAY) }],
    ["waits for its first payment", { status: "pending", expiresAt: null }],
  ])("is refused with its own reason while a plan %s", async (_name, over) => {
    const [own, target] = [await family(), await family()];
    await purchase(own.id, over);
    const id = await invite(target.id, own.parent.email);
    expect(await accept(id, own)).toEqual({ ok: false, status: 409, error: "own_plan_running" });
    await expectUntouched(own, id);
    expect(await prisma.familyPurchase.count({ where: { familyId: own.id } })).toBe(1);
  });

  it("joins when nothing is there, and the empty family goes with all its rows", async () => {
    const [own, target] = [await family(), await family()];
    await purchase(own.id, { status: "expired", expiresAt: new Date(Date.now() - DAY) });
    await purchase(own.id, { expiresAt: new Date(Date.now() - DAY) });
    await purchase(own.id, { source: "grant" });
    await purchase(own.id, { source: "trial", productId: "trial", autoRenews: false });
    await invite(own.id, "somebody@example.test");
    await prisma.alert.create({ data: { familyId: own.id, severity: "info", category: "system", title: "Made-up", body: "Made-up" } });
    await prisma.familyDeletionRequest.create({ data: { familyId: own.id, parentId: own.parent.id, deleteAt: new Date(Date.now() + DAY), days: 7 } });
    const id = await invite(target.id, own.parent.email);
    expect(await accept(id, own)).toMatchObject({ ok: true, familyId: target.id });
    await expectJoined(own, target);
    expect((await prisma.familyInvite.findUnique({ where: { id } }))!.status).toBe("accepted");
    for (const left of [prisma.familyPurchase, prisma.familyInvite, prisma.alert, prisma.familyDeletionRequest]) {
      expect(await (left as typeof prisma.alert).count({ where: { familyId: own.id } })).toBe(0);
    }
    // A restore repeats them in this order: the deletion first would take the parent with it.
    const acts = await prisma.restoreAct.findMany({ where: { subjectId: { in: [own.id, own.parent.id] } }, orderBy: { seq: "asc" } });
    expect(acts.map((act) => act.kind)).toEqual(["family_left", "family_deleted"]);
  });

  it("a co-parent may go; the family they leave stays and remembers the day", async () => {
    const [left, target] = [await family(), await family()];
    const parent = await parentIn(left.id, "co-parent");
    await prisma.child.create({ data: childData(left.id) });
    const id = await invite(target.id, parent.email);
    expect(await accept(id, { id: left.id, parent })).toMatchObject({ ok: true });
    const after = await prisma.family.findUnique({ where: { id: left.id } });
    expect(after!.membersChangedAt.getTime()).toBeGreaterThan(Date.now() - DAY);
  });

  /** Runs `lock` in a transaction and keeps it open until the returned function is called. */
  async function hold(lock: (tx: Prisma.TransactionClient) => Promise<unknown>) {
    let release!: () => void;
    const released = new Promise<void>((resolve) => { release = resolve; });
    let started!: () => void;
    const holding = new Promise<void>((resolve) => { started = resolve; });
    const done = prisma.$transaction(async (tx) => { await lock(tx); started(); await released; }, { timeout: 20_000 });
    await Promise.race([holding, done]);
    return async () => { release(); await done; };
  }

  it("a child that is being added when the owner joins: the join is refused", async () => {
    const [own, target] = [await family(), await family()];
    const id = await invite(target.id, own.parent.email);
    const release = await hold((tx) => tx.child.create({ data: childData(own.id) }));
    const joining = accept(id, own);
    await waiting(1);
    await release();
    expect(await joining).toEqual({ ok: false, status: 409, error: "own_family_in_use" });
    await expectUntouched(own, id);
  });

  it("a child added after the check: the owner joins, the child isn't created", async () => {
    const [own, target] = [await family(), await family()];
    const id = await invite(target.id, own.parent.email);
    // The join has looked for children and waits here, with the families in its hand.
    const old = await purchase(own.id, { status: "expired", expiresAt: new Date(Date.now() - DAY) });
    const release = await hold((tx) => tx.$queryRaw`SELECT "id" FROM "family_purchases" WHERE "id" = ${old.id} FOR UPDATE`);
    const joining = accept(id, own);
    await waiting(1);
    const adding = prisma.child.create({ data: childData(own.id) }).then(() => "added", () => "refused");
    await waiting(2);
    await release();
    expect(await joining).toMatchObject({ ok: true });
    expect(await adding).toBe("refused");
    await expectJoined(own, target);
  });

  it("a plan that the store renews during the join: the join is refused", async () => {
    const [own, target] = [await family(), await family()];
    const id = await invite(target.id, own.parent.email);
    const old = await purchase(own.id, { expiresAt: new Date(Date.now() - DAY) });
    const release = await hold((tx) => tx.familyPurchase.update({ where: { id: old.id }, data: { expiresAt: new Date(Date.now() + 30 * DAY) } }));
    const joining = accept(id, own);
    await waiting(1);
    await release();
    expect(await joining).toEqual({ ok: false, status: 409, error: "own_plan_running" });
    await expectUntouched(own, id);
  });

  it("two owners who invited each other: one joins, the other's invitation is over", async () => {
    for (let round = 0; round < 5; round++) {
      const [a, b] = [await family(), await family()];
      const [toB, toA] = [await invite(b.id, a.parent.email), await invite(a.id, b.parent.email)];
      const results = await Promise.all([accept(toB, a), accept(toA, b)]);
      expect(results.filter((r) => r.ok)).toHaveLength(1);
      expect(results.find((r) => !r.ok)).toMatchObject({ ok: false, error: expect.stringMatching(/^(own_family_in_use|invite_not_found_or_expired)$/) });
      const [left] = await prisma.family.findMany({ where: { id: { in: [a.id, b.id] } }, include: { parents: true } });
      expect(left!.parents.map((p) => p.role).sort()).toEqual(["co-parent", "owner"]);
    }
  });

  it.each(["owner", "co-parent"])("the family that invited goes at the same moment: the invitation of the %s is over, and they stay where they are", async (role) => {
    const [own, target] = [await family(role), await family()];
    const id = await invite(target.id, own.parent.email);
    // The deletion has everything in its hand except this one row.
    const last = await prisma.alert.create({ data: { familyId: target.id, severity: "info", category: "system", title: "Made-up", body: "Made-up" } });
    const release = await hold((tx) => tx.$queryRaw`SELECT "id" FROM "Alert" WHERE "id" = ${last.id} FOR UPDATE`);
    const deleting = eraseFamilyData(target.id);
    await waiting(1);
    const joining = accept(id, own);
    await waiting(2);
    await release();
    await deleting;
    vi.mocked(invalidateSessionsBefore).mockClear();
    expect(await joining).toEqual({ ok: false, status: 404, error: "invite_not_found_or_expired" });
    expect(await prisma.parent.findUnique({ where: { id: own.parent.id } })).toEqual(own.parent);
    expect(await prisma.family.count({ where: { id: { in: [own.id, target.id] } } })).toBe(1);
  });

  it("an owner deletes the family and joins another at the same moment: the first one counts, nobody waits in a circle", async () => {
    for (const first of ["deletion", "join"]) {
      const [own, target] = [await family(), await family()];
      const id = await invite(target.id, own.parent.email);
      const old = await purchase(own.id, { status: "expired", expiresAt: new Date(Date.now() - DAY) });
      const last = await prisma.alert.create({ data: { familyId: own.id, severity: "info", category: "system", title: "Made-up", body: "Made-up" } });
      const release = await hold((tx) => first === "join"
        ? tx.$queryRaw`SELECT "id" FROM "family_purchases" WHERE "id" = ${old.id} FOR UPDATE`
        : tx.$queryRaw`SELECT "id" FROM "Alert" WHERE "id" = ${last.id} FOR UPDATE`);
      const outcome = (work: Promise<unknown>) => work.then((value) => value, (error: { code?: string }) => error.code);
      const run = { deletion: () => outcome(eraseFamilyData(own.id)), join: () => outcome(accept(id, own)) };
      const one = run[first as keyof typeof run]();
      await waiting(1);
      const two = run[first === "join" ? "deletion" : "join"]();
      await waiting(2);
      await release();
      if (first === "deletion") {
        expect(await one).toMatchObject({ deleted: "family" });
        expect(await two).toMatchObject({ ok: false, status: 401 });
        expect(await prisma.parent.count({ where: { id: own.parent.id } })).toBe(0);
      } else {
        expect(await one).toMatchObject({ ok: true });
        // Nothing left to delete ("record not found"): the whole deletion is taken back.
        expect(await two).toBe("P2025");
        await expectJoined(own, target);
      }
      expect(await prisma.family.count({ where: { id: { in: [own.id, target.id] } } })).toBe(1);
    }
  });

  it("a co-parent deletes the account and joins another family at the same moment: the account goes", async () => {
    const [left, target] = [await family(), await family()];
    const parent = await parentIn(left.id, "co-parent");
    const reset = await prisma.mfaResetRequest.create({ data: { parentId: parent.id, familyId: left.id } });
    const id = await invite(target.id, parent.email);
    const token = await prisma.parentPushToken.create({ data: { parentId: parent.id, token: randomUUID(), platform: "android" } });
    const release = await hold((tx) => tx.$queryRaw`SELECT "id" FROM "ParentPushToken" WHERE "id" = ${token.id} FOR UPDATE`);
    // It has deleted the open reset already, which the join wants to end.
    const deleting = eraseParentAccount(parent);
    await waiting(1);
    const joining = accept(id, { id: left.id, parent });
    await waiting(2);
    await release();
    expect(await deleting).toMatchObject({ deleted: "parent" });
    expect(await joining).toMatchObject({ ok: false, status: 401 });
    expect(await prisma.parent.count({ where: { id: parent.id } })).toBe(0);
    expect(await prisma.mfaResetRequest.count({ where: { id: reset.id } })).toBe(0);
  });
});
