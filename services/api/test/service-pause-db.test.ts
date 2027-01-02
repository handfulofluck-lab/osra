import { execFile } from "node:child_process";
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

  it("calls an announced pause off when the payment works or the plan ends before it", async () => {
    const [payer, leaver] = [await heldFamily(), await heldFamily()];
    await run();
    now = new Date(MONDAY + DAY);
    await paid(payer);
    await revokeEntitlement({
      familyId: leaver, source: "google_play", productId: "family.monthly", expiresAt: new Date(MONDAY - DAY).toISOString(), autoRenews: false,
      storeRef: `token-${leaver}`, effectiveAt: now.toISOString(), cause: "test", state: "expired",
    });
    expect(await pauseOf(payer)).toMatchObject({ pausesAt: null, version: 0 });
    await runAt(THURSDAY_TEN);
    expect([await stateOf(payer), await stateOf(leaver), asked]).toEqual(["running", "running", []]);
    expect((await pauseOf(leaver))?.pausesAt).toBeNull();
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

    it("when the store says at the moment itself that the plan has ended: that is not a failed payment", async () => {
      const id = await heldFamily();
      await run();
      says = { state: "expired" };
      await runAt(THURSDAY_TEN);
      expect([asked.length, await stateOf(id)]).toEqual([1, "running"]);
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
    const said = mails[0].text.replace(/[\u2066-\u2069]/g, "").match(/SOS still works on .+? when it's online\./g);
    expect([...new Set(said)].sort()).toEqual(["SOS still works on The android when it's online.", "SOS still works on The windows when it's online."]);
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
