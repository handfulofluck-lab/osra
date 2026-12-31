import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { PlayUnavailable, type PlayClient, type VerifiedPurchase } from "../src/lib/billing/google.js";
import type { EmailMessage, EmailResult } from "../src/lib/email/index.js";

/**
 * #2024: protection pauses only on a store's own word, only after every parent was warned, and ends with a payment. On a
 * real Postgres: the loopback, trust-only osra_test_* database CI provides, in its own schema. Everything is synthetic.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "service_pause_2024";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The pause tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "service_pause_2024");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});
const pushed = vi.hoisted(() => vi.fn(async () => ({ recipients: 1, delivered: 1, pruned: 0, skipped: null })));
vi.mock("../src/lib/push/notify.js", async (original) => ({ ...(await original<object>()), notifyParentsOfAlert: pushed }));
vi.mock("../src/realtime/gateway.js", async (original) => ({ ...(await original<object>()), publishFamilyEvent: async () => {} }));

const { prisma } = await import("../src/db.js");
const { grantEntitlement, revokeEntitlement } = await import("../src/lib/entitlement.js");
const { massPauseLimit, runServicePause, startServicePauseScheduler, stopServicePauseScheduler } = await import("../src/jobs/servicePause.js");
const { endingOf, holdOf } = await import("../src/lib/servicePause.js");
const { servicePauseCommand } = await import("../src/ops/service-pause-cli.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const MIN = 60_000;
const HOUR = 60 * MIN;
const DAY = 24 * HOUR;
/** Monday, noon in Dubai. 48 hours and the room to try again end on Wednesday evening, so the pause is on Thursday. */
const MONDAY = Date.parse("2027-01-04T08:00:00Z");
const THURSDAY_TEN = Date.parse("2027-01-07T06:00:00Z");

let now: Date;
let mails: EmailMessage[];
let mailer: (message: EmailMessage) => Promise<EmailResult>;
let says: Partial<VerifiedPurchase> | Error;
let meanwhile: (() => Promise<unknown>) | undefined;
let asked: string[];
let events: [string, Record<string, unknown> | undefined][];
let n = 0;

const play: PlayClient = {
  verifySubscription: async (token) => {
    asked.push(token);
    await meanwhile?.();
    if (says instanceof Error) throw says;
    return {
      familyIdFromObfuscatedAccountId: null, state: "on_hold", storeRef: token, expiryTime: new Date(MONDAY - DAY).toISOString(),
      productId: "family.monthly", linkedStoreRef: null, autoRenews: true, acknowledgementState: "acknowledged", ...says,
    };
  },
  acknowledgeSubscription: async () => {},
};
const run = (extra: object = {}) => runServicePause({
  enabled: true, stores: { google_play: play }, clock: () => now, log: (event, fields) => events.push([event, fields]),
  sender: { name: "test", send: (message) => { mails.push(message); return mailer(message); } }, ...extra,
});
const runAt = (ms: number, extra: object = {}) => { now = new Date(ms); return run(extra); };
const names = () => events.map(([event]) => event);

async function family(parents = ["owner"], timezone = "Asia/Dubai") {
  n++;
  const { id } = await prisma.family.create({ data: { name: "Pause Test", region: "EU", timezone } });
  for (const [i, role] of parents.entries()) {
    await prisma.parent.create({ data: { familyId: id, email: `parent-${n}-${i}@example.invalid`, passwordHash: "x", displayName: "P", role, createdAt: new Date(MONDAY - 90 * DAY) } });
  }
  return id;
}
const bought = (familyId: string, state: "active" | "grace" | "on_hold" | "paused" | "pending", extra: object = {}) =>
  grantEntitlement({
    familyId, source: "google_play", productId: "family.monthly", expiresAt: new Date(MONDAY - DAY).toISOString(), autoRenews: true,
    storeRef: `token-${familyId}`, effectiveAt: new Date(MONDAY - HOUR).toISOString(), cause: "test", state, ...extra,
  });
const paid = (familyId: string) => bought(familyId, "active", { expiresAt: new Date(now.getTime() + 30 * DAY).toISOString(), effectiveAt: now.toISOString() });
const heldFamily = async (parents?: string[], timezone?: string) => { const id = await family(parents, timezone); await bought(id, "on_hold"); return id; };
const plain = (i: number) => mails[i].text.replace(/[\u2066-\u2069]/g, "");
const pauseOf = (familyId: string) => prisma.servicePause.findUnique({ where: { familyId } });
const stateOf = async (familyId: string) => (await pauseOf(familyId))?.state ?? "running";
/** Warned on Monday, paused on Thursday. */
async function pausedFamily() {
  const id = await heldFamily();
  await runAt(MONDAY);
  await runAt(THURSDAY_TEN);
  expect(await stateOf(id)).toBe("paused");
  return id;
}

