import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #2299: a permission turned off on the phone gives one notification, whichever of the two alerts comes first. On a real
 * Postgres, because the Device row lock decides. Runs on the loopback, trust-only osra_test_* database CI provides (OSRA_TEST_DATABASE_URL), in
 * its own schema so it never touches the tables other database tests rebuild. Synthetic rows only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "one_act_2299";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("These tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

type Sent = { id: string; title: string };
/** `accepted` answers for the push service: how many of the family's two phones took the push. */
const sent = vi.hoisted(() => ({
  pushes: [] as { id: string; title: string }[],
  published: [] as string[],
  accepted: async (_alert: { id: string; title: string }): Promise<number> => 2,
}));
vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const raw = process.env.OSRA_TEST_DATABASE_URL;
  let url = "postgresql://postgres@127.0.0.1:5432/osra_test_unused";
  if (raw) {
    const u = new URL(raw);
    u.searchParams.set("schema", "one_act_2299");
    url = u.toString();
  }
  return { prisma: new PrismaClient({ datasources: { db: { url } } }) };
});
// ADR-0098: the notice asks Redis whether a parent is changing the battery setting. Nobody is, in these rows.
vi.mock("../src/redis.js", () => ({
  getRedis: () => ({ get: async () => null, set: async () => "OK", del: async () => 0 }),
}));
vi.mock("../src/realtime/gateway.js", () => ({
  publishFamilyEvent: vi.fn(async (_family: string, event: { payload: { id: string } }) => { sent.published.push(event.payload.id); }),
}));
vi.mock("../src/lib/push/notify.js", () => ({
  notifyParentsOfAlert: vi.fn(async (_family: string, alert: Sent) => {
    sent.pushes.push(alert);
    return { recipients: 2, delivered: await sent.accepted(alert), pruned: 0, skipped: null };
  }),
}));

