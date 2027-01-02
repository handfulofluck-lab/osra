import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #1372 on a real Postgres: what the deletion removes, what it never touches, and a change that arrives at the same
 * moment. Runs on the loopback, trust-only osra_test_* database CI provides, in its own schema. Synthetic families only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "unconfirmed_child_1372";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The unconfirmed child tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "unconfirmed_child_1372");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});
vi.mock("../src/redis.js", () => ({
  getRedis: () => ({ get: async () => null, set: async () => "OK", del: async () => 1, publish: async () => 1 }),
  publishJson: vi.fn(async () => undefined), getJson: vi.fn(async () => null),
  setJson: vi.fn(async () => undefined), setJsonNx: vi.fn(async () => undefined),
}));

const { prisma } = await import("../src/db.js");
const { runUnconfirmedChildDeletion } = await import("../src/jobs/unconfirmedChildDeletion.js");
const { setEmailSender } = await import("../src/lib/email/index.js");
const { eraseChildData } = await import("../src/lib/usageModel.js");
const { updateChildProfile } = await import("../src/lib/childProfile.js");
const { chooseFamilyTimeZone } = await import("../src/lib/familyTimeZone.js");
const { defaultRuleSetRow } = await import("../src/lib/defaultRules.js");
const { CHILD_SCOPED_DELETE_ORDER } = await import("../src/lib/usageModel.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const NOW = new Date("2027-01-22T12:00:00Z");
const born = (day: string) => new Date(`${day}T00:00:00Z`);
let familyId: string;
let ownerId: string;

const untoldChild = async (over: object = {}) => prisma.child.create({
  data: { familyId, displayName: "Test Child", birthYear: 2016, birthDate: born("2016-06-15"), consentDueAt: NOW as Date | null, ...over },
});
/** The parent was told a week before. */
const addChild = async (over: object = {}) => {
  const { id, consentDueAt } = await untoldChild(over);
  if (consentDueAt) await prisma.digestSend.create({
    data: { familyId, kind: "consent_wait", period: `${id}:${consentDueAt.toISOString()}:${ownerId}`, sentAt: new Date(NOW.getTime() - 7 * 86_400_000) },
  });
  return id;
};
const find = (id: string) => prisma.child.findUnique({ where: { id }, select: { consentDueAt: true } });

describeDatabase("deleting US children whose parent did not consent (real Postgres)", () => {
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
    vi.stubEnv("US_CONSENT_DELETION_ENABLED", "1");
    vi.spyOn(console, "log").mockImplementation(() => undefined);
    vi.spyOn(console, "error").mockImplementation(() => undefined);
    // OTHER with a US zone: a US signal that a time zone change can take away again.
    const family = await prisma.family.create({
      data: { name: "Unconfirmed Child Test", region: "OTHER", timezone: "America/New_York", timezoneSource: "device" },
    });
    familyId = family.id;
    ownerId = (await prisma.parent.create({
      data: { familyId, role: "owner", displayName: "Owner", email: `owner-${familyId}@example.test`, passwordHash: "x" },
    })).id;
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
  });
  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  // On the real tables. The rules one by one are in consent-wait-notice.test.ts.
  it("tells the owner once, deletes a week later, and leaves no record of the message", async () => {
    const { id } = await untoldChild();
    const send = vi.fn(async () => ({ ok: true as const }));
    setEmailSender({ name: "test", send });
    try {
      await runUnconfirmedChildDeletion(NOW);
      await runUnconfirmedChildDeletion(new Date(NOW.getTime() + 3_600_000));
      expect(send).toHaveBeenCalledTimes(1);
      expect(await prisma.alert.count({ where: { childId: id, category: "consent_wait" } })).toBe(1);
      expect(await find(id)).not.toBeNull();
      const other = (await untoldChild({ consentDueAt: null })).id;
      await prisma.digestSend.create({ data: { familyId, kind: "consent_wait", period: `${other}:x:${ownerId}` } });
      await runUnconfirmedChildDeletion(new Date(NOW.getTime() + 7 * 86_400_000));
      expect(await find(id)).toBeNull();
      expect(await prisma.digestSend.count({ where: { familyId } })).toBe(1);
      await eraseChildData(other, 60);
      expect(await prisma.digestSend.count({ where: { familyId } })).toBe(0);
    } finally {
      setEmailSender(null);
    }
  });

  // Mutants: empty only the two fields; leave out the change record (its foreign key then refuses) or the alert.
  it("removes the child with every row, and leaves the family and the other children", async () => {
    const id = await addChild();
    const sibling = await addChild({ displayName: "Sibling", consentDueAt: null });
    await prisma.consentRecord.create({ data: { childId: id, parentId: ownerId, method: "checkbox_attestation", jurisdiction: "OTHER" } });
    await prisma.ruleSet.create({ data: defaultRuleSetRow(id) });
    await prisma.childBirthYearChange.create({
      data: { familyId, childId: id, parentId: ownerId, fromYear: 2015, toYear: 2016, fromDate: born("2015-06-15"), toDate: born("2016-06-15") },
    });
    await prisma.alert.create({ data: { childId: id, familyId, severity: "critical", category: "tamper", title: "t", body: "Test Child" } });
    await runUnconfirmedChildDeletion(NOW);
    expect(await find(id)).toBeNull();
    for (const table of CHILD_SCOPED_DELETE_ORDER) {
      if (["child", "deviceCommand", "deviceApp"].includes(table)) continue;
      const model = prisma[table] as unknown as { count: (a: object) => Promise<number> };
      expect([table, await model.count({ where: { childId: id } })]).toEqual([table, 0]);
    }
    expect(await find(sibling)).not.toBeNull();
    expect(await prisma.parent.count({ where: { familyId } })).toBe(1);
  });

  // Mutants: `lt` for `lte`; no check of the date.
  it("deletes at the date, not a moment before, and never a child without a date", async () => {
    const early = await addChild({ consentDueAt: new Date(NOW.getTime() + 1) });
    const none = await addChild({ consentDueAt: null });
    const due = await addChild();
    await runUnconfirmedChildDeletion(NOW);
    expect(await find(early)).not.toBeNull();
    expect(await find(none)).not.toBeNull();
    expect(await find(due)).toBeNull();
  });

  it("the switch off deletes nothing, also when a date is stored", async () => {
    vi.stubEnv("US_CONSENT_DELETION_ENABLED", "0");
    const id = await addChild();
    await runUnconfirmedChildDeletion(NOW);
    expect(await find(id)).toEqual({ consentDueAt: NOW });
  });

  // Mutants: leave out each of the three checks.
  it("keeps a child who turned 13, had a phone, or had a pairing decision, and empties the date", async () => {
    const teen = await addChild({ birthYear: 2014, birthDate: born("2014-01-22") });
    const phone = await addChild();
    await prisma.device.create({ data: { childId: phone, platform: "android", model: "Test", osVersion: "16" } });
    const decided = await addChild();
    await prisma.pairingDecision.create({
      data: { familyId, childId: decided, parentId: ownerId, claimId: "c", decision: "approved", platform: "android", model: "Test" },
    });
    await runUnconfirmedChildDeletion(NOW);
    for (const id of [teen, phone, decided]) expect(await find(id)).toEqual({ consentDueAt: null });
  });

  // Mutant: leave the date, so moving back to a US zone deletes a child who has used OSRA in between.
  it("a time zone outside the US empties the date; another US zone keeps it", async () => {
    const id = await addChild();
    await chooseFamilyTimeZone({ familyId, parentId: ownerId, timezone: "America/Chicago" });
    expect(await find(id)).toEqual({ consentDueAt: NOW });
    await chooseFamilyTimeZone({ familyId, parentId: ownerId, timezone: "Asia/Dubai" });
    expect(await find(id)).toEqual({ consentDueAt: null });
  });

  it("a corrected date of birth empties the date only when the child is not under 13", async () => {
    const id = await addChild();
    await updateChildProfile({ childId: id, parentId: ownerId, data: { birthDate: born("2017-06-15") } });
    expect(await find(id)).toEqual({ consentDueAt: NOW });
    await updateChildProfile({ childId: id, parentId: ownerId, data: { birthDate: born("2011-06-15") } });
    expect(await find(id)).toEqual({ consentDueAt: null });
  });

  // What #1477 will do: empty the date under the child's lock. Mutant: decide from the list read before the lock.
  it("a consent that is being saved when the job runs wins", async () => {
    const id = await addChild();
    let job: Promise<void> | undefined;
    await prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${id} FOR UPDATE`;
      job = runUnconfirmedChildDeletion(NOW);
      // The job must be waiting for this lock before the consent is saved, or the row proves nothing.
      await vi.waitFor(async () => {
        const [{ waiting }] = await prisma.$queryRaw<[{ waiting: bigint }]>`
          SELECT count(*) AS waiting FROM pg_stat_activity
          WHERE wait_event_type = 'Lock' AND query LIKE '%"Child"%FOR UPDATE%' AND query NOT LIKE '%pg_stat_activity%'`;
        expect(Number(waiting)).toBeGreaterThan(0);
      }, { timeout: 4_000, interval: 20 });
      await tx.child.update({ where: { id }, data: { consentDueAt: null } });
    }, { timeout: 10_000 });
    await job;
    expect(await find(id)).toEqual({ consentDueAt: null });
  });
});
