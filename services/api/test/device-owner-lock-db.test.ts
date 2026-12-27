import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import type { PushProvider } from "../src/lib/push/types.js";

/**
 * Writers that change a Device and store an alert for it, against the deletion of the child, on a real Postgres.
 * Every one of them locks Family, Child, Device in that order, so the two take turns. Runs on the loopback,
 * trust-only osra_test_* database CI provides (OSRA_TEST_DATABASE_URL), in its own schema. Synthetic rows only.
 *
 * The order of events is set with a third transaction that holds one row both sides need, never with a hook in
 * the product. Mutants: take the Device before the Child in `lockDeviceWithOwner`, or drop the call from
 * `notifyDeviceWake` or `runDeviceSilenceCheck`, and the matching rows below fail with Postgres 40P01.
 * Take the child out of `resolveTimeRequest` and the two grant rows do the same.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "device_owner_lock";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The device owner lock tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  let url = "postgresql://postgres@127.0.0.1:5432/osra_test_unused";
  if (process.env.OSRA_TEST_DATABASE_URL) {
    const u = new URL(process.env.OSRA_TEST_DATABASE_URL);
    u.searchParams.set("schema", "device_owner_lock");
    u.searchParams.set("connection_limit", "8");
    url = u.toString();
  }
  return { prisma: new PrismaClient({ datasources: { db: { url } } }) };
});
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

const { prisma } = await import("../src/db.js");
const { incompleteDedupeKey } = await import("../src/lib/deviceSetup.js");
const { storeAlertOnce } = await import("../src/lib/alerts.js");
const { evaluateDeviceSetupIncomplete, raisePhoneSetupNotice, withSetupLock } = await import("../src/lib/deviceSetupTransitions.js");
const { lockDeviceWithOwner } = await import("../src/lib/deviceOwnerLock.js");
const { notifyDeviceWake, setPushProviders } = await import("../src/lib/push/notify.js");
const { runDeviceSilenceCheck } = await import("../src/jobs/deviceSilence.js");
const { resolveTimeRequest } = await import("../src/lib/timeRequests.js");
const { eraseChildData } = await import("../src/lib/usageModel.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
const MINUTE = 60_000;
const HOLD_TX = { maxWait: 5_000, timeout: 20_000 };

const deadToken = vi.fn(async () => ({ ok: false, invalidToken: true, reason: "UNREGISTERED" }));
const provider = { platform: "android", send: deadToken } as unknown as PushProvider;

const GRANTS = {
  accessibility: "granted", usage_access: "granted", overlay: "granted", device_admin: "granted",
  web_filter: "granted", location: "granted", private_dns: "granted", battery: "granted", notification_listener: "missing",
} as const;

async function pairedPhone(over: { setupCompletedAt?: Date | null; lastSeen?: Date; pushToken?: string | null } = {}) {
  const family = await prisma.family.create({ data: { name: "Owner Lock Test", region: "EU" } });
  const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
  const pairedAt = new Date(Date.now() - 60 * MINUTE);
  const device = await prisma.device.create({
    data: {
      childId: child.id, platform: "android", model: "Test Phone", osVersion: "14", status: "online", pairedAt,
      setupCompletedAt: over.setupCompletedAt ?? null,
      lastSeen: over.lastSeen ?? new Date(),
      pushToken: over.pushToken ?? null,
      capabilities: { client: { app: "child-android", version: "0.2.0", build: 42, flavour: "full" }, grants: GRANTS, features: {} },
    },
  });
  const ping = await prisma.locationPing.create({ data: { childId: child.id, deviceId: device.id, lat: 0, lng: 0, accuracyM: 10 } });
  const event = await prisma.activityEvent.create({
    data: { childId: child.id, deviceId: device.id, ts: new Date(), type: "app_usage", payload: {} },
  });
  const notice = {
    childId: child.id, familyId: family.id, deviceId: device.id, severity: "warning" as const, category: "tamper",
    title: "Setup is not finished yet", body: "Some required permissions are still missing on this device.",
    metadata: { type: "setup_incomplete_permissions", missingGrants: "notification_listener" },
    dedupeKey: incompleteDedupeKey(device.id), childName: child.displayName,
  };
  return { family, child, device, ping, event, notice, pairedAt };
}
type Phone = Awaited<ReturnType<typeof pairedPhone>>;

/** A parent whose consent is active, so protection counts as running and the parent may decide. */
async function withParent(phone: Phone) {
  const parent = await prisma.parent.create({
    data: { familyId: phone.family.id, email: `${phone.family.id}@example.test`, displayName: "Test Parent", passwordHash: "x" },
  });
  await prisma.consentRecord.create({
    data: { childId: phone.child.id, parentId: parent.id, method: "account_owner_attestation", jurisdiction: "EU", grantedAt: phone.pairedAt },
  });
  return parent;
}

