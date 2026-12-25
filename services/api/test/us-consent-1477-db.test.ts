import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #1477 on a real Postgres: notice, agreement, the store's charge, our email, and only then the open child. Runs on the
 * loopback, trust-only osra_test_* database CI provides, in its own schema. Synthetic families and stores only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "us_consent_1477";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The US consent tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "us_consent_1477");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});
vi.mock("../src/redis.js", () => ({
  getRedis: () => ({ get: async () => null, set: async () => "OK", del: async () => 1, publish: async () => 0 }),
  publishJson: vi.fn(async () => undefined), getJson: vi.fn(async () => null),
  setJson: vi.fn(async () => undefined), setJsonNx: vi.fn(async () => undefined),
}));

const { prisma } = await import("../src/db.js");
const { setEmailSender } = await import("../src/lib/email/index.js");
const { checkActiveConsent, protectionRunningSince } = await import("../src/lib/consent.js");
const { updateChildProfile } = await import("../src/lib/childProfile.js");
const { awaitingTimeZoneAnswer } = await import("../src/lib/familyTimeZone.js");
const { gateEndKind, lastNewStartFor } = await import("../src/lib/marketGate.js");
const { loadConsentPeriod } = await import("../src/lib/consentPeriod.js");
const { defaultRuleSetRow } = await import("../src/lib/defaultRules.js");
const { grantEntitlement, refundEntitlement, revokeEntitlement } = await import("../src/lib/entitlement.js");
const { agreeToUsConsentNotice, completeUsConsents, exportCharges, openUsConsentNotice, usConsentStatus, withdrawUsConsent } = await import("../src/lib/usChildConsent.js");
const { runUsChildCharges } = await import("../src/jobs/usChildCharges.js");
const { runUnconfirmedChildDeletion } = await import("../src/jobs/unconfirmedChildDeletion.js");
const { PlayUnavailable } = await import("../src/lib/billing/google.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const MINUTE = 60_000;
const soon = (minutes = 1) => new Date(Date.now() + minutes * MINUTE).toISOString();
const inAMonth = new Date(Date.now() + 30 * 86_400_000).toISOString();
const underTen = new Date(Date.UTC(new Date().getUTCFullYear() - 9, 0, 1));

type Mail = { to: string | string[]; subject: string; text: string; html: string; idempotencyKey?: string };
let mails: Mail[];
let mailWorks: boolean;
let familyId: string;
let ownerId: string;
let childId: string;
let token: string;
let asked: number;
let charge: Record<string, unknown>;
const EMAIL = "owner@example.test";

const addChild = async (over: object = {}) => {
  const child = await prisma.child.create({
    data: { familyId, displayName: "Test Child", birthYear: underTen.getUTCFullYear(), birthDate: underTen, ...over },
  });
  await prisma.consentRecord.create({ data: { childId: child.id, parentId: ownerId, method: "checkbox_attestation", jurisdiction: "US" } });
  await prisma.ruleSet.create({ data: defaultRuleSetRow(child.id) });
  return child.id;
};
/** An order number of this test's family. */
const order = (n: string) => `GPA.${familyId}.${n}`;
const open = async (id = childId) => (await checkActiveConsent(id, "US")).active;
const start = (id = childId) => openUsConsentNotice({ childId: id, parentId: ownerId, email: EMAIL });
const agree = async (id = childId) => {
  const opened = await start(id);
  if (!opened.ok) throw new Error(opened.error);
  return agreeToUsConsentNotice({ childId: id, parentId: ownerId, email: EMAIL, noticeHash: opened.noticeHash });
};
/** The store tells us about a paid period, as its notice does. */
const paidPeriod = (periodRef: string, over: object = {}) => grantEntitlement({
  familyId, source: "google_play", state: "active", productId: "com.osratech.family.monthly", expiresAt: inAMonth, autoRenews: true,
  storeRef: token, periodRef, effectiveAt: new Date().toISOString(), cause: "test", ...over,
});
const readers = {
  google_play: async () => {
    asked += 1;
    return { ref: order("1"), amount: "4.99", currency: "USD", chargedAt: soon(), state: "paid", trial: false, test: false, ...charge } as never;
  },
};
const run = (at?: Date) => runUsChildCharges(readers, { familyId, log: () => undefined, ...(at ? { now: () => at } : {}) });
const verdicts = async () => (await prisma.familyCharge.findMany({ where: { familyId }, orderBy: { createdAt: "asc" } })).map((c) => c.verdict);
const chargeMails = () => mails.filter((m) => m.idempotencyKey?.startsWith("us-child-charge-"));

describeDatabase("the parent's consent for a US child under 13 (real Postgres)", () => {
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
    vi.stubEnv("US_CHILD_CONSENT_ENABLED", "1");
    vi.spyOn(console, "log").mockImplementation(() => undefined);
    vi.spyOn(console, "error").mockImplementation(() => undefined);
    [mails, mailWorks, asked, charge] = [[], true, 0, {}];
    setEmailSender({
      name: "test",
      send: async (message) => {
        if (!mailWorks) return { ok: false, reason: "down", retryable: true };
        mails.push(message as Mail);
        return { ok: true, id: `mail-${mails.length}` };
      },
    });
    const family = await prisma.family.create({
      data: { name: "US Consent Test", region: "US", timezone: "America/New_York", timezoneSource: "device" },
    });
    familyId = family.id;
    token = `token-${familyId}`;
    ownerId = (await prisma.parent.create({
      data: { familyId, role: "owner", displayName: "Test Owner", email: `owner-${familyId}@example.test`, passwordHash: "x" },
    })).id;
    childId = await addChild();
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
    setEmailSender(null);
  });
  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  // Mutants: open at the agreement, at the payment, or before the email about it.
  it("opens the child only after notice, agreement, payment and our email, in that order", async () => {
    expect(await open()).toBe(false);
    expect(await usConsentStatus(childId)).toEqual({ required: true, available: true, state: "not_started" });
    await start();
    expect(mails).toHaveLength(1);
    expect((await usConsentStatus(childId)).state).toBe("opened");
    expect(await agree()).toEqual({ ok: true });
    expect(mails).toHaveLength(1); // the same notice is not mailed twice
    expect((await usConsentStatus(childId)).state).toBe("waiting_for_payment");
    expect(await open()).toBe(false);

    await paidPeriod(order("1"));
    expect((await usConsentStatus(childId)).state).toBe("confirming");
    mailWorks = false;
    await run();
    expect(await verdicts()).toEqual(["counts"]);
    expect(await open()).toBe(false);

    mailWorks = true;
    await run(new Date(Date.now() + 2 * MINUTE));
    expect(asked).toBe(1); // the store is not asked again for a charge we know
    expect(chargeMails()).toHaveLength(1);
    expect(await open()).toBe(true);
    expect(await usConsentStatus(childId)).toEqual({ required: false, available: false, state: "complete" });
    const row = await prisma.usChildConsent.findFirstOrThrow({ where: { childId } });
    const record = await prisma.consentRecord.findFirstOrThrow({ where: { childId, method: "store_payment_notice" } });
    expect(record).toMatchObject({ parentId: ownerId, jurisdiction: "US", ageGroup: "under_13" });
    expect(row).toMatchObject({ consentRecordId: record.id, noticeMessageId: "mail-1" });
    expect(row.confirmedAt).not.toBeNull();
  });

  it("the email names the charge, and nothing the store said is stored in the clear", async () => {
    await agree();
    await paidPeriod(order("1"));
    await run();
    const [mail] = chargeMails();
    expect(mail.to).toBe(`owner-${familyId}@example.test`);
    expect(mail.subject).toContain("$4.99");
    for (const part of ["Test Owner", "Google Play", "$4.99", "OSRA Family", "monthly", order("1"), "Next renewal"]) expect(mail.text).toContain(part);
    expect(mail.text).not.toMatch(/[{}]/);
    const [row] = await prisma.familyCharge.findMany({ where: { familyId } });
    expect(JSON.stringify(row)).not.toMatch(/GPA\.|token-/);
    expect(await exportCharges(familyId)).toMatchObject([{ store: "google_play", amount: "4.99", currency: "USD", orderNumber: order("1") }]);
  });

  // Mutants: each condition of `judge`.
  it.each([
    ["a trial", { trial: true }, "free"],
    ["nothing charged", { amount: "0" }, "free"],
    ["a refunded order", { state: "refunded" }, "refunded"],
    ["a payment from before the agreement", { chargedAt: soon(-60) }, "before_notice"],
  ])("%s does not count, and no email says it did", async (_name, answer, verdict) => {
    await agree();
    await paidPeriod(order("1"));
    charge = answer;
    await run();
    expect(await verdicts()).toEqual([verdict]);
    expect(chargeMails()).toHaveLength(0);
    expect(await open()).toBe(false);
    expect(await usConsentStatus(childId)).toMatchObject({ state: "waiting_for_next_payment", nextPaymentAt: inAMonth });
    // The renewal is real money, so it does.
    charge = { ref: order("1..0") };
    await paidPeriod(order("1..0"));
    await run();
    expect(await open()).toBe(true);
  });

  it("a payment that is still pending, or a silent store, is asked again later", async () => {
    await agree();
    await paidPeriod(order("1"));
    charge = { state: "waiting" };
    expect(await run()).toMatchObject({ settled: 0, unresolved: 1 });
    expect(await run()).toMatchObject({ settled: 0, unresolved: 0 }); // not before its time
    const down = { google_play: async () => { throw new PlayUnavailable("order_status_503"); } };
    await runUsChildCharges(down, { familyId, now: () => new Date(Date.now() + 2 * MINUTE), log: () => undefined });
    expect(await verdicts()).toEqual(["unread"]);
    charge = {};
    await run(new Date(Date.now() + 10 * MINUTE));
    expect(await open()).toBe(true);
  });

  it("a charge the store reports for another period is not taken for this one", async () => {
    await agree();
    await paidPeriod(order("1"));
    charge = { ref: order("other") };
    expect(await run()).toMatchObject({ unresolved: 1, completed: 0 });
    expect(await verdicts()).toEqual(["unread"]);
  });

  // Mutants: one agreement opens every child; a second payment is needed.
  it("one payment covers every child, but each needs their own agreement", async () => {
    const second = await addChild({ displayName: "Second Child" });
    await agree();
    await paidPeriod(order("1"));
    await run();
    expect([await open(), await open(second)]).toEqual([true, false]);
    await agree(second);
    expect(await completeUsConsents(familyId)).toBe(1);
    expect(await open(second)).toBe(true);
    expect(asked).toBe(1);
  });

  it("a refund or an ended plan no longer covers another child", async () => {
    await agree();
    await paidPeriod(order("1"));
    await run();
    const second = await addChild();
    await refundEntitlement({
      source: "google_play", productId: "p", expiresAt: null, autoRenews: false, storeRef: token, periodRef: order("1"),
      effectiveAt: new Date().toISOString(), cause: "test",
    });
    await agree(second);
    expect(await completeUsConsents(familyId)).toBe(0);
    await prisma.refundedPurchase.deleteMany({ where: { source: "google_play" } });
    expect(await completeUsConsents(familyId)).toBe(0); // the plan itself is off
    expect(await open(second)).toBe(false);
  });

  it("every later charge is emailed too, and no longer once the family has no such child", async () => {
    await agree();
    await paidPeriod(order("1"));
    await run();
    charge = { ref: order("1..0"), amount: "5.49" };
    await paidPeriod(order("1..0"));
    await run();
    expect(chargeMails().map((m) => m.subject)).toEqual([expect.stringContaining("$4.99"), expect.stringContaining("$5.49")]);
    await prisma.child.update({ where: { id: childId }, data: { birthDate: new Date("2010-01-01") } });
    await paidPeriod(order("1..1"));
    await run();
    expect(chargeMails()).toHaveLength(2);
    expect(asked).toBe(2);
    expect((await verdicts()).at(-1)).toBe("not_needed");
  });

  it("a plan that ended before the store answered is not guessed", async () => {
    await agree();
    await paidPeriod(order("1"));
    charge = { state: "waiting" };
    await run();
    await revokeEntitlement({
      familyId, source: "google_play", state: "expired", productId: "com.osratech.family.monthly", expiresAt: soon(-1), autoRenews: false,
      storeRef: token, periodRef: order("1"), effectiveAt: soon(), cause: "test",
    });
    await run(new Date(Date.now() + 5 * MINUTE));
    expect(await verdicts()).toEqual(["missed"]);
  });

  it("without our email about the notice there is no agreement", async () => {
    mailWorks = false;
    expect((await start()).ok).toBe(true); // the parent can read it
    expect(await agree()).toEqual({ ok: false, error: "notice_email_failed" });
    expect((await prisma.usChildConsent.findFirstOrThrow({ where: { childId } })).agreedAt).toBeNull();
    mailWorks = true;
    expect(await agree()).toEqual({ ok: true });
    expect(await prisma.usChildConsent.count({ where: { childId } })).toBe(1);
  });

  it("agreeing to a text other than the current one is refused", async () => {
    await start();
    const answer = { childId, parentId: ownerId, email: EMAIL };
    expect(await agreeToUsConsentNotice({ ...answer, noticeHash: "0".repeat(64) })).toEqual({ ok: false, error: "notice_changed" });
    // An earlier text the row holds is not the current one either.
    await prisma.usChildConsent.updateMany({ where: { childId }, data: { noticeHash: "1".repeat(64) } });
    expect(await agreeToUsConsentNotice({ ...answer, noticeHash: "1".repeat(64) })).toEqual({ ok: false, error: "notice_changed" });
    await agree();
    expect(await prisma.usChildConsent.count({ where: { childId, withdrawnAt: null } })).toBe(1);
  });

  it("two openings at once make one row", async () => {
    await Promise.all([start(), start(), start()]);
    expect(await prisma.usChildConsent.count({ where: { childId } })).toBe(1);
  });

  // Mutants: the withdrawal leaves the notice row; the tick box alone opens the child again.
  it("withdrawing closes the child, and only a new notice and agreement open it again", async () => {
    await agree();
    await paidPeriod(order("1"));
    await run();
    await prisma.$transaction(async (tx) => {
      await withdrawUsConsent(tx, childId, new Date());
      await tx.consentRecord.updateMany({ where: { childId, revokedAt: null }, data: { revokedAt: new Date() } });
    });
    expect(await open()).toBe(false);
    await prisma.consentRecord.create({ data: { childId, parentId: ownerId, method: "checkbox_attestation", jurisdiction: "US" } });
    await run();
    expect(await completeUsConsents(familyId)).toBe(0);
    expect(await open()).toBe(false);
    expect((await usConsentStatus(childId)).state).toBe("not_started");
    await agree();
    expect(await completeUsConsents(familyId)).toBe(1);
    expect(await open()).toBe(true);
  });

  // Mutants: the refund is not looked up; a charge that doesn't count is good enough; the row is not read again under the lock.
  it("only a charge that counts and was not refunded completes a consent, even while the plan is on", async () => {
    await agree();
    await paidPeriod(order("1"));
    charge = { trial: true };
    await run();
    const { id, periodRefHash } = await prisma.familyCharge.findFirstOrThrow({ where: { familyId } });
    await prisma.familyCharge.update({ where: { id }, data: { emailedAt: new Date() } });
    expect(await completeUsConsents(familyId)).toBe(0);
    await prisma.familyCharge.update({ where: { id }, data: { verdict: "counts" } });
    await prisma.refundedPurchase.create({ data: { source: "google_play", storeRefHash: periodRefHash } });
    expect(await completeUsConsents(familyId)).toBe(0);
    await prisma.refundedPurchase.updateMany({ where: { storeRefHash: periodRefHash }, data: { reversed: true } });
    expect(await completeUsConsents(familyId)).toBe(1);
  });

  it("a withdrawal that arrives while the consent is being completed wins", async () => {
    await agree();
    await paidPeriod(order("1"));
    await run();
    const second = await addChild();
    await agree(second);
    let completing: Promise<number> | undefined;
    await prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${second} FOR UPDATE`;
      completing = completeUsConsents(familyId); // finds the agreement, then waits for the lock
      await new Promise((resolve) => setTimeout(resolve, 300));
      await withdrawUsConsent(tx, second, new Date());
    });
    expect(await completing).toBe(0);
    expect(await open(second)).toBe(false);
  });

  it("completing it empties the date of the 30-day deletion and tells the phones", async () => {
    await prisma.child.update({ where: { id: childId }, data: { consentDueAt: new Date(), protectionEndConfirmedAt: new Date(), protectionEndConfirmedBy: ownerId } });
    const before = await prisma.ruleSet.findUniqueOrThrow({ where: { childId } });
    await agree();
    await paidPeriod(order("1"));
    await run();
    expect(await prisma.child.findUniqueOrThrow({ where: { id: childId } }))
      .toMatchObject({ consentDueAt: null, protectionEndConfirmedAt: null, protectionEndConfirmedBy: null });
    expect((await prisma.ruleSet.findUniqueOrThrow({ where: { childId } })).rulesVersion).toBe(before.rulesVersion + 1);
  });

  // #2047's rules for a new start. Mutants: the start is not stored; waiting commands are left; the watch ignores the consent.
  it("completing it is a new start: a Lock from before never comes back, and silence counts from now", async () => {
    await prisma.consentRecord.updateMany({ where: { childId }, data: { grantedAt: new Date(Date.now() - 5 * 86_400_000) } });
    const device = await prisma.device.create({ data: { childId, platform: "android", model: "Test phone", osVersion: "16" } });
    const lock = await prisma.deviceCommand.create({
      data: { deviceId: device.id, type: "lock", status: "pending", payload: {}, expiresAt: new Date(inAMonth) },
    });
    expect((await protectionRunningSince([childId])).has(childId)).toBe(false);
    await agree();
    await paidPeriod(order("1"));
    const from = Date.now();
    await run();
    expect((await prisma.deviceCommand.findUniqueOrThrow({ where: { id: lock.id } })).status).toBe("expired");
    expect((await protectionRunningSince([childId])).get(childId)!.getTime()).toBeGreaterThanOrEqual(from);
  });

  // Mutants: the time zone rule, the end kind or the profile edit forgets the consent.
  it("a filled US time zone doesn't close or pause a child whose parent consented, and a corrected date is no new start", async () => {
    await prisma.family.update({ where: { id: familyId }, data: { region: "OTHER" } });
    await prisma.consentRecord.updateMany({ where: { childId }, data: { jurisdiction: "OTHER" } });
    const waiting = async () => {
      const family = await prisma.family.findUniqueOrThrow({ where: { id: familyId }, include: { children: { include: { consents: true } } } });
      return awaitingTimeZoneAnswer(family.children, family).length;
    };
    expect([await waiting(), await gateEndKind(childId, "not_yet_available")]).toEqual([1, "pause"]);
    await agree();
    await paidPeriod(order("1"));
    await run();
    expect([await waiting(), await gateEndKind(childId, "not_yet_available")]).toEqual([0, null]);
    const { protectionRestartedAt } = await prisma.child.findUniqueOrThrow({ where: { id: childId } });
    const older = new Date(Date.UTC(underTen.getUTCFullYear() - 5, 0, 1));
    expect(await updateChildProfile({ childId, parentId: ownerId, data: { birthDate: older } })).toMatchObject({ ok: true });
    expect((await prisma.child.findUniqueOrThrow({ where: { id: childId } })).protectionRestartedAt).toEqual(protectionRestartedAt);
  });

  // The phone's uploads carry the period's reference. Mutants: the 13th birthday starts a period although the parent had
  // consented; a consent withdrawn later no longer counts for that day.
  it("the 13th birthday starts nothing new for a child whose parent consented, so nothing collected is thrown away", async () => {
    const DAY = 86_400_000;
    const soon13 = new Date(Date.now() + 4 * DAY);
    const birthDate = new Date(Date.UTC(soon13.getUTCFullYear() - 13, soon13.getUTCMonth(), soon13.getUTCDate()));
    const later = new Date(Date.now() + 10 * DAY);
    const without = await addChild({ birthDate, birthYear: birthDate.getUTCFullYear() });
    const child = await addChild({ birthDate, birthYear: birthDate.getUTCFullYear() });
    await agree(child);
    await paidPeriod(order("1"));
    await run();
    expect(await open(child)).toBe(true);
    const before = await loadConsentPeriod(child);
    expect((await loadConsentPeriod(child, prisma, later))!.reference).toBe(before!.reference);
    expect((await lastNewStartFor(without, prisma, later))!.getTime()).toBeGreaterThan(Date.now());

    const start = await lastNewStartFor(child, prisma, later);
    await prisma.consentRecord.updateMany({ where: { childId: child }, data: { revokedAt: new Date(Date.now() + 8 * DAY) } });
    expect(await lastNewStartFor(child, prisma, later)).toEqual(start);
    await prisma.consentRecord.updateMany({ where: { childId: child }, data: { revokedAt: new Date() } });
    expect((await lastNewStartFor(child, prisma, later))!.getTime()).toBeGreaterThan(Date.now());
  });

  // The rule from #2102. Mutants: no lock on the child; the date emptied outside the transaction.
  it("the deletion job running at the same moment never deletes a child whose consent was stored", async () => {
    vi.stubEnv("US_CONSENT_DELETION_ENABLED", "1");
    await agree();
    await paidPeriod(order("1"));
    await run();
    for (let round = 0; round < 8; round++) {
      const id = await addChild({ consentDueAt: new Date(Date.now() - MINUTE) });
      await agree(id);
      await Promise.all([completeUsConsents(familyId), runUnconfirmedChildDeletion()]);
      const child = await prisma.child.findUnique({ where: { id } });
      const records = await prisma.consentRecord.count({ where: { childId: id, method: "store_payment_notice" } });
      expect(child ? [child.consentDueAt, records] : [null, records + 1]).toEqual([null, 1]);
    }
  });

  it("with the step off nothing opens, nothing is asked and nothing is sent", async () => {
    await agree();
    await paidPeriod(order("1"));
    await run();
    mails = [];
    await paidPeriod(order("2"));
    vi.stubEnv("US_CHILD_CONSENT_ENABLED", "0");
    vi.stubEnv("NODE_ENV", "production");
    expect(await open()).toBe(false); // also with the consent stored
    vi.stubEnv("US_CHILD_CONSENT_ENABLED", "1"); // no setting opens it in production
    expect(await open()).toBe(false);
    expect(await start()).toEqual({ ok: false, error: "consent_step_unavailable" });
    expect(await usConsentStatus(childId)).toEqual({ required: true, available: false, state: null });
    await run();
    expect([mails.length, asked]).toEqual([0, 1]);
  });

  it("a child the rule does not cover is left alone", async () => {
    const teen = await addChild({ birthDate: new Date("2010-01-01") });
    expect(await open(teen)).toBe(true);
    expect(await start(teen)).toEqual({ ok: false, error: "consent_step_unavailable" });
    expect(await usConsentStatus(teen)).toEqual({ required: false, available: false, state: null });
  });
});
