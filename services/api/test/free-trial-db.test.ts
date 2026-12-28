import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #2484: the 14 free days, on a real Postgres, from the confirmed email address to a purchase. Runs on the loopback,
 * trust-only osra_test_* database CI provides, in its own schema. Synthetic families only; no store is called.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "free_trial_2484";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The free trial tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "free_trial_2484");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});

const { prisma } = await import("../src/db.js");
const { entitlement, grantEntitlement, refundEntitlement } = await import("../src/lib/entitlement.js");
const { consumeEmailVerificationToken, issueEmailVerificationLink, markEmailVerifiedForStagingFixture, verifyEmailFromRecovery } =
  await import("../src/lib/emailVerification.js");
const { startTrial } = await import("../src/lib/trial.js");
const { hasEnforcingPlan } = await import("../src/lib/planGate.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const DAY = 86_400_000;
const inDays = (days: number) => new Date(Date.now() + days * DAY);
let n = 0;

async function parentOf(familyId?: string) {
  familyId ??= (await prisma.family.create({ data: { name: "Free Trial Test", region: "EU" } })).id;
  return prisma.parent.create({
    data: { familyId, email: `trial-${++n}@example.com`, passwordHash: "x", displayName: "Test Parent", role: "owner", emailVerificationRequiredAt: new Date() },
  });
}
const byLink = async (parentId: string) => consumeEmailVerificationToken((await issueEmailVerificationLink(parentId)).rawToken);
const trials = (familyId: string) => prisma.familyPurchase.findMany({ where: { familyId, source: "trial" } });
const purchase = (familyId: string, over: Record<string, unknown> = {}) => ({
  familyId, source: "google_play" as const, productId: "family.monthly", expiresAt: inDays(30).toISOString(), autoRenews: true,
  storeRef: `store-${familyId}`, effectiveAt: new Date(Date.now() + 1000).toISOString(), cause: "test", ...over,
});

describeDatabase("the free trial (real Postgres)", () => {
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

  beforeEach(() => void vi.stubEnv("FREE_TRIAL", "own"));
  afterEach(() => vi.unstubAllEnvs());

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  it.each([
    ["the link in the email", byLink],
    ["a password reset", verifyEmailFromRecovery],
    ["the test server's button", markEmailVerifiedForStagingFixture],
  ])("T1 starts 14 days when the address is confirmed by %s, and not before", async (_way, confirm) => {
    // Mutants: drop the call from this way; 7 days; a trial that renews.
    const { id, familyId } = await parentOf();
    expect(await trials(familyId)).toHaveLength(0);
    const before = Date.now();
    await confirm(id);
    const [trial] = await trials(familyId);
    expect(trial.expiresAt!.getTime() - trial.periodStartedAt!.getTime()).toBe(14 * DAY);
    expect(trial.periodStartedAt!.getTime()).toBeGreaterThanOrEqual(before - 1000);
    expect(await entitlement(familyId)).toEqual({
      plan: "family", status: "active", until: trial.expiresAt!.toISOString(), auto_renews: false, source: "trial", manage_on: null,
      trial_until: trial.expiresAt!.toISOString(),
    });
  });

  it("T2 gives a family one trial for good: a second parent, a changed address and two at once start none", async () => {
    // Mutants: a new reference per start; drop `skipDuplicates`; look only at the plan that is on now.
    const { id, familyId } = await parentOf();
    let second: Promise<void> | undefined;
    await prisma.$transaction(async (tx) => {
      await startTrial(familyId, tx);
      // It can't see the first one yet, and has to wait for it at the unique reference.
      second = startTrial(familyId);
      await new Promise((resolve) => setTimeout(resolve, 500));
    });
    await second;
    const [first] = await trials(familyId);
    await prisma.familyPurchase.update({ where: { id: first.id }, data: { expiresAt: inDays(-1) } });
    await byLink(id);
    await byLink((await parentOf(familyId)).id);
    const all = await trials(familyId);
    expect(all).toHaveLength(1);
    expect(all[0].expiresAt!.getTime()).toBeLessThan(Date.now());
  });

  it("T3 starts nothing for a family that had a plan or a grant, but does after a payment that never cleared", async () => {
    // Mutants: count nothing; count pending and abandoned payments too.
    const paid = await parentOf();
    await grantEntitlement({ ...purchase(paid.familyId), state: "active" });
    const tester = await parentOf();
    await grantEntitlement({ ...purchase(tester.familyId), source: "grant", autoRenews: false, state: "active" });
    const waiting = await parentOf();
    await grantEntitlement({ ...purchase(waiting.familyId), state: "pending" });
    for (const { id } of [paid, tester, waiting]) await byLink(id);
    expect(await trials(paid.familyId)).toHaveLength(0);
    expect(await trials(tester.familyId)).toHaveLength(0);
    expect(await trials(waiting.familyId)).toHaveLength(1);
  });

  it.each(["", "off", "store", "true"])("T4 starts nothing while the setting is '%s'", async (value) => {
    // Mutant: any value starts our own trial.
    vi.stubEnv("FREE_TRIAL", value);
    const { id, familyId } = await parentOf();
    await byLink(id);
    await startTrial(familyId);
    expect(await trials(familyId)).toHaveLength(0);
    expect(await entitlement(familyId)).not.toHaveProperty("trial_until");
  });

  it("T5 keeps a running trial to its end when the setting moves to the stores", async () => {
    // Mutant: read the setting in `entitlement`.
    const { id, familyId } = await parentOf();
    await byLink(id);
    vi.stubEnv("FREE_TRIAL", "store");
    expect(await entitlement(familyId)).toMatchObject({ plan: "family", source: "trial" });
    expect(await entitlement(familyId, inDays(15))).toMatchObject({ plan: null, status: "none", source: null });
  });

  it("T6 after the end the family never paid, so the app says Subscribe, and it still knows when the days ended", async () => {
    // Mutants: count the trial as a purchase in `paidBefore`; leave `trial_until` out once it has ended.
    const { id, familyId } = await parentOf();
    await byLink(id);
    const [{ expiresAt }] = await trials(familyId);
    expect(await entitlement(familyId, inDays(14.1))).toEqual({
      plan: null, status: "none", until: null, auto_renews: false, source: null, manage_on: null, trial_until: expiresAt!.toISOString(),
    });
    expect(await hasEnforcingPlan(familyId, inDays(16))).toBe(false);
  });

  it("T7 a purchase ends the free days, so a refund on the same day leaves no plan", async () => {
    // Mutants: leave the trial running; end it with a payment that is still pending.
    const { id, familyId } = await parentOf();
    await byLink(id);
    await grantEntitlement({ ...purchase(familyId), state: "pending" });
    expect(await entitlement(familyId)).toMatchObject({ plan: "family", source: "trial" });

    const bought = await grantEntitlement({ ...purchase(familyId, { effectiveAt: inDays(5).toISOString() }), state: "active" });
    expect(bought).not.toHaveProperty("duplicateOf");
    expect(await entitlement(familyId, inDays(5))).toMatchObject({ source: "google_play", manage_on: "google_play" });
    expect(await entitlement(familyId, inDays(5))).not.toHaveProperty("trial_until");
    expect((await trials(familyId))[0].status).toBe("superseded");

    await refundEntitlement(purchase(familyId, { effectiveAt: inDays(6).toISOString() }));
    expect(await entitlement(familyId, inDays(6))).toMatchObject({ plan: null, status: "ended" });
  });

  it("T8 a grant of the team leaves the free days alone, and another family's purchase does too", async () => {
    // Mutants: end the trial for every source; leave the family out of the condition.
    const one = await parentOf();
    const other = await parentOf();
    await byLink(one.id);
    await byLink(other.id);
    await grantEntitlement({ ...purchase(one.familyId), source: "grant", autoRenews: false, state: "active" });
    await grantEntitlement({ ...purchase(other.familyId), state: "active" });
    expect((await trials(one.familyId))[0].status).toBe("active");
  });

  it("T9 a late notice about a purchase that is over takes no free days, and is no double payment", async () => {
    // Ahmed's case (#2494, 8161516318). Mutants: go by the state the notice names; take the trial for a second payment.
    const { id, familyId } = await parentOf();
    await byLink(id);
    const late = await grantEntitlement({ ...purchase(familyId, { expiresAt: inDays(-1).toISOString() }), state: "active" });
    expect(late).toMatchObject({ result: "applied", state: "expired" });
    expect(late).not.toHaveProperty("duplicateOf");
    expect(await entitlement(familyId)).toMatchObject({ plan: "family", source: "trial" });

    await grantEntitlement({ ...purchase(familyId, { effectiveAt: new Date(Date.now() + 2000).toISOString() }), state: "active" });
    expect(await entitlement(familyId)).toMatchObject({ plan: "family", source: "google_play" });
    expect((await trials(familyId))[0].status).toBe("superseded");
  });
});