const silentPhone = async () => {
  const phone = await pairedPhone({ setupCompletedAt: new Date(Date.now() - 55 * MINUTE), lastSeen: new Date(Date.now() - 45 * MINUTE) });
  await withParent(phone);
  return phone;
};

/** Connections of this schema that wait for a lock right now. Other test files share the database, not the schema. */
async function waitingCount(): Promise<number> {
  const [row] = await prisma.$queryRaw<{ n: number }[]>`
    SELECT count(DISTINCT w.pid)::int AS n FROM pg_locks w
    WHERE NOT w.granted AND EXISTS (
      SELECT 1 FROM pg_locks r JOIN pg_class c ON c.oid = r.relation JOIN pg_namespace s ON s.oid = c.relnamespace
      WHERE r.pid = w.pid AND s.nspname = ${SCHEMA})`;
  return row?.n ?? 0;
}
const untilWaiting = (n: number) =>
  vi.waitFor(async () => expect(await waitingCount()).toBe(n), { timeout: 5_000, interval: 20 });

/** Hold a row until `release`. */
async function hold(table: "Device" | "ActivityEvent" | "LocationPing" | "Alert", id: string) {
  let release!: () => void;
  const released = new Promise<void>((resolve) => { release = resolve; });
  let held!: () => void;
  const holding = new Promise<void>((resolve) => { held = resolve; });
  const done = prisma.$transaction(async (tx) => {
    await tx.$queryRawUnsafe(`SELECT "id" FROM "${table}" WHERE "id" = $1 FOR NO KEY UPDATE`, id);
    held();
    await released;
  }, HOLD_TX);
  await Promise.race([holding, done]);
  return async () => { release(); await done; };
}

const erase = (phone: Phone) => eraseChildData(phone.child.id, 60);

async function expectErased(phone: Phone) {
  expect(await prisma.child.count({ where: { id: phone.child.id } })).toBe(0);
  expect(await prisma.device.count({ where: { id: phone.device.id } })).toBe(0);
  expect(await prisma.alert.count({ where: { OR: [{ childId: phone.child.id }, { deviceId: phone.device.id }, { familyId: phone.family.id }] } })).toBe(0);
}

/** One writer under test. `wrote` and `skipped` are what it answers when it came first and when the child was gone. */
interface Writer {
  name: string;
  setup: () => Promise<Phone>;
  run: (phone: Phone) => Promise<unknown>;
  wrote: (phone: Phone) => unknown;
  skipped: unknown;
}

const setupTarget = (p: Phone) => ({ ...p.device, child: { familyId: p.family.id, displayName: p.child.displayName } });

const WRITERS: Writer[] = [
  {
    name: "the server's setup reminder",
    setup: () => pairedPhone(),
    run: (p) => evaluateDeviceSetupIncomplete(setupTarget(p), new Date()),
    wrote: () => ({ due: true, deduplicated: false }),
    skipped: { due: false, deduplicated: true },
  },
  {
    name: "the phone's setup notice, a new row",
    setup: () => pairedPhone(),
    run: (p) => raisePhoneSetupNotice(p.device.id, p.pairedAt, p.notice),
    wrote: () => expect.objectContaining({ deduplicated: false, upgrade: false }),
    skipped: null,
  },
  {
    name: "the phone's setup notice, the earlier row raised again",
    setup: async () => {
      const phone = await pairedPhone({ setupCompletedAt: new Date(Date.now() - 30 * MINUTE) });
      const { childName: _name, ...row } = phone.notice;
      await prisma.alert.create({ data: { ...row, createdAt: new Date(Date.now() - 50 * MINUTE) } });
      return phone;
    },
    run: (p) => raisePhoneSetupNotice(p.device.id, p.pairedAt, p.notice),
    wrote: () => expect.objectContaining({ deduplicated: false, upgrade: true }),
    skipped: null,
  },
  {
    name: "the uninstall alert after a dead push token",
    setup: () => pairedPhone({ pushToken: "synthetic-token" }),
    run: (p) => notifyDeviceWake(p.device.id),
    wrote: () => expect.objectContaining({ clearedToken: true }),
    skipped: expect.objectContaining({ clearedToken: false }),
  },
  {
    name: "the uninstall alert after admin removal and silence",
    setup: async () => {
      const phone = await silentPhone();
      await prisma.alert.create({
        data: {
          childId: phone.child.id, familyId: phone.family.id, deviceId: phone.device.id, severity: "critical", category: "tamper",
          title: "Device admin removed", body: "Synthetic.", metadata: { type: "device_admin_removed" },
        },
      });
      return phone;
    },
    run: (p) => runDeviceSilenceCheck().then((r) => r.alerted.includes(p.device.id)),
    wrote: () => true,
    skipped: false,
  },
  {
    name: "the alert after silence alone",
    setup: silentPhone,
    run: (p) => runDeviceSilenceCheck().then((r) => r.alerted.includes(p.device.id)),
    wrote: () => true,
    skipped: false,
  },
];

