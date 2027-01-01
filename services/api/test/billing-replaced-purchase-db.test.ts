import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import type { EntitlementGrant, EntitlementRevocation } from "../src/lib/entitlement.js";

/**
 * #620: a purchase that another one replaced stays retired, on a real Postgres and through the real
 * serializable transaction. Runs on the loopback, trust-only osra_test_* database CI provides, in its own
 * schema. Synthetic families and references only; no store is called.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "replaced_purchase_620";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The replaced purchase tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "replaced_purchase_620");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});

const { prisma } = await import("../src/db.js");
const { entitlement, grantEntitlement, refundEntitlement, revokeEntitlement } = await import("../src/lib/entitlement.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const FUTURE = new Date(Date.now() + 30 * 86_400_000).toISOString();
let n = 0;
let familyId: string;
let clock: number;

const change = (storeRef: string) => ({
  familyId, source: "google_play" as const, productId: "family.monthly", expiresAt: FUTURE, autoRenews: true,
  storeRef: `${storeRef}-${n}`, effectiveAt: new Date((clock += 1000)).toISOString(), cause: "test",
});
const active = (storeRef: string, extra: Partial<EntitlementGrant> = {}) =>
  grantEntitlement({ ...change(storeRef), state: "active", ...extra });
const expired = (storeRef: string, extra: Partial<EntitlementRevocation> = {}) =>
  revokeEntitlement({ ...change(storeRef), state: "expired", ...extra });
const refunded = (storeRef: string) => refundEntitlement(change(storeRef));
const replacing = (storeRef: string) => ({ replacesStoreRef: `${storeRef}-${n}` });
/**
 * The store's side of a delivery. After six write conflicts in a row the change is refused with one of these two codes,
 * the route answers 503, and the store sends the same notice again. Any other error, or a fifth refusal, fails the test.
 */
const SENDS = 5;
async function delivered<T>(send: () => Promise<T>): Promise<T> {
  for (let sent = 1; ; sent++) {
    try {
      return await send();
    } catch (error) {
      const { code } = error as { code?: unknown };
      if (sent >= SENDS || (code !== "P2002" && code !== "P2034")) throw error;
    }
  }
}
const plan = async () => (await entitlement(familyId)).plan;

describeDatabase("a replaced purchase never grants again (real Postgres)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: target!.toString() }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);

  beforeEach(async () => {
    n++;
    clock = Date.now() - 3_600_000;
    familyId = (await prisma.family.create({ data: { name: "Replaced Purchase Test", region: "EU" } })).id;
  });

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  it("after its replacement is refunded and it expires itself", async () => {
    await active("old");
    await active("new", replacing("old"));
    await refunded("new");
    await expired("old");
    expect(await active("old")).toEqual({ result: "unchanged", state: "superseded" });
    expect(await plan()).toBeNull();
  });

  it("when it is first seen after its replacement, with an older or a newer time", async () => {
    await active("new", replacing("old"));
    await refunded("new");
    const older = new Date(clock - 60_000).toISOString();
    expect(await active("old", { effectiveAt: older })).toEqual({ result: "unchanged", state: "superseded" });
    expect(await active("old")).toEqual({ result: "unchanged", state: "superseded" });
    expect(await plan()).toBeNull();
  });

  it("when the replacement was refunded before any family was bound to it", async () => {
    await refunded("new");
    expect(await active("new", replacing("old"))).toEqual({ result: "refunded", state: "refunded" });
    expect(await active("old")).toMatchObject({ state: "superseded" });
    expect(await plan()).toBeNull();
  });

  it("when the replacement is first seen already expired, with the old one bound or not", async () => {
    await active("old");
    expect(await expired("new", replacing("old"))).toEqual({ result: "applied", state: "expired" });
    expect(await plan()).toBeNull();
    expect(await active("old")).toMatchObject({ state: "superseded" });
    await expired("new2", replacing("unseen"));
    expect(await active("unseen")).toMatchObject({ state: "superseded" });
    expect(await plan()).toBeNull();
  });

  it("while a new, unrelated purchase and another store still do", async () => {
    await active("old");
    await active("new", replacing("old"));
    await refunded("new");
    expect(await active("other")).toEqual({ result: "applied", state: "active" });
    expect(await active("old", { source: "app_store" })).toMatchObject({ result: "applied", state: "active", duplicateOf: "google_play" });
    expect(await plan()).toBe("family");
  });

  it("is kept per family and goes with the family", async () => {
    await active("new", replacing("old"));
    const first = familyId;
    familyId = (await prisma.family.create({ data: { name: "Second Family", region: "EU" } })).id;
    expect(await active("old")).toMatchObject({ result: "applied", state: "active", replacedAcrossFamilies: true });
    await prisma.family.delete({ where: { id: first } });
    expect(await prisma.replacedPurchase.count({ where: { familyId: first } })).toBe(0);
  });

  // Mutants: leave purchases out of the export; add the store's reference; take another family's.
  it("is in the owner's data export, without the store's reference", async () => {
    await active("old");
    await active("new", replacing("old"));
    const first = familyId;
    familyId = (await prisma.family.create({ data: { name: "Second Family", region: "EU" } })).id;
    await active("theirs", { productId: "family.yearly" });
    const { authHeader, buildApp } = await import("./helpers.js");
    const { familyRoutes } = await import("../src/routes/family.js");
    const owner = await prisma.parent.create({ data: { familyId: first, email: `export-${n}@example.com`, passwordHash: "x", displayName: "Owner", role: "owner" } });
    const app = await buildApp(familyRoutes, "/v1/family");
    try {
      const res = await app.inject({ url: "/v1/family/export", headers: authHeader(app, first, owner.id) });
      expect(res.statusCode).toBe(200);
      const rows = res.json().family.purchases;
      expect(rows.map((row: { status: string }) => row.status).sort()).toEqual(["active", "superseded"]);
      expect(Object.keys(rows[0]).sort()).toEqual(["autoRenews", "createdAt", "endedAt", "expiresAt", "periodStartedAt", "productId", "source", "status"]);
      expect(res.body).not.toContain("family.yearly");
    } finally {
      await app.close();
    }
  });

  it("leaves a purchase of another family alone, and reports it once", async () => {
    await active("old");
    const first = familyId;
    familyId = (await prisma.family.create({ data: { name: "Second Family", region: "EU" } })).id;
    expect(await active("new", replacing("old"))).toMatchObject({ result: "applied", replacedAcrossFamilies: true });
    expect(await active("new", replacing("old"))).not.toHaveProperty("replacedAcrossFamilies");
    expect((await entitlement(first)).plan).toBe("family");
  });

  it("whichever of the two is stored first when both arrive together", async () => {
    for (let i = 0; i < 25; i++) {
      const [old, next] = [change(`old-${i}`), change(`new-${i}`)];
      await Promise.all([
        // The app and the store report each of the two at the same moment.
        ...[0, 1].map(() => delivered(() => grantEntitlement({ ...old, state: "active" }))),
        ...[0, 1].map(() => delivered(() => grantEntitlement({ ...next, state: "active", replacesStoreRef: old.storeRef }))),
      ]);
      await refundEntitlement({ ...next });
      expect(await grantEntitlement({ ...old, state: "active", effectiveAt: new Date().toISOString() })).toMatchObject({ state: "superseded" });
      expect(await plan()).toBeNull();
    }
  }, 60_000);
});