describeDatabase("pausing protection when a payment failed (real Postgres)", () => {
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
    await prisma.alert.deleteMany();
    await prisma.device.deleteMany();
    await prisma.child.deleteMany();
    await prisma.parent.deleteMany();
    await prisma.family.deleteMany();
    await prisma.pauseControl.update({ where: { id: 1 }, data: { leaseUntil: new Date(0), stoppedAt: null, releasedAt: null } });
    [mails, asked, events, says] = [[], [], [], {}];
    mailer = async () => ({ ok: true });
    meanwhile = undefined;
    now = new Date(MONDAY);
    pushed.mockClear();
  });
  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  it("warns every parent by e-mail and push, waits at least 48 hours, and pauses at ten in the family's morning", async () => {
    const id = await heldFamily(["owner", "co-parent"]);
    await run();
    expect(mails.map((mail) => mail.to)).toEqual([`parent-${n}-0@example.invalid`, `parent-${n}-1@example.invalid`]);
    expect(mails[0].text).toContain("7 Jan 2027, 10:00 (Asia/Dubai)");
    expect(pushed).toHaveBeenCalledOnce();
    expect(pushed).toHaveBeenCalledWith(id, expect.objectContaining({ category: "service_pause", severity: "critical" }), undefined, { bypassPrefs: true });
    expect(await pauseOf(id)).toMatchObject({ state: "running", version: 0, pausesAt: new Date(THURSDAY_TEN), warnedAt: now });

    await runAt(THURSDAY_TEN - 10 * MIN);
    expect([await stateOf(id), asked]).toEqual(["running", []]);
    await runAt(THURSDAY_TEN);
    expect(await pauseOf(id)).toMatchObject({ state: "paused", version: 1, since: now, pausesAt: null });
    expect([mails.length, pushed.mock.calls.length, asked.length]).toEqual([2, 1, 1]);
    await runAt(THURSDAY_TEN + DAY);
    expect(await pauseOf(id)).toMatchObject({ state: "paused", version: 1 });
  });

  it("starts protection again with the payment itself, at any hour, and then needs a new warning", async () => {
    const id = await pausedFamily();
    now = new Date(THURSDAY_TEN + 15 * HOUR);
    await paid(id);
    expect(await pauseOf(id)).toMatchObject({ state: "running", version: 2, pausesAt: null, warnedAt: null });
    await bought(id, "on_hold", { effectiveAt: new Date(now.getTime() + 30 * DAY).toISOString() });
    await runAt(now.getTime() + 30 * DAY);
    expect(await stateOf(id)).toBe("running");
    expect(mails).toHaveLength(2);
  });

  it("calls an announced pause off when the payment works, and starts again with the right words when the plan ends before it", async () => {
    const [payer, leaver] = [await heldFamily(), await heldFamily()];
    await run();
    now = new Date(MONDAY + DAY);
    await paid(payer);
    await revokeEntitlement({
      familyId: leaver, source: "google_play", productId: "family.monthly", expiresAt: new Date(MONDAY - DAY).toISOString(), autoRenews: false,
      storeRef: `token-${leaver}`, effectiveAt: now.toISOString(), cause: "test", state: "expired",
    });
    expect(await pauseOf(payer)).toMatchObject({ pausesAt: null, version: 0 });
    mails = [];
    await runAt(MONDAY + DAY);
    expect(await pauseOf(leaver)).toMatchObject({ reason: "ended", reminded: true, pausesAt: new Date(THURSDAY_TEN + DAY) });
    expect(plain(0)).toContain("Your family plan has ended. Protection stops on 8 Jan 2027, 10:00 (Asia/Dubai).");
    await runAt(THURSDAY_TEN);
    expect([await stateOf(payer), await stateOf(leaver), asked, mails.length]).toEqual(["running", "running", [], 1]);
  });

  describe("a fault never pauses a family", () => {
    it.each([
      ["whose renewal notice is missing", (id: string) => bought(id, "active")],
      ["in the store's grace period", (id: string) => bought(id, "grace")],
      ["whose first payment has not cleared", (id: string) => bought(id, "pending")],
      ["with another valid plan", async (id: string) => { await bought(id, "on_hold"); await bought(id, "active", { source: "app_store", storeRef: `a-${id}` }); }],
      ["with a grant that still runs", async (id: string) => { await bought(id, "on_hold"); await bought(id, "active", { source: "grant", storeRef: `g-${id}`, expiresAt: new Date(MONDAY + 60 * DAY).toISOString() }); }],
      ["that never had a plan", async () => {}],
    ])("%s", async (_name, setUp) => {
      const id = await family();
      await setUp(id);
      await run();
      await runAt(THURSDAY_TEN);
      expect([await stateOf(id), mails, asked]).toEqual(["running", [], []]);
    });

    it.each(["grant", "trial"])("but a %s that has run out keeps nobody running", async (source) => {
      const id = await heldFamily();
      await bought(id, "active", { source, storeRef: `g-${id}` });
      await run();
      expect(mails).toHaveLength(1);
    });

    it("when the store does not answer at the moment itself, and the team hears of it", async () => {
      const id = await heldFamily();
      await run();
      says = new PlayUnavailable("verify_status_503");
      await runAt(THURSDAY_TEN);
      expect([await stateOf(id), names().at(-1)]).toEqual(["running", "service_pause.not_confirmed"]);
      await runAt(THURSDAY_TEN + 10 * MIN, { stores: {} });
      expect(await stateOf(id)).toBe("running");
      says = {};
      await runAt(THURSDAY_TEN + 3 * HOUR);
      expect(await stateOf(id)).toBe("running");
      await runAt(THURSDAY_TEN + DAY);
      expect(await stateOf(id)).toBe("paused");
    });

    it("when the store says at the moment itself that the payment worked", async () => {
      const id = await heldFamily();
      await run();
      says = { state: "active", expiryTime: new Date(THURSDAY_TEN + 25 * DAY).toISOString() };
      await runAt(THURSDAY_TEN);
      expect(await pauseOf(id)).toMatchObject({ state: "running", version: 0, pausesAt: null });
    });

    it("when the hourly re-check took the purchase while the store was being asked, so the answer could not be used", async () => {
      const id = await heldFamily();
      await run();
      says = { state: "active", expiryTime: new Date(THURSDAY_TEN + 25 * DAY).toISOString() };
      meanwhile = () => prisma.familyPurchase.updateMany({ data: { nextCheckAt: new Date(THURSDAY_TEN + HOUR) } });
      await runAt(THURSDAY_TEN);
      expect([await stateOf(id), names().at(-1)]).toEqual(["running", "service_pause.not_confirmed"]);
    });

    it("when the store says at the moment itself that the plan has ended: that needs its own warning first", async () => {
      const id = await heldFamily();
      await run();
      says = { state: "expired" };
      await runAt(THURSDAY_TEN);
      expect([asked.length, await stateOf(id)]).toEqual([1, "running"]);
      await runAt(THURSDAY_TEN + 10 * MIN);
      expect([mails.length, (await pauseOf(id))!.reason, (await pauseOf(id))!.pausesAt]).toEqual([2, "ended", new Date(THURSDAY_TEN + 3 * DAY)]);
    });

    it("when a payment arrives together with the pause: the payment wins", async () => {
      const id = await heldFamily();
      await run();
      now = new Date(THURSDAY_TEN);
      await Promise.all([run(), paid(id)]);
      expect(await stateOf(id)).toBe("running");
    });
  });

  describe("no pause without 48 hours of warning for every parent", () => {
    it("tries a failed e-mail again, writes to nobody twice, and counts from the last one", async () => {
      const id = await heldFamily(["owner", "co-parent"]);
      mailer = async (message) => (String(message.to).endsWith("-1@example.invalid") ? { ok: false, reason: "x", retryable: true } : { ok: true });
      await run();
      expect([(await pauseOf(id))?.warnedAt, names().at(-1)]).toEqual([null, "service_pause.not_warned"]);
      mailer = async () => ({ ok: true });
      await runAt(MONDAY + 10 * MIN);
      expect(mails).toHaveLength(3);
      expect((await pauseOf(id))?.warnedAt).toEqual(now);
      expect(pushed).toHaveBeenCalledOnce();
    });

    it("moves the time and warns everyone again when 48 hours are no longer left", async () => {
      const id = await heldFamily(["owner", "co-parent"]);
      mailer = async (message) => (String(message.to).endsWith("-1@example.invalid") ? { ok: false, reason: "x", retryable: true } : { ok: true });
      await run();
      mailer = async () => ({ ok: true });
      await runAt(THURSDAY_TEN - 48 * HOUR + MIN);
      expect((await pauseOf(id))!.pausesAt).toEqual(new Date(THURSDAY_TEN + DAY));
      expect(mails).toHaveLength(4);
      await runAt(THURSDAY_TEN);
      expect(await stateOf(id)).toBe("running");
      await runAt(THURSDAY_TEN + DAY);
      expect(await stateOf(id)).toBe("paused");
    });

    it.each([
      ["an address that refuses for good", { ok: false, reason: "x", retryable: false }],
      ["a sender that only writes to the log", { ok: true, delivered: false }],
    ] as [string, EmailResult][])("%s warns nobody, so nothing pauses", async (_name, result) => {
      const id = await heldFamily();
      mailer = async () => result;
      await run();
      await runAt(MONDAY + 10 * MIN);
      expect(mails).toHaveLength(result.ok ? 2 : 1);
      await runAt(THURSDAY_TEN);
      expect([await stateOf(id), names().at(-1)]).toEqual(["running", "service_pause.not_warned"]);
    });
  });

  it("says what the parent must know: a locked device that is offline, SOS where there is one, and who can pay", async () => {
    const id = await family(["owner", "co-parent"]);
    await bought(id, "on_hold");
    const child = await prisma.child.create({ data: { familyId: id, displayName: "C", birthYear: 2016 } });
    const device = (platform: string, model: string, status: string) =>
      prisma.device.create({ data: { childId: child.id, platform, model, status, osVersion: "1", pairedAt: new Date(MONDAY - DAY), lastSeen: new Date(status === "online" ? MONDAY : MONDAY - DAY) } });
    await device("android", "Tab A9", "offline");
    await device("android", "Pixel 8", "online");
    await device("ios", "iPhone 12", "online");
    await run();
    const [owner, coParent] = mails.map((mail) => mail.text.replace(/[\u2066-\u2069]/g, ""));
    expect(owner).toContain("Tab A9 has been offline since 3 Jan 2027, 12:00 (Asia/Dubai). If it's locked, it stays locked until it's online again.");
    expect(owner).toContain("SOS still works on Pixel 8 when it's online.");
    expect(owner).not.toContain("SOS still works on Tab A9");
    expect(owner).not.toContain("Pixel 8 has been offline");
    expect(owner).not.toContain("iPhone");
    expect(owner).toContain("https://play.google.com/store/account/subscriptions");
    expect(coParent).toContain("Ask the family owner to update the payment method.");
    expect(coParent).not.toContain("https://play.google.com");
  });

  it.each([
    ["on_hold", "The last payment didn't go through.", "The last payment for your family's plan didn't go through. Protection pauses on 7 Jan 2027, 10:00 (Asia/Dubai) if it's still unpaid."],
    ["paused", "The family's subscription is paused in the store.", "The family's subscription is paused in Google Play, so protection pauses on 7 Jan 2027, 10:00 (Asia/Dubai)."],
  ] as const)("gives the true reason in the push and the e-mail: %s", async (state, short, long) => {
    const id = await family();
    await bought(id, state);
    await run();
    expect(pushed).toHaveBeenCalledWith(id, expect.objectContaining({ body: `${short} Open the family plan to see when protection pauses.` }), undefined, { bypassPrefs: true });
    expect(mails[0].text.replace(/[\u2066-\u2069]/g, "")).toContain(long);
  });

  // Mutant: trust the stored status, which stays "online" until the next silence check.
  it("promises no SOS for a phone that has been silent for a day, although nothing has marked it offline yet", async () => {
    const id = await heldFamily();
    const child = await prisma.child.create({ data: { familyId: id, displayName: "C", birthYear: 2016 } });
    await prisma.device.create({ data: { childId: child.id, platform: "android", model: "Tab A9", status: "online", osVersion: "1", pairedAt: new Date(MONDAY - 2 * DAY), lastSeen: new Date(MONDAY - DAY) } });
    await run();
    const text = mails[0].text.replace(/[\u2066-\u2069]/g, "");
    expect(text).toContain("Tab A9 has been offline since");
    expect(text).not.toContain("SOS still works");
  });

  it("promises SOS only for a device whose app has it", async () => {
    const id = await heldFamily();
    const child = await prisma.child.create({ data: { familyId: id, displayName: "C", birthYear: 2016 } });
    for (const platform of ["android", "windows", "ios", "macos"]) {
      await prisma.device.create({ data: { childId: child.id, platform, model: `The ${platform}`, status: "online", osVersion: "1", pairedAt: new Date(MONDAY - DAY), lastSeen: new Date(MONDAY) } });
    }
    await run();
    // One line for all, in both languages, each name isolated on its own.
    expect(mails[0].text.match(/SOS still works.*/g)).toEqual([expect.stringMatching(/when these devices are online: \u2068The (android|windows)\u2069, \u2068The (android|windows)\u2069\.$/)]);
    expect(mails[0].text).toMatch(/\u2068The (android|windows)\u2069، \u2068The (android|windows)\u2069/);
    expect(mails[0].text).not.toMatch(/The ios/);
  });

  describe("a plan that ends (#2024)", () => {
    const FRIDAY_WEEK = Date.parse("2027-01-15T09:00:00Z");
    const SATURDAY_TEN = Date.parse("2027-01-16T06:00:00Z");
    const ends = (id: string, at: number, extra: object = {}) =>
      bought(id, "active", { autoRenews: false, expiresAt: new Date(at).toISOString(), effectiveAt: now.toISOString(), ...extra });
    const over = (id: string, state: "expired" | "refunded" | "superseded" | "abandoned" = "expired", extra: object = {}) => revokeEntitlement({
      familyId: id, source: "google_play", productId: "family.monthly", expiresAt: new Date(now.getTime() - MIN).toISOString(), autoRenews: false,
      storeRef: `token-${id}`, effectiveAt: now.toISOString(), cause: "test", state, ...extra,
    });

    it("warns when renewal is switched off and once more 48 hours before, and pauses on the store's word", async () => {
      const id = await family(["owner", "co-parent"]);
      await ends(id, FRIDAY_WEEK);
      await run();
      expect([mails.length, plain(0)]).toEqual([2, expect.stringContaining("Your family plan ends on 15 Jan 2027, 13:00 (Asia/Dubai). Protection stops on 16 Jan 2027, 10:00 (Asia/Dubai).")]);
      expect(mails[0].subject).toContain("Your family plan is ending");
      expect([plain(0), plain(1)]).toEqual([expect.stringContaining("Resubscribe in the OSRA app"), expect.stringContaining("Ask the family owner to resubscribe")]);
      expect(await pauseOf(id)).toMatchObject({ reason: "ended", reminded: false, pausesAt: new Date(SATURDAY_TEN), warnedAt: now });

      await runAt(SATURDAY_TEN - 55 * HOUR);
      expect(mails).toHaveLength(2);
      await runAt(SATURDAY_TEN - 54 * HOUR);
      expect([mails.length, pushed.mock.calls.length]).toEqual([4, 2]);
      expect(mails[2].subject).toContain("Protection will stop soon");
      expect(pushed.mock.calls.map(([, alert]: unknown[]) => (alert as { title: string }).title)).toEqual(["Your family plan is ending", "Protection will stop soon"]);
      expect(pushed.mock.calls.map(([, alert]: unknown[]) => (alert as { metadata: object }).metadata)).toMatchObject([{ type: "plan_ending" }, { type: "stop_announced" }]);
      expect(new Set(mails.map((mail) => mail.idempotencyKey)).size).toBe(4);
      expect(await pauseOf(id)).toMatchObject({ reminded: true, pausesAt: new Date(SATURDAY_TEN), warnedAt: now });
      await runAt(SATURDAY_TEN - 54 * HOUR + 10 * MIN);
      expect(mails).toHaveLength(4);

      now = new Date(FRIDAY_WEEK + MIN);
      await over(id);
      says = { state: "expired", autoRenews: false, expiryTime: new Date(FRIDAY_WEEK).toISOString() };
      await runAt(SATURDAY_TEN - 10 * MIN);
      expect(await stateOf(id)).toBe("running");
      await runAt(SATURDAY_TEN);
      expect([await stateOf(id), mails.length, asked.length]).toEqual(["paused", 4, 1]);
      now = new Date(SATURDAY_TEN + HOUR);
      await paid(id);
      expect(await pauseOf(id)).toMatchObject({ state: "running", reason: null, reminded: false });
    });

    it("never takes our own clock for the end: a store that still says active pauses nobody", async () => {
      const id = await family();
      await ends(id, FRIDAY_WEEK);
      await run();
      await runAt(SATURDAY_TEN - 54 * HOUR);
      says = { state: "active", autoRenews: false, expiryTime: new Date(FRIDAY_WEEK).toISOString() };
      await runAt(SATURDAY_TEN);
      expect([await stateOf(id), asked.length]).toEqual(["running", 1]);
      says = new PlayUnavailable("verify_status_503");
      await runAt(SATURDAY_TEN + 10 * MIN);
      expect([await stateOf(id), names().at(-1)]).toEqual(["running", "service_pause.not_confirmed"]);
    });

    it("sends one message, not two on one day, when the end is near or already past", async () => {
      const [near, past] = [await family(), await family()];
      await ends(near, MONDAY + DAY);
      await over(past);
      await run();
      for (const id of [near, past]) expect(await pauseOf(id)).toMatchObject({ reminded: true, pausesAt: new Date(THURSDAY_TEN) });
      now = new Date(MONDAY + DAY + MIN);
      await over(near);
      says = { state: "expired", autoRenews: false };
      await runAt(THURSDAY_TEN);
      expect([await stateOf(near), await stateOf(past), mails.length]).toEqual(["paused", "paused", 2]);
    });

    it("does not warn again when the store only repeats the end, and calls it off when renewal is back on", async () => {
      const id = await family();
      await ends(id, FRIDAY_WEEK);
      await run();
      now = new Date(MONDAY + DAY);
      await ends(id, FRIDAY_WEEK);
      await run();
      expect(mails).toHaveLength(1);
      now = new Date(MONDAY + 2 * DAY);
      await ends(id, FRIDAY_WEEK, { autoRenews: true });
      await run();
      expect([mails.length, (await pauseOf(id))!.pausesAt]).toEqual([1, null]);
    });

    it("warns anew when a refund ends the plan long before its date", async () => {
      const id = await family();
      await ends(id, MONDAY + 300 * DAY);
      await run();
      now = new Date(MONDAY + DAY);
      await over(id, "refunded");
      await run();
      expect([mails.length, (await pauseOf(id))!.pausesAt]).toEqual([2, new Date(THURSDAY_TEN + DAY)]);
    });

    it.each([
      ["another plan that renews", (id: string) => bought(id, "active", { source: "app_store", storeRef: `a-${id}` })],
      ["a grant that still runs", (id: string) => bought(id, "active", { source: "grant", autoRenews: false, storeRef: `g-${id}`, expiresAt: new Date(MONDAY + 60 * DAY).toISOString() })],
      ["another plan in the store's grace period", (id: string) => bought(id, "grace", { source: "app_store", autoRenews: false, storeRef: `a-${id}` })],
    ])("leaves a family alone that has %s, before and after the end", async (_name, setUp) => {
      const [before, after] = [await family(), await family()];
      await ends(before, FRIDAY_WEEK);
      await over(after);
      for (const id of [before, after]) await setUp(id);
      await run();
      expect([mails, await stateOf(before), await stateOf(after)]).toEqual([[], "running", "running"]);
    });

    it("takes no pause from a plan that was only a grant, was replaced, or never began", async () => {
      const [granted, replaced, unpaid] = [await family(), await family(), await family()];
      await bought(granted, "active", { source: "grant", storeRef: `g-${granted}` });
      await over(replaced, "superseded");
      await over(unpaid, "abandoned");
      await run();
      expect(mails).toEqual([]);
    });

    it("lists the steps to remove OSRA Kids only for the kinds of device the family has", async () => {
      const id = await family();
      await over(id);
      const child = await prisma.child.create({ data: { familyId: id, displayName: "C", birthYear: 2016 } });
      for (const platform of ["android", "ios"]) {
        await prisma.device.create({ data: { childId: child.id, platform, model: "M", status: "online", osVersion: "1", pairedAt: new Date(MONDAY - DAY), lastSeen: new Date(MONDAY) } });
      }
      await run();
      expect(["Android: ", "iPhone: ", "Windows: ", "you never have to pay to remove it"].map((words) => plain(0).includes(words))).toEqual([true, true, false, true]);
    });

    it("names the parent PIN only for an offline device whose lock takes it", async () => {
      const id = await family();
      await over(id);
      const child = await prisma.child.create({ data: { familyId: id, displayName: "C", birthYear: 2016 } });
      for (const [platform, status] of [["android", "offline"], ["ios", "offline"], ["windows", "offline"], ["windows", "online"]]) {
        await prisma.device.create({ data: { childId: child.id, platform, model: `The ${status} ${platform}`, status, osVersion: "1", pairedAt: new Date(MONDAY - DAY), lastSeen: new Date(MONDAY) } });
      }
      await run();
      expect([...new Set(plain(0).match(/The \w+ \w+ has been offline since .+?\. If it's locked, .+?\./g))].map((line) => line.replace(/ has been .+? If/, " … If")).sort()).toEqual([
        "The offline android … If it's locked, it stays locked until it's online again.",
        "The offline ios … If it's locked, it stays locked until it's online again.",
        "The offline windows … If it's locked, unlock it with your parent PIN on the device.",
      ]);
    });

    it("the team can end it, and the same ended plan does not bring it back", async () => {
      const id = await family();
      await ends(id, FRIDAY_WEEK);
      await run();
      await servicePauseCommand(["--resume", id], now);
      await runAt(MONDAY + 10 * MIN);
      now = new Date(FRIDAY_WEEK + MIN);
      await over(id);
      await run();
      expect([mails.length, (await pauseOf(id))!.pausesAt]).toEqual([1, null]);
    });
  });

  describe("a free trial that ends (#2484)", () => {
    /** Friday 15 January, noon in Dubai. The pause is on Saturday at ten. */
    const END = Date.parse("2027-01-15T08:00:00Z");
    const SATURDAY_TEN = Date.parse("2027-01-16T06:00:00Z");
    const trial = (familyId: string, end = END, over: { periodStartedAt?: Date | null; createdAt?: Date } = {}) => prisma.familyPurchase.create({
      data: {
        familyId, source: "trial", productId: "trial", storeRefHash: createHash("sha256").update(`trial:${familyId}`).digest("hex"), status: "active",
        periodStartedAt: new Date(end - 14 * DAY), expiresAt: new Date(end), autoRenews: false, lastVerifiedAt: new Date(end - 14 * DAY), cause: "trial",
        createdAt: new Date(end - 14 * DAY), ...over,
      },
    });
    /** What a purchase does to a running trial in `entitlement.ts`. */
    const replaced = (familyId: string) => prisma.familyPurchase.updateMany({ where: { familyId, source: "trial" }, data: { status: "superseded", endedAt: now } });
    const subscribes = async (id: string) => { await replaced(id); await paid(id); };

    // Mutants: warn on the first day; wait for a store's word; warn once only; call it a plan and say "resubscribe".
    it("is quiet for the first week, warns twice in the words of a trial, and pauses the morning after the end", async () => {
      const id = await family(["owner", "co-parent"]);
      await trial(id);
      await runAt(END - 14 * DAY + MIN);
      await runAt(END - 7 * DAY - MIN);
      expect([mails, await pauseOf(id)]).toEqual([[], null]);

      await runAt(END - 7 * DAY);
      expect(mails.map((mail) => mail.subject)).toEqual([expect.stringContaining("Your free trial is ending"), expect.stringContaining("Your free trial is ending")]);
      expect(plain(0)).toContain("Your free trial ends on 15 Jan 2027, 12:00 (Asia/Dubai). Protection stops on 16 Jan 2027, 10:00 (Asia/Dubai).");
      expect([plain(0), plain(1)]).toEqual([
        expect.stringContaining("Nothing is charged automatically. Subscribe in the OSRA app"), expect.stringContaining("Ask the family owner to subscribe"),
      ]);
      expect([plain(0), plain(1)].map((text) => text.includes("Already subscribed?"))).toEqual([true, false]);
      expect([plain(0), plain(1)].join()).not.toMatch(/resubscribe|family plan (ends|has ended)/i);
      await runAt(END - 3 * DAY);
      expect(mails).toHaveLength(2);

      await runAt(SATURDAY_TEN - 54 * HOUR);
      expect([mails.length, mails[2].subject]).toEqual([4, expect.stringContaining("Protection will stop soon")]);
      expect(pushed.mock.calls.map(([, alert]: unknown[]) => alert)).toMatchObject([
        { title: "Your free trial is ending", metadata: { type: "trial_ending" } }, { title: "Protection will stop soon", metadata: { type: "stop_announced" } },
      ]);
      await runAt(END + MIN);
      expect(await stateOf(id)).toBe("running");
      await runAt(SATURDAY_TEN);
      expect([await stateOf(id), mails.length, asked]).toEqual(["paused", 4, []]);
    });

    it("that ended long ago still gives every parent 48 hours, and says that it has ended", async () => {
      const id = await family();
      await trial(id, MONDAY - 30 * DAY);
      await run();
      expect(plain(0)).toContain("Your free trial has ended. Protection stops on 7 Jan 2027, 10:00 (Asia/Dubai).");
      expect(await pauseOf(id)).toMatchObject({ reminded: true, pausesAt: new Date(THURSDAY_TEN) });
      await runAt(THURSDAY_TEN);
      expect(await stateOf(id)).toBe("paused");
    });

    it("does not touch a family that subscribed on the first day, in the last days, or that has a grant", async () => {
      const [first, last, granted] = [await family(), await family(), await family()];
      for (const id of [first, last, granted]) await trial(id);
      now = new Date(END - 14 * DAY + HOUR);
      await subscribes(first);
      await bought(granted, "active", { source: "grant", autoRenews: false, storeRef: `g-${granted}`, expiresAt: new Date(END + 60 * DAY).toISOString() });
      await runAt(END - 2 * DAY);
      expect(mails).toHaveLength(1);
      await subscribes(last);
      expect(await pauseOf(last)).toMatchObject({ pausesAt: null, state: "running" });
      await runAt(SATURDAY_TEN);
      await runAt(SATURDAY_TEN + DAY);
      expect([await stateOf(first), await stateOf(last), await stateOf(granted), mails.length]).toEqual(["running", "running", "running", 1]);
    });

    it("starts protection again when the family subscribes after the pause, and a later end of that plan is a plan's end", async () => {
      const id = await family();
      await trial(id, MONDAY - DAY);
      await run();
      await runAt(THURSDAY_TEN);
      expect(await stateOf(id)).toBe("paused");
      now = new Date(THURSDAY_TEN + HOUR);
      await paid(id);
      expect(await stateOf(id)).toBe("running");
      now = new Date(THURSDAY_TEN + 30 * DAY);
      await revokeEntitlement({
        familyId: id, source: "google_play", productId: "family.monthly", expiresAt: new Date(now.getTime() - MIN).toISOString(), autoRenews: false,
        storeRef: `token-${id}`, effectiveAt: now.toISOString(), cause: "test", state: "expired",
      });
      mails = [];
      await run();
      expect(plain(0)).toContain("Your family plan has ended.");
    });

    // Mutants: pause without asking about it; take no answer for a no.
    it("asks the store about a payment that has not cleared before it pauses, and without an answer pauses nobody", async () => {
      const [cleared, silent, never] = [await family(), await family(), await family()];
      for (const id of [cleared, silent, never]) { await trial(id, MONDAY - DAY); await bought(id, "pending"); }
      await run();
      expect(mails).toHaveLength(3);
      const answers: Record<string, Partial<VerifiedPurchase> | Error> = {
        [`token-${cleared}`]: { state: "active", expiryTime: new Date(THURSDAY_TEN + 30 * DAY).toISOString() },
        [`token-${silent}`]: new PlayUnavailable("verify_status_503"), [`token-${never}`]: { state: "pending" },
      };
      const store: PlayClient = { ...play, verifySubscription: async (token) => { says = answers[token]; return play.verifySubscription(token); } };
      await runAt(THURSDAY_TEN, { stores: { google_play: store } });
      expect([await stateOf(cleared), await stateOf(silent), await stateOf(never)]).toEqual(["running", "running", "paused"]);
      expect(names()).toContain("service_pause.not_confirmed");
    });

    // Mutants: count the trials that are due, that are paused, or that subscribed after their pause.
    it("does not count in the stop for many families at once, and doesn't hide one either", async () => {
      const trials = [];
      for (let i = 0; i < 7; i++) { trials.push(await family()); await trial(trials[i], MONDAY - DAY); }
      await run();
      await runAt(THURSDAY_TEN);
      expect(await prisma.servicePause.count({ where: { state: "paused" } })).toBe(7);
      await prisma.familyPurchase.updateMany({ data: { createdAt: new Date(MONDAY - 14 * DAY) } });
      now = new Date(THURSDAY_TEN + HOUR);
      for (const id of trials.slice(0, 6)) await paid(id);
      await prisma.familyPurchase.updateMany({ where: { source: "google_play" }, data: { createdAt: now } });

      const payers = [];
      now = new Date(MONDAY + HOUR);
      for (let i = 0; i < 5; i++) payers.push(await heldFamily(["owner"], "Europe/Berlin"));
      await prisma.familyPurchase.updateMany({ where: { familyId: { in: payers } }, data: { createdAt: new Date(MONDAY - 30 * DAY) } });
      await run();
      const berlinTen = THURSDAY_TEN + 3 * HOUR;
      await runAt(berlinTen);
      for (const id of payers) expect(await stateOf(id)).toBe("paused");
      expect(names()).not.toContain("service_pause.stopped");

      now = new Date(MONDAY + 2 * HOUR);
      const sixth = await heldFamily(["owner"], "Europe/London");
      await prisma.familyPurchase.updateMany({ where: { familyId: sixth }, data: { createdAt: new Date(MONDAY - 30 * DAY) } });
      await run();
      await runAt(THURSDAY_TEN + 4 * HOUR);
      expect(await stateOf(sixth)).toBe("running");
      expect(events).toContainEqual(["service_pause.stopped", expect.objectContaining({ wouldPause: 6 })]);
    });

    it("rests on what ended last: the trial's own end, or the plan that replaced the trial", () => {
      // Mutants: date a trial by the day it began; let a trial that a purchase ended count as one that ran out.
      const row = (over: Record<string, unknown>) => ({
        source: "google_play" as const, status: "expired" as const, storeRefHash: "x", autoRenews: false, periodStartedAt: null, expiresAt: null, endedAt: null, lastVerifiedAt: now, ...over,
      });
      const free = (over: Record<string, unknown> = {}) => row({ source: "trial", status: "active", periodStartedAt: new Date(MONDAY - 15 * DAY), expiresAt: new Date(MONDAY - DAY), lastVerifiedAt: new Date(MONDAY - 15 * DAY), ...over });

      // A late notice about a purchase that was over before the trial was.
      const old = row({ endedAt: new Date(MONDAY - 3 * DAY) });
      expect(holdOf([old, free()], new Date(MONDAY))).toMatchObject({ row: { source: "trial" }, endsAt: new Date(MONDAY - DAY) });

      // Bought on day 5, refunded on day 6: the days the trial had left are gone.
      const refunded = row({ status: "refunded", endedAt: new Date(MONDAY - 2 * DAY) });
      const replacedOne = free({ status: "superseded", expiresAt: new Date(MONDAY + 8 * DAY), endedAt: new Date(MONDAY - 3 * DAY) });
      expect(holdOf([refunded, replacedOne], new Date(MONDAY))).toMatchObject({ row: { source: "google_play" }, endsAt: new Date(MONDAY - 2 * DAY) });
    });

    // Ahmed, 8164163369; Codex. Mutants: compare the start with today; accept a missing start; check only one of the two paths.
    describe("whose dates can't be true", () => {
      const at = (start: number | null, end: number) => ({
        source: "trial" as const, status: "active" as const, storeRefHash: "x", autoRenews: false, endedAt: null, lastVerifiedAt: now,
        periodStartedAt: start === null ? null : new Date(MONDAY + start * DAY), expiresAt: new Date(MONDAY + end * DAY),
      });
      const says = (start: number | null, end: number, day = 0) => {
        const when = new Date(MONDAY + day * DAY);
        return holdOf([at(start, end)], when) ? "over" : endingOf([at(start, end)], when) ? "ending" : null;
      };

      it.each([
        ["began 3 days ago and ended yesterday", -3, -1, 0], ["the same, looked at two months later", -3, -1, 60],
        ["has no start and ended yesterday", null, -1, 0], ["has no start and ends tomorrow", null, 1, 0],
        ["began 3 days ago and ends tomorrow", -3, 1, 0], ["is a minute too short", -15, -1 - 1 / 1440, 0],
      ])("nothing is said about one that %s", (_, start, end, day) => expect(says(start, end, day)).toBeNull());

      it.each([
        ["14 days, ended yesterday", -15, -1, "over"], ["14 days, ends tomorrow", -13, 1, "ending"], ["14 days, ends in 8 days", -6, 8, null],
        ["made longer, ends in 8 days", -22, 8, null], ["made longer, ends in 7 days", -23, 7, "ending"], ["made longer, ended yesterday", -31, -1, "over"],
      ])("a true one still counts: %s", (_, start, end, expected) => expect(says(start, end)).toBe(expected));

      it("nobody is warned or paused, one line calls a person, and a true one beside them goes on", async () => {
        const [short, noStart, soon, right] = [await family(), await family(), await family(), await family()];
        await trial(short, MONDAY - DAY, { periodStartedAt: new Date(MONDAY - 3 * DAY) });
        await trial(noStart, MONDAY - DAY, { periodStartedAt: null });
        await trial(soon, MONDAY + DAY, { periodStartedAt: new Date(MONDAY - 3 * DAY) });
        await trial(right, MONDAY - DAY);
        await run();
        expect([mails.length, await pauseOf(short), await pauseOf(noStart), await pauseOf(soon)]).toEqual([1, null, null, null]);
        expect(events.filter(([event]) => event === "service_pause.trial_not_plausible")).toEqual([
          ["service_pause.trial_not_plausible", { trials: 3, familyId: [short, noStart, soon].sort()[0] }],
        ]);
        await runAt(THURSDAY_TEN);
        await runAt(THURSDAY_TEN + 60 * DAY);
        expect([await stateOf(short), await stateOf(noStart), await stateOf(soon), await stateOf(right)]).toEqual(["running", "running", "running", "paused"]);
      });

      it("a start that is lost after the warning calls the pause off", async () => {
        const id = await family();
        await trial(id, MONDAY - DAY);
        await run();
        await prisma.familyPurchase.updateMany({ data: { periodStartedAt: null } });
        await runAt(THURSDAY_TEN);
        expect(await pauseOf(id)).toMatchObject({ state: "running", pausesAt: null });
      });
    });

    // Mutants: count by the row's own start; let subscribers explain the others; stop the job; ask for the alarm only when somebody is due.
    it("calls a person when more trials pause within a day than began that long ago, and stops nothing", async () => {
      const wrong = [];
      // The fault: rows written five days ago that say they began long before, on a day that would explain their end.
      for (let i = 0; i < 6; i++) { wrong.push(await family()); await trial(wrong[i], MONDAY + 2 * DAY, { createdAt: new Date(MONDAY - 5 * DAY) }); }
      // Began at the right time and subscribed, so it explains no pause.
      const buyer = await family();
      await trial(buyer, MONDAY + 2 * DAY);
      now = new Date(MONDAY);
      await subscribes(buyer);
      await run();
      expect(names()).not.toContain("service_pause.trials_unexplained");
      await runAt(THURSDAY_TEN);
      expect(await prisma.servicePause.count({ where: { state: "paused" } })).toBe(6);
      const alarm = ["service_pause.trials_unexplained", { paused: 6, began: 0 }];
      expect(events).toContainEqual(alarm);
      expect(names()).not.toContain("service_pause.stopped");
      events = [];
      await runAt(THURSDAY_TEN + 10 * MIN);
      expect(events).toEqual([alarm]);
      events = [];
      await runAt(THURSDAY_TEN + DAY + MIN);
      expect(events).toEqual([]);
    });

    it("is silent on a good day, however many trials end", async () => {
      // One pauses at 10:00 on the day its trial ends, one almost a day after its end.
      for (let i = 0; i < 12; i++) await trial(await family(), THURSDAY_TEN - (i % 2 ? HOUR : DAY - HOUR));
      await runAt(THURSDAY_TEN - 5 * DAY);
      await runAt(THURSDAY_TEN - 54 * HOUR);
      await runAt(THURSDAY_TEN);
      expect(await prisma.servicePause.count({ where: { state: "paused" } })).toBe(12);
      await runAt(THURSDAY_TEN + DAY - MIN);
      expect(names()).not.toContain("service_pause.trials_unexplained");
    });

    // Neon. Mutant: a payment that never cleared counts as a plan.
    it("a payment that never cleared doesn't make a trial's pause count for the stop", async () => {
      const ids = [];
      for (let i = 0; i < 6; i++) { ids.push(await family()); await trial(ids[i], MONDAY - DAY); await bought(ids[i], "pending"); }
      await prisma.familyPurchase.updateMany({ data: { createdAt: new Date(MONDAY - 14 * DAY) } });
      says = { state: "pending" };
      await run();
      await runAt(THURSDAY_TEN);
      expect(await prisma.servicePause.count({ where: { state: "paused" } })).toBe(6);
      const payer = await heldFamily(["owner"], "Europe/Berlin");
      await prisma.familyPurchase.updateMany({ where: { familyId: payer }, data: { createdAt: new Date(MONDAY - 30 * DAY) } });
      now = new Date(MONDAY + HOUR);
      await run();
      says = {};
      await runAt(THURSDAY_TEN + 3 * HOUR);
      expect(await stateOf(payer)).toBe("paused");
    });

    // Ahmed's question: paid, and the store's message never came. The Parent app reports the purchase when the owner opens it.
    it.each([["before the pause", THURSDAY_TEN - DAY, 1], ["after it", THURSDAY_TEN + HOUR, 2]])(
      "a family that paid on day 5 is warned, and the app's own report %s keeps or brings back protection", async (_, reported, runs) => {
        const id = await family();
        await trial(id, MONDAY - DAY);
        await run();
        expect(plain(0)).toContain("on the phone you subscribed with, open Family plan and tap Restore purchases.");
        if (runs === 2) await runAt(THURSDAY_TEN);
        expect([mails.length, await stateOf(id)]).toEqual([1, runs === 2 ? "paused" : "running"]);
        now = new Date(reported);
        await bought(id, "active", { expiresAt: new Date(MONDAY + 20 * DAY).toISOString(), effectiveAt: now.toISOString(), cause: "verify" });
        expect(await pauseOf(id)).toMatchObject({ state: "running", pausesAt: null });
        await runAt(THURSDAY_TEN + DAY);
        expect(await stateOf(id)).toBe("running");
      });

    it("the team can end that pause, and the same trial does not bring it back", async () => {
      const id = await family();
      await trial(id, MONDAY - DAY);
      await run();
      await runAt(THURSDAY_TEN);
      await servicePauseCommand(["--resume", id], now);
      expect(await stateOf(id)).toBe("running");
      await runAt(THURSDAY_TEN + DAY);
      expect(await pauseOf(id)).toMatchObject({ state: "running", pausesAt: null });
    });
  });

  describe("many families at once", () => {
    it("stops above 2% or 5 families, whichever is higher", () => {
      expect([0, 1, 250, 300, 1000].map(massPauseLimit)).toEqual([5, 5, 5, 6, 20]);
    });

    it("lets five pause and stops at the sixth, for warnings too, until a person releases it", async () => {
      const early = [];
      for (let i = 0; i < 5; i++) early.push(await heldFamily());
      await run();
      const late = await heldFamily(["owner"], "Europe/Berlin");
      await run();
      await runAt(THURSDAY_TEN);
      expect(await prisma.servicePause.count({ where: { state: "paused" } })).toBe(5);
      const berlinTen = THURSDAY_TEN + 3 * HOUR;
      await runAt(berlinTen);
      expect([await stateOf(late), events.at(-1)]).toEqual(["running", ["service_pause.stopped", expect.objectContaining({ wouldPause: 6, paying: 6 })]]);

      const mailsBefore = mails.length;
      await heldFamily();
      await runAt(berlinTen + 10 * MIN);
      expect([mails.length, names().at(-1)]).toEqual([mailsBefore, "service_pause.stopped"]);

      expect(await servicePauseCommand(["--release"], now)).toMatchObject({ released: true });
      await runAt(berlinTen + 20 * MIN);
      expect(await stateOf(late)).toBe("paused");
      expect(mails.length).toBe(mailsBefore + 1);
    });
  });

  it("the team can end a wrong pause, and the same hold does not bring it back", async () => {
    const id = await pausedFamily();
    expect(await servicePauseCommand(["--resume", id], now)).toMatchObject({ reason: "team", resumed: true });
    expect(await pauseOf(id)).toMatchObject({ state: "running", version: 2 });
    mails = [];
    await runAt(THURSDAY_TEN + DAY);
    await runAt(THURSDAY_TEN + 5 * DAY);
    expect([await stateOf(id), mails]).toEqual(["running", []]);
    await paid(id);
    expect((await pauseOf(id))?.excusedRef).toBeNull();
    await expect(servicePauseCommand(["--resume", "a b"])).rejects.toThrow("usage");
    expect(await servicePauseCommand(["--status"])).toMatchObject({ paused: [], announced: [] });
  });

  describe("after the database was restored", () => {
    const raise = (families: number) => servicePauseCommand(["--after-restore", "--apply", String(families)], now);

    // Mutants: change something in the dry run; accept any count.
    it("counts first, and changes nothing without the right count", async () => {
      const [withRow, without] = [await pausedFamily(), await family()];
      const before = await pauseOf(withRow);
      expect(await servicePauseCommand(["--after-restore"], now)).toEqual({ event: "service_pause.after_restore", dryRun: true, families: 2, rows: 1, missing: 1 });
      await expect(raise(3)).rejects.toThrow("nothing changed: 2 families, not 3");
      for (const wrong of [["--apply"], ["--apply", "2x"], ["--apply", "2", "3"], ["2"]]) {
        await expect(servicePauseCommand(["--after-restore", ...wrong], now)).rejects.toThrow("usage");
      }
      expect([await pauseOf(withRow), await pauseOf(without)]).toEqual([before, null]);
    });

    // Mutants: raise only the rows there are; set the number instead of adding to it; also change the state.
    it("raises a family with a row and one without, and only higher when it is started twice", async () => {
      const [paused, without] = [await pausedFamily(), await family()];
      const before = await pauseOf(paused);
      expect(await raise(2)).toMatchObject({ dryRun: false, families: 2, created: 1, raised: 2 });
      expect(await pauseOf(paused)).toEqual({ ...before, version: 1_000_001 });
      expect(await pauseOf(without)).toMatchObject({ state: "running", version: 1_000_000, pausesAt: null, lastPausedAt: null });
      expect(await raise(2)).toMatchObject({ created: 0, raised: 2 });
      expect([(await pauseOf(paused))?.version, (await pauseOf(without))?.version]).toEqual([2_000_001, 2_000_000]);
    });

    it.each([["a row from the backup", 4], ["no row in the backup", null]])("a new pause reaches a device that had heard a higher number, with %s", async (_name, restored) => {
      const heard = 6;
      const id = await heldFamily();
      if (restored !== null) await prisma.servicePause.create({ data: { familyId: id, version: restored, since: now } });
      await raise(1);
      await runAt(MONDAY);
      await runAt(THURSDAY_TEN);
      const pause = await pauseOf(id);
      expect(pause?.state).toBe("paused");
      // The devices' rule: "paused" counts only above every "running" they heard.
      expect(pause!.version).toBeGreaterThan(heard);
    });
  });

  it("switched off, it warns and pauses nobody, and ends every pause there is", async () => {
    const id = await pausedFamily();
    const other = await heldFamily();
    mails = [];
    await run({ enabled: false });
    expect([await stateOf(id), await stateOf(other), mails]).toEqual(["running", "running", []]);
    const spy = vi.spyOn(globalThis, "setInterval");
    startServicePauseScheduler({ JOBS_ENABLED: "0", PLAN_PAUSE_ENABLED: "true" });
    expect(spy).not.toHaveBeenCalled();
    spy.mockRestore();
    stopServicePauseScheduler();
  });

  it("only one server works at a time, and a server that died does not block the next for long", async () => {
    await heldFamily();
    await Promise.all([run(), run()]);
    expect(mails).toHaveLength(1);
    await prisma.pauseControl.update({ where: { id: 1 }, data: { leaseUntil: new Date(MONDAY + 30 * MIN) } });
    await heldFamily();
    await runAt(MONDAY + 20 * MIN);
    expect(mails).toHaveLength(1);
    await runAt(MONDAY + 30 * MIN);
    expect(mails).toHaveLength(2);
  });
});
