import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #2484: the team's tool that gives families the plan without a purchase, on a real Postgres. Runs on the loopback,
 * trust-only osra_test_* database CI provides, in its own schema. Synthetic families only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "plan_grant_2484";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The plan grant tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "plan_grant_2484");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});

const { prisma } = await import("../src/db.js");
const { entitlement, grantEntitlement } = await import("../src/lib/entitlement.js");
const { planGrantCommand } = await import("../src/ops/plan-grant-cli.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const NOW = new Date("2026-12-28T12:00:00.000Z");
const UNTIL = "2027-03-31T23:59:59.000Z";

async function family(device: "connected" | "waiting" | "none"): Promise<string> {
  const { id } = await prisma.family.create({ data: { name: "Plan Grant Test", region: "EU" } });
  const child = await prisma.child.create({ data: { familyId: id, displayName: "Test Child", birthYear: 2016 } });
  if (device !== "none") {
    await prisma.device.create({
      data: { childId: child.id, platform: "android", model: "test", osVersion: "15", pairedAt: device === "connected" ? NOW : null },
    });
  }
  return id;
}
const planOf = async (id: string) => entitlement(id, NOW);

describeDatabase("plan grants (real Postgres)", () => {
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
    await prisma.familyPurchase.deleteMany();
    await prisma.device.deleteMany();
  });

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  it("G1 gives one family the plan to the end of the day, and a second run moves the day", async () => {
    // Mutants: end at the start of the day; a new reference per run (the older, later day would keep winning).
    const id = await family("none");
    await planGrantCommand(["--family", id, "--until", "2027-06-30"], NOW);
    await planGrantCommand(["--family", id, "--until", "2027-03-31"], new Date(NOW.getTime() + 1000));
    expect(await planOf(id)).toMatchObject({ plan: "family", source: "grant", until: UNTIL, auto_renews: false, manage_on: null });
    expect(await prisma.familyPurchase.count({ where: { familyId: id } })).toBe(1);
  });

  it("G2 counts first, and grants only to connected families without a plan", async () => {
    // Mutants: grant on the dry run; count a device that waits for a parent's Allow; grant on top of a paid plan.
    const connected = await family("connected");
    const waiting = await family("waiting");
    const paying = await family("connected");
    await grantEntitlement({
      familyId: paying, source: "google_play", state: "active", productId: "family.monthly", expiresAt: "2027-01-15T00:00:00.000Z",
      autoRenews: true, storeRef: `paid-${paying}`, effectiveAt: "2026-12-15T00:00:00.000Z", cause: "test",
    });
    expect(await planGrantCommand(["--connected", "--until", "2027-03-31"], NOW))
      .toEqual({ event: "plan_grant.connected", dryRun: true, connected: 2, withoutPlan: 1, until: UNTIL });
    expect((await planOf(connected)).plan).toBeNull();

    expect(await planGrantCommand(["--connected", "--until", "2027-03-31", "--apply", "1"], NOW)).toMatchObject({ dryRun: false, granted: 1 });
    expect((await planOf(connected)).source).toBe("grant");
    expect((await planOf(waiting)).plan).toBeNull();
    expect(await prisma.familyPurchase.count({ where: { familyId: paying } })).toBe(1);
  });

  it("G3 changes nothing when the number is not the one counted", async () => {
    // Mutant: drop the comparison.
    const id = await family("connected");
    await expect(planGrantCommand(["--connected", "--until", "2027-03-31", "--apply", "2"], NOW)).rejects.toThrow("nothing changed: 1 families, not 2");
    expect((await planOf(id)).plan).toBeNull();
  });

  it("G4 refuses a day that does not exist or has passed, a family that does not exist, and any other words", async () => {
    // Mutants: drop the calendar check; drop the past check; drop the family lookup.
    const id = await family("none");
    await expect(planGrantCommand(["--family", id, "--until", "2027-02-31"], NOW)).rejects.toThrow("usage:");
    await expect(planGrantCommand(["--family", id, "--until", "2026-12-27"], NOW)).rejects.toThrow("the day has passed");
    await expect(planGrantCommand(["--family", "nobody", "--until", "2027-03-31"], NOW)).rejects.toThrow("no such family");
    for (const words of [[], ["--family", id], ["--connected"], ["--connected", "--until", "2027-03-31", "--apply"], ["--connected", "--until", "2027-03-31", "--force", "1"]]) {
      await expect(planGrantCommand(words, NOW), words.join(" ")).rejects.toThrow("usage:");
    }
    expect(await prisma.familyPurchase.count()).toBe(0);
  });
});