const { prisma } = await import("../src/db.js");
const { incompleteDedupeKey } = await import("../src/lib/deviceSetup.js");
const { markOpenAccessibilityOffAlertsRestored } = await import("../src/lib/accessibilityRecovery.js");
const { ACT_AFTER_NOTICE_MS, alertMissingPermissionsFromReport, raisePermissionAct } =
  await import("../src/lib/deviceSetupTransitions.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";

const GRANTS = [
  "accessibility", "usage_access", "overlay", "device_admin", "web_filter", "location", "private_dns", "notification_listener",
  "notifications",
] as const;
type Grant = (typeof GRANTS)[number];
const TYPE: Partial<Record<Grant, string>> = {
  accessibility: "accessibility_off", overlay: "overlay_revoked", web_filter: "content_filter_disconnected",
  notifications: "notifications_off",
};
const caps = (missing: readonly Grant[]) => ({
  client: { app: "child-android", version: "0.2.0", build: 42, flavour: "full" },
  grants: Object.fromEntries(GRANTS.map((grant) => [grant, missing.includes(grant) ? "missing" : "granted"])),
  features: {},
});

/** One paired phone. `report` is what a stored telemetry report does, `act` is the phone's alert about one permission. */
async function phone({ setupDone = true } = {}) {
  const family = await prisma.family.create({ data: { name: "One Act Test", region: "EU" } });
  const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
  const pairedAt = new Date(Date.now() - 24 * 60 * 60_000);
  const device = await prisma.device.create({
    data: {
      childId: child.id, platform: "android", model: "Test Phone", osVersion: "14", pairedAt,
      setupCompletedAt: setupDone ? new Date(pairedAt.getTime() + 60_000) : null, capabilities: caps([]),
    },
  });
  let keys = 0;
  const act = (grant: Grant, options: { key?: string; now?: Date; metadata?: Record<string, unknown>; pairedAt?: Date } = {}) =>
    raisePermissionAct({ id: device.id, pairedAt: options.pairedAt ?? pairedAt }, grant, {
      childId: child.id, familyId: family.id, deviceId: device.id, severity: "critical", category: "tamper",
      title: `${grant} off`, body: "Turned off on this device.",
      metadata: { type: TYPE[grant], ...options.metadata },
      dedupeKey: options.key ?? `${device.id}|${grant}|${++keys}`, childName: child.displayName,
    }, options.now);
  const report = async (missing: readonly Grant[], now = new Date()) => {
    await prisma.device.update({ where: { id: device.id }, data: { capabilities: caps(missing), capabilitiesReportedAt: now } });
    const row = await prisma.device.findUniqueOrThrow({ where: { id: device.id } });
    await alertMissingPermissionsFromReport(
      { ...row, child: { familyId: family.id, displayName: child.displayName } }, caps(missing), now);
  };
  const notice = () => prisma.alert.findFirst({ where: { deviceId: device.id, dedupeKey: incompleteDedupeKey(device.id) } });
  return { device, family, act, report, notice };
}
const NOTICE = "A permission is missing";
const rang = () => sent.pushes.map((alert) => alert.title);

describeDatabase("#2299: one act, one notification", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const throughCmd = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      throughCmd ? process.env.ComSpec ?? "cmd.exe" : pnpm,
      throughCmd ? ["/d", "/s", "/c", pnpm, ...args] : args,
      { cwd: apiRoot, env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);

  beforeEach(() => {
    sent.pushes.length = 0;
    sent.published.length = 0;
    sent.accepted = async () => 2;
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  // Mutant: the notice doesn't look at the acts.
  it("the act first: it rings, and reports of the same permission stay quiet", async () => {
    const { act, report, notice } = await phone();
    await act("accessibility");
    await report(["accessibility"]);
    await report(["accessibility"]);
    expect(rang()).toEqual(["accessibility off"]);
    expect(await notice()).toBeNull();
  });

  // Mutants: the act always rings; the silent act is not published to an open list.
  it("the report first: the notice rings, and the act is in the list, unread, without a push", async () => {
    const { act, report } = await phone();
    await report(["accessibility"]);
    const { alert, deduplicated } = await act("accessibility");
    await report(["accessibility"]);
    expect(rang()).toEqual([NOTICE]);
    expect(deduplicated).toBe(false);
    expect(await prisma.alert.findUniqueOrThrow({ where: { id: alert.id } }))
      .toMatchObject({ title: "accessibility off", severity: "critical", acknowledged: false, heldDuringSetup: false });
    // Mutant: without sequence 0 the Parent app shows this row with the next push for any other alert.
    expect(alert.metadata).toMatchObject({ pushDeliverySeq: 0 });
    expect(sent.published).toContain(alert.id);
  });

  // Mutant: leave `notifications` out of `requiredGrantsFor`: the notice never names it, and the second half fails.
  it("the notifications of OSRA Kids turned off: one push, whichever of the two is first", async () => {
    const first = await phone();
    await first.act("notifications");
    await first.report(["notifications"]);
    expect(rang()).toEqual(["notifications off"]);

    sent.pushes.length = 0;
    const second = await phone();
    await second.report(["notifications"]);
    await second.act("notifications");
    expect(rang()).toEqual([NOTICE]);
  });

  it("no act ever arrives: the notice alone rings, once", async () => {
    const { report } = await phone();
    await report(["usage_access"]);
    await report(["usage_access"]);
    expect(rang()).toEqual([NOTICE]);
  });

  // Mutant: a notice silences every later act of its permission.
  it("a second act after the notice rings", async () => {
    const { act, report } = await phone();
    await report(["accessibility"]);
    await act("accessibility");
    await act("accessibility");
    expect(rang()).toEqual([NOTICE, "accessibility off"]);
  });

  // Mutant: an act stays open after the permission was given back.
  it.each(["act first", "report first"])("given back and off again rings again (%s)", async (order) => {
    const { act, report } = await phone();
    const off = async (first: boolean) => {
      if (first) await act("overlay");
      await report(["overlay"]);
      if (!first) await act("overlay");
    };
    await off(order === "act first");
    expect(rang()).toHaveLength(1);
    await report([]);
    await off(true);
    expect(rang().slice(1)).toEqual(["overlay off"]);
    await report([]);
    await off(false);
    expect(rang().slice(2)).toEqual([NOTICE]);
  });

  it("given back, then missing without any act: the notice rings", async () => {
    const { act, report } = await phone();
    await act("overlay");
    await report(["overlay"]);
    await report([]);
    await report(["overlay"]);
    expect(rang()).toEqual(["overlay off", NOTICE]);
  });

  // Mutant: closing the acts only when nothing at all is missing.
  it("one of two given back, then missing again without an act: the notice rings", async () => {
    const { act, report } = await phone();
    await act("overlay");
    await act("web_filter");
    await report(["overlay", "web_filter"]);
    await report(["web_filter"]);
    await report(["overlay", "web_filter"]);
    expect(rang()).toEqual(["overlay off", "web_filter off", NOTICE]);
  });

  // Mutants: any act silences the notice; the notice leaves out what the act has told.
  it("another permission still rings, and the notice names both", async () => {
    const { act, report, notice } = await phone();
    await act("accessibility");
    await report(["accessibility", "usage_access"]);
    expect(rang()).toEqual(["accessibility off", NOTICE]);
    expect((await notice())!.metadata).toMatchObject({ missing: ["accessibility", "usage_access"] });
    await report(["accessibility", "usage_access"]);
    expect(rang()).toHaveLength(2);
  });

  // Mutants: the notice waits for one act only; a second notice forgets the act the first one still waits for.
  it("a notice that named several permissions covers one act of each", async () => {
    const { act, report } = await phone();
    await report(["accessibility", "overlay"]);
    await act("accessibility");
    await report(["accessibility", "overlay", "web_filter"]);
    await act("overlay");
    await act("web_filter");
    expect(rang()).toEqual([NOTICE, NOTICE]);
    await act("accessibility");
    expect(rang()).toEqual([NOTICE, NOTICE, "accessibility off"]);
  });

  // Mutant: an act that already rang is awaited by a later notice, which swallows the next act.
  it("a notice about another permission doesn't silence the next act of the first", async () => {
    const { act, report } = await phone();
    await act("accessibility");
    await report(["accessibility", "usage_access"]);
    await act("accessibility");
    expect(rang()).toEqual(["accessibility off", NOTICE, "accessibility off"]);
  });

  // Mutants: the notice still waits for an act after the permission was given back; a later notice takes that over.
  it("a notice whose permission was given back silences no act any more", async () => {
    const { act, report } = await phone();
    await report(["accessibility"]);
    await report([]);
    await act("accessibility");
    expect(rang()).toEqual([NOTICE, "accessibility off"]);
    await report(["accessibility", "usage_access"]);
    await act("accessibility");
    expect(rang()).toEqual([NOTICE, "accessibility off", NOTICE, "accessibility off"]);
  });

  // Mutant: no end to the time in which an act belongs to the notice.
  it("an act that comes 30 minutes after the notice, or later, rings", async () => {
    const start = new Date();
    for (const [ms, expected] of [[ACT_AFTER_NOTICE_MS - 1, 1], [ACT_AFTER_NOTICE_MS, 2]] as const) {
      sent.pushes.length = 0;
      const { act, report } = await phone();
      await report(["overlay"], start);
      await act("overlay", { now: new Date(start.getTime() + ms) });
      expect(rang()).toHaveLength(expected);
    }
  });

  // Mutant: this act is silenced like the others, and a family with notifications off hears nothing.
  it("an act that rings even with notifications off is never silent", async () => {
    const { act, report } = await phone();
    await report(["accessibility"]);
    const { alert } = await act("accessibility", { metadata: { accessibilityState: "enabled_but_not_bound" } });
    expect(rang()).toEqual([NOTICE, "accessibility off"]);
    expect(alert.metadata).not.toHaveProperty("pushDeliverySeq");
  });

  // Codex, private review. Mutants: an act that must ring leaves the notice waiting, and the next one is silent; a retry
  // of the same act uses the notice up.
  it("the first act uses the notice up, also when it must ring; a retry doesn't", async () => {
    const { act, report } = await phone();
    const bypass = { accessibilityState: "enabled_but_not_bound" };
    await report(["accessibility"]);
    await act("accessibility", { metadata: bypass });
    await act("accessibility");
    expect(rang()).toEqual([NOTICE, "accessibility off", "accessibility off"]);

    sent.pushes.length = 0;
    const other = await phone();
    await other.act("accessibility", { key: "bypass-1", metadata: bypass });
    await other.report([]);
    await other.report(["accessibility"]);
    await other.act("accessibility", { key: "bypass-1", metadata: bypass });
    await other.act("accessibility");
    expect(rang()).toEqual(["accessibility off", NOTICE]);
  });

  describe("told means that a push was accepted (Ahmed, 8074932760)", () => {
    // Mutant: the mark counts as soon as the act is stored.
    it("the act reached no phone: the notice rings, once", async () => {
      const { act, report } = await phone();
      sent.accepted = async () => 0;
      await act("accessibility");
      sent.accepted = async () => 2;
      await report(["accessibility"]);
      await report(["accessibility"]);
      expect(rang()).toEqual(["accessibility off", NOTICE]);
      // Mutant: the notice waits for an act that has already come, and swallows a new one.
      await act("accessibility");
      expect(rang()).toEqual(["accessibility off", NOTICE, "accessibility off"]);
    });

    // Mutant: the notice silences the act as soon as it is stored.
    it("the notice reached no phone: the act rings, and then the reports stay quiet", async () => {
      const { act, report } = await phone();
      sent.accepted = async () => 0;
      await report(["accessibility"]);
      sent.accepted = async () => 2;
      await act("accessibility");
      await report(["accessibility"]);
      expect(rang()).toEqual([NOTICE, "accessibility off"]);
    });

    // Mutant: every phone must have been reached.
    it.each(["act first", "notice first"])("one of two phones reached: quiet (%s)", async (order) => {
      const { act, report } = await phone();
      sent.accepted = async () => 1;
      const both = [() => act("accessibility"), () => report(["accessibility"])];
      for (const run of order === "act first" ? both : both.reverse()) await run();
      expect(rang()).toHaveLength(1);
    });

    // A server that stops leaves the row and nothing else. Mutant: a result is assumed.
    it.each(["act", "notice"])("the server stops between storing and sending the %s: the next one rings", async (first) => {
      const { act, report } = await phone();
      const both = [() => act("accessibility"), () => report(["accessibility"])];
      const [one, other] = first === "act" ? both : both.reverse();
      sent.accepted = async () => { throw new Error("stopped"); };
      await one!().catch(() => undefined);
      sent.accepted = async () => 2;
      await other!();
      expect(rang()).toHaveLength(2);
    });

    // Mutant: the lock is held while the push is sent. Then the report inside waits until the transaction times out.
    it("a report between storing and sending of the act rings; after that all is quiet", async () => {
      const { act, report } = await phone();
      sent.accepted = async (alert) => {
        if (alert.title !== NOTICE) await report(["accessibility"]);
        return 2;
      };
      await act("accessibility");
      await report(["accessibility"]);
      expect(rang()).toEqual(["accessibility off", NOTICE]);
      await act("accessibility");
      expect(rang()).toEqual(["accessibility off", NOTICE, "accessibility off"]);
    });

    it("an act between storing and sending of the notice rings and uses the notice up", async () => {
      const { act, report } = await phone();
      sent.accepted = async (alert) => {
        if (alert.title === NOTICE) await act("accessibility");
        return 2;
      };
      await report(["accessibility"]);
      await act("accessibility");
      expect(rang()).toEqual([NOTICE, "accessibility off", "accessibility off"]);
    });

    // Mutant: a result counts for whatever the row says by then.
    it("a result that comes late doesn't count for a later notice", async () => {
      const { act, report } = await phone();
      let late = true;
      sent.accepted = async () => {
        if (!late) return 0;
        late = false;
        await report([]);
        await report(["accessibility"]); // a new notice, which reaches nobody
        return 2;
      };
      await report(["accessibility"]);
      await act("accessibility");
      expect(rang()).toEqual([NOTICE, NOTICE, "accessibility off"]);
    });

    // Mutant: a result marks every permission the notice still waits for, not only those of its own sending.
    it("a later notice that arrives doesn't make up for the earlier one", async () => {
      const { act, report } = await phone();
      sent.accepted = async () => 0;
      await report(["accessibility"]);
      sent.accepted = async () => 2;
      await report(["accessibility", "overlay"]);
      await act("overlay");
      expect(rang()).toEqual([NOTICE, NOTICE]);
      await act("accessibility");
      expect(rang()).toEqual([NOTICE, NOTICE, "accessibility off"]);
    });

    // Mutant: the mark is written onto an act that was closed in the meantime.
    it("a result that comes after the permission was given back opens nothing", async () => {
      const { act, report } = await phone();
      sent.accepted = async (alert) => {
        if (alert.title !== NOTICE) await report([]);
        return 2;
      };
      const { alert } = await act("accessibility");
      expect((await prisma.alert.findUniqueOrThrow({ where: { id: alert.id } })).metadata).not.toHaveProperty("openGrantRang");
      await report(["accessibility"]);
      expect(rang()).toEqual(["accessibility off", NOTICE]);
    });

    // Mutant: the result is written from the row as it was sent. The report's change would be lost.
    it("the result waits for a report that holds the device lock, and keeps what the report wrote", async () => {
      const { act, report, notice, device } = await phone();
      let holder: Promise<unknown> = Promise.resolve();
      sent.accepted = async () => {
        let locked!: () => void;
        const isLocked = new Promise<void>((resolve) => { locked = resolve; });
        holder = prisma.$transaction(async (tx) => {
          await tx.$queryRaw`SELECT "id" FROM "Device" WHERE "id" = ${device.id} FOR NO KEY UPDATE`;
          locked();
          const row = await tx.alert.findFirstOrThrow({ where: { deviceId: device.id } });
          await new Promise((resolve) => setTimeout(resolve, 300));
          await tx.alert.update({ where: { id: row.id }, data: { metadata: { ...(row.metadata as object), written: true } } });
        });
        await isLocked;
        return 2;
      };
      await report(["accessibility"]);
      await holder;
      expect((await notice())!.metadata).toMatchObject({ written: true, awaitingAct: { accessibility: { rang: true } } });
      await act("accessibility");
      expect(rang()).toEqual([NOTICE]);
    });

    it("a result that can't be written is no error, and the next one rings", async () => {
      const { act, report } = await phone();
      vi.spyOn(console, "warn").mockImplementation(() => undefined);
      vi.spyOn(prisma, "$executeRaw").mockRejectedValueOnce(new Error("no database"));
      expect((await act("overlay")).deduplicated).toBe(false);
      await report(["overlay"]);
      expect(rang()).toEqual(["overlay off", NOTICE]);
      sent.accepted = async () => {
        vi.spyOn(prisma, "$transaction").mockRejectedValueOnce(new Error("no database"));
        return 2;
      };
      await report(["overlay", "web_filter"]);
      sent.accepted = async () => 2;
      await act("web_filter");
      expect(rang()).toEqual(["overlay off", NOTICE, NOTICE, "web_filter off"]);
    });
  });

  // Mutant: the acts of a child's other phone count.
  it("another phone's act silences nothing", async () => {
    const one = await phone();
    const other = await phone();
    await one.act("accessibility");
    await other.report(["accessibility"]);
    expect(rang()).toEqual(["accessibility off", NOTICE]);
  });

  // Mutants: an act from before the setup was finished, a held one, or one of an earlier pairing counts.
  it("an act from before the setup was finished, a hidden one and one from an earlier pairing silence nothing", async () => {
    const early = await phone({ setupDone: false });
    await early.act("accessibility");
    await prisma.device.update({ where: { id: early.device.id }, data: { setupCompletedAt: new Date() } });
    await early.report(["accessibility"]);
    expect(rang()).toEqual(["accessibility off", NOTICE]);

    for (const data of [{ heldDuringSetup: true }, { createdAt: new Date(Date.now() - 48 * 60 * 60_000) }]) {
      sent.pushes.length = 0;
      const { act, report } = await phone();
      const { alert } = await act("accessibility");
      await prisma.alert.update({ where: { id: alert.id }, data });
      await report(["accessibility"]);
      expect(rang()).toEqual(["accessibility off", NOTICE]);
    }
  });

  // Mutant: the notice is told about the act before the act is stored.
  it("an act that could not be stored silences nothing", async () => {
    const { act, report, device } = await phone();
    await prisma.$executeRawUnsafe(`ALTER TABLE "Alert" ADD CONSTRAINT no_acts CHECK ("title" <> 'overlay off') NOT VALID`);
    try {
      await expect(act("overlay")).rejects.toThrow();
    } finally {
      await prisma.$executeRawUnsafe(`ALTER TABLE "Alert" DROP CONSTRAINT no_acts`);
    }
    expect(await prisma.alert.count({ where: { deviceId: device.id } })).toBe(0);
    await report(["overlay"]);
    expect(rang()).toEqual([NOTICE]);
  });

  // Mutant: an alert is lost when the lock is refused.
  it("without the lock the act still goes out", async () => {
    const { act } = await phone();
    vi.spyOn(console, "warn").mockImplementation(() => undefined);
    vi.spyOn(prisma, "$transaction").mockRejectedValueOnce(new Error("no lock"));
    await act("overlay");
    // The device is in another pairing than the request read.
    await act("overlay", { pairedAt: new Date(0) });
    expect(rang()).toEqual(["overlay off", "overlay off"]);
  });

  // Mutant: a repeated request counts as a second act, or uses up what the notice waits for.
  it("the same act sent twice is one alert, one after the other and at the same moment", async () => {
    const { act, report, device } = await phone();
    await Promise.all([1, 2, 3].map(() => act("overlay", { key: "same" })));
    expect((await act("overlay", { key: "same" })).deduplicated).toBe(true);
    expect(rang()).toEqual(["overlay off"]);
    expect(await prisma.alert.count({ where: { deviceId: device.id } })).toBe(1);
    await report([]);
    await report(["overlay"]);
    await act("overlay", { key: "same" });
    await act("overlay");
    expect(rang()).toEqual(["overlay off", NOTICE]);
  });

  // Mutant: the act is stored outside the lock.
  it("the act waits for the device lock, as the notice does", async () => {
    const { act, device } = await phone();
    let release!: () => void;
    const held = new Promise<void>((resolve) => { release = resolve; });
    let locked!: () => void;
    const isLocked = new Promise<void>((resolve) => { locked = resolve; });
    const holder = prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT "id" FROM "Device" WHERE "id" = ${device.id} FOR NO KEY UPDATE`;
      locked();
      await held;
    });
    await isLocked;
    const waiting = act("overlay");
    await new Promise((resolve) => setTimeout(resolve, 300));
    const before = await prisma.alert.count({ where: { deviceId: device.id } });
    release();
    await holder;
    await waiting;
    expect(before).toBe(0);
    expect(rang()).toEqual(["overlay off"]);
  });

  // A report that falls between storing and sending of the act rings as well: one too many is better than none.
  it("the act and two reports at the same moment: one or two notifications, and quiet from then on", async () => {
    for (let round = 0; round < 12; round++) {
      sent.pushes.length = 0;
      const { act, report } = await phone();
      const both = [() => act("accessibility"), () => report(["accessibility"]), () => report(["accessibility"])];
      await Promise.all((round % 2 ? both : both.reverse()).map((run) => run()));
      expect([1, 2]).toContain(rang().length);
      const before = rang().length;
      await report(["accessibility"]);
      expect(rang()).toHaveLength(before);
    }
  });

  // The "back on" stamp (#1706) replaces the metadata from an earlier read. Mutants: it is not read as given back; taking
  // `openGrant` out rewrites the whole metadata.
  it("the 'back on' stamp closes an act and survives the closing", async () => {
    const { act, report, device, family } = await phone();
    const { alert } = await act("accessibility");
    const metadata = async () => (await prisma.alert.findUniqueOrThrow({ where: { id: alert.id } })).metadata;
    await report([]);
    expect(await metadata()).toMatchObject({ type: "accessibility_off" });
    expect(await metadata()).not.toHaveProperty("openGrant");

    const second = await act("accessibility");
    await markOpenAccessibilityOffAlertsRestored({ deviceId: device.id, familyId: family.id, source: "accessibility_restored" });
    expect((await prisma.alert.findUniqueOrThrow({ where: { id: second.alert.id } })).metadata)
      .toMatchObject({ openGrant: "accessibility", restoredBy: "accessibility_restored" });
    await report(["accessibility"]);
    expect(rang()).toEqual(["accessibility off", "accessibility off", NOTICE]);
  });
});