describeDatabase("a device writer and the deletion of its child take turns", () => {
  let errors: ReturnType<typeof vi.spyOn>;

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

  beforeEach(async () => {
    await prisma.$executeRawUnsafe(`TRUNCATE "Family" CASCADE`);
    setPushProviders([provider]);
    // Both uninstall writers catch and log: without this a deadlock there would look like a quiet skip.
    errors = vi.spyOn(console, "error");
  });
  afterEach(() => { errors.mockRestore(); });

  afterAll(async () => {
    setPushProviders(null);
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  for (const w of WRITERS) {
    it(`${w.name}: the deletion came first, so nothing is written`, async () => {
      const phone = await w.setup();
      // The deletion has the child and has removed its alerts; it stops at this event, before the device.
      const release = await hold("ActivityEvent", phone.event.id);
      const deletion = erase(phone);
      await untilWaiting(1);
      const written = w.run(phone);
      await untilWaiting(2);
      await release();
      const [erased, answer] = await Promise.all([deletion, written]);
      expect(erased.erased).toBe(true);
      expect(answer).toEqual(w.skipped);
      await expectErased(phone);
      expect(errors).not.toHaveBeenCalled();
    });

    it(`${w.name}: the writer came first, then the deletion removes its row too`, async () => {
      const phone = await w.setup();
      // The writer stops at the device; the deletion starts while it waits there.
      const release = await hold("Device", phone.device.id);
      const written = w.run(phone);
      await untilWaiting(1);
      const deletion = erase(phone);
      await untilWaiting(2);
      await release();
      const [answer, erased] = await Promise.all([written, deletion]);
      expect(answer).toEqual(w.wrote(phone));
      expect(erased.erased).toBe(true);
      expect(erased.rows.alert).toBeGreaterThan(0);
      await expectErased(phone);
      expect(errors).not.toHaveBeenCalled();
    });
  }

  /** A request for more time from a child that has no rules row yet, so a grant has to create one. */
  async function timeRequest() {
    const phone = await pairedPhone();
    const parent = await withParent(phone);
    const alert = await prisma.alert.create({
      data: {
        childId: phone.child.id, familyId: phone.family.id, deviceId: phone.device.id, severity: "info", category: "app_blocked",
        title: "T", body: "B", metadata: { requestType: "time", reason: "daily_limit", minutes: "15" },
      },
    });
    return { phone, alert, grant: () => resolveTimeRequest(alert.id, parent.id, phone.family.id, { action: "grant", minutes: 15 }) };
  }

  it("a grant of more time: the deletion came first, so nothing is granted", async () => {
    const { phone, grant } = await timeRequest();
    // The deletion has the child and stops before it reaches the child's alerts.
    const release = await hold("LocationPing", phone.ping.id);
    const deletion = erase(phone);
    await untilWaiting(1);
    const granted = grant();
    await untilWaiting(2);
    await release();
    const [erased, answer] = await Promise.all([deletion, granted]);
    expect(erased.erased).toBe(true);
    expect(answer).toEqual({ status: "not_found" });
    await expectErased(phone);
  });

  it("a grant of more time: the grant came first, then the deletion removes it too", async () => {
    const { phone, alert, grant } = await timeRequest();
    const release = await hold("Alert", alert.id);
    const granted = grant();
    await untilWaiting(1);
    const deletion = erase(phone);
    await untilWaiting(2);
    await release();
    const [answer, erased] = await Promise.all([granted, deletion]);
    expect(answer).toMatchObject({ status: "resolved", resolution: { action: "grant", minutes: 15 } });
    expect(erased.rows).toMatchObject({ alert: 1, ruleSet: 1 });
    await expectErased(phone);
  });

  it("a child deleted during the silence check does not end the round for the devices after it", async () => {
    const [first, middle, last] = [await silentPhone(), await silentPhone(), await silentPhone()];
    const release = await hold("ActivityEvent", middle.event.id);
    const deletion = erase(middle);
    await untilWaiting(1);
    const round = runDeviceSilenceCheck();
    await untilWaiting(2);
    await release();
    const [, { alerted }] = await Promise.all([deletion, round]);
    expect([...alerted].sort()).toEqual([first.device.id, last.device.id].sort());
    await expectErased(middle);
    expect(errors).not.toHaveBeenCalled();
  });

  it("a silence alert that cannot be stored leaves the device as it was, the others get theirs, and the next round tries again", async () => {
    const [failing, other] = [await silentPhone(), await silentPhone()];
    errors.mockImplementation(() => undefined);
    await prisma.$executeRawUnsafe(`ALTER TABLE "Alert" ADD CONSTRAINT refuse_one CHECK ("deviceId" <> '${failing.device.id}')`);
    try {
      expect((await runDeviceSilenceCheck()).alerted).toEqual([other.device.id]);
      expect(errors).toHaveBeenCalledTimes(1);
      expect((await prisma.device.findUniqueOrThrow({ where: { id: failing.device.id } })).status).toBe("online");
    } finally {
      await prisma.$executeRawUnsafe(`ALTER TABLE "Alert" DROP CONSTRAINT refuse_one`);
    }
    expect((await runDeviceSilenceCheck()).alerted).toEqual([failing.device.id]);
    expect(await prisma.alert.count({ where: { deviceId: failing.device.id } })).toBe(1);
    expect((await prisma.device.findUniqueOrThrow({ where: { id: failing.device.id } })).status).toBe("offline");
  });

  it("control: the same two orders with the device taken before the child end in a Postgres deadlock", async () => {
    const phone = await pairedPhone();
    const release = await hold("ActivityEvent", phone.event.id);
    const deletion = erase(phone);
    await untilWaiting(1);
    const deviceFirst = prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT "id" FROM "Device" WHERE "id" = ${phone.device.id} FOR NO KEY UPDATE`;
      await storeAlertOnce(phone.notice, tx);
    }, HOLD_TX);
    await untilWaiting(2);
    await release();
    const failed = (await Promise.allSettled([deletion, deviceFirst])).filter((r) => r.status === "rejected");
    expect(failed).toHaveLength(1);
    expect(String((failed[0] as PromiseRejectedResult).reason)).toMatch(/40P01|deadlock/i);
  });

  it("the lock refuses a device under another child, and a child under another family", async () => {
    const mine = await pairedPhone();
    const other = await pairedPhone();
    const ask = (deviceId: string, childId: string, familyId: string) =>
      prisma.$transaction((tx) => lockDeviceWithOwner(tx, { deviceId, childId, familyId }));
    expect(await ask(mine.device.id, mine.child.id, mine.family.id)).toMatchObject({ pairedAt: mine.pairedAt });
    expect(await ask(mine.device.id, other.child.id, other.family.id)).toBeNull();
    expect(await ask(mine.device.id, mine.child.id, other.family.id)).toBeNull();
    expect(await ask("no-such-device", mine.child.id, mine.family.id)).toBeNull();
    expect(await raisePhoneSetupNotice(mine.device.id, mine.pairedAt, { ...mine.notice, familyId: other.family.id })).toBeNull();
    expect(await prisma.alert.count()).toBe(0);
  });

  it("a notice read in another pairing writes nothing; one read before the pairing was proven uses the stored time", async () => {
    const phone = await pairedPhone();
    const target = { deviceId: phone.device.id, childId: phone.child.id, familyId: phone.family.id };
    const read = (pairedAt: Date | null) => withSetupLock({ ...target, pairedAt }, async (_tx, state) => state.pairedAt);
    expect(await read(new Date(phone.pairedAt.getTime() - 1))).toBeNull();
    expect(await read(null)).toEqual(phone.pairedAt);
    await prisma.device.update({ where: { id: phone.device.id }, data: { pairedAt: null } });
    expect(await raisePhoneSetupNotice(phone.device.id, phone.pairedAt, phone.notice)).toBeNull();
    expect(await prisma.alert.count()).toBe(0);
  });
});
