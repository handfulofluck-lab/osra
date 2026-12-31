import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import type { PushProvider } from "../src/lib/push/types.js";

/**
 * One SOS that reaches the server twice in the same moment, on a real Postgres. The phone sends every try of one
 * press with the same key, and two tries may overlap. The parents get one alert, one push and one e-mail for it.
 *
 * Both requests are held after they have looked for an earlier alert and before either has stored one. Runs on the
 * loopback, trust-only osra_test_* database CI provides (OSRA_TEST_DATABASE_URL), in its own schema. Synthetic rows
 * only. Mutants: drop the unique index on the key and there are two of each; let `raiseAlertOnce`
 * rethrow the unique violation and the second request fails.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "sos_same_moment";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The SOS tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  let url = "postgresql://postgres@127.0.0.1:5432/osra_test_unused";
  if (process.env.OSRA_TEST_DATABASE_URL) {
    const u = new URL(process.env.OSRA_TEST_DATABASE_URL);
    u.searchParams.set("schema", "sos_same_moment");
    u.searchParams.set("connection_limit", "8");
    url = u.toString();
  }
  return { prisma: new PrismaClient({ datasources: { db: { url } } }) };
});
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

const { prisma } = await import("../src/db.js");
const { raiseAlertOnce } = await import("../src/lib/alerts.js");
const { setPushProviders } = await import("../src/lib/push/notify.js");
const { setEmailSender } = await import("../src/lib/email/index.js");
const { publishFamilyEvent } = await import("../src/realtime/gateway.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";

const push = vi.fn(async () => ({ ok: true, messageId: "m" }));
const provider = { platform: "android", send: push } as unknown as PushProvider;
const email = vi.fn(async () => ({ ok: true as const, id: "e" }));

async function family() {
  const row = await prisma.family.create({ data: { name: "SOS Test", region: "EU" } });
  const child = await prisma.child.create({ data: { familyId: row.id, displayName: "Test Child", birthYear: 2015 } });
  const device = await prisma.device.create({
    data: { childId: child.id, platform: "android", model: "Test Phone", osVersion: "14", status: "online", pairedAt: new Date() },
  });
  const parent = await prisma.parent.create({
    data: { familyId: row.id, email: `${row.id}@example.test`, displayName: "Test Parent", passwordHash: "x" },
  });
  await prisma.parentPushToken.create({ data: { parentId: parent.id, token: `synthetic-${row.id}`, platform: "android" } });
  return { family: row, child, device };
}
type Home = Awaited<ReturnType<typeof family>>;

const sos = (home: Home, tappedAt: number) => raiseAlertOnce({
  childId: home.child.id, familyId: home.family.id, deviceId: home.device.id, severity: "critical", category: "sos",
  title: "SOS", body: "SOS", metadata: { tappedAt: new Date(tappedAt).toISOString() },
  dedupeKey: `sos:${home.device.id}:${tappedAt}`, childName: home.child.displayName,
});

/** Connections of this schema that wait for a lock right now. Other test files share the database, not the schema. */
async function waitingCount(): Promise<number> {
  const [row] = await prisma.$queryRaw<{ n: number }[]>`
    SELECT count(DISTINCT w.pid)::int AS n FROM pg_locks w
    WHERE NOT w.granted AND EXISTS (
      SELECT 1 FROM pg_locks r JOIN pg_class c ON c.oid = r.relation JOIN pg_namespace s ON s.oid = c.relnamespace
      WHERE r.pid = w.pid AND s.nspname = ${SCHEMA})`;
  return row?.n ?? 0;
}

/**
 * Runs `requests` while the child's row is held: a new alert needs that row, the search for an earlier one does not.
 * Every request has ended when this returns or throws, so none of them can still notify during the next row.
 */
async function inTheSameMoment<T>(home: Home, requests: () => Promise<T>[]): Promise<T[]> {
  let ended: Promise<PromiseSettledResult<T>[]> = Promise.resolve([]);
  try {
    await prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${home.child.id} FOR UPDATE`;
      const running = requests();
      ended = Promise.allSettled(running);
      await vi.waitFor(async () => expect(await waitingCount()).toBe(running.length), { timeout: 5_000, interval: 20 });
    }, { maxWait: 5_000, timeout: 20_000 });
  } finally {
    await ended; // The row is free again here, also when the wait above failed.
  }
  return (await ended).map((answer) => {
    if (answer.status === "rejected") throw answer.reason;
    return answer.value;
  });
}

describeDatabase("one SOS that arrives twice in the same moment", () => {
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
    push.mockClear();
    email.mockClear();
    setEmailSender({ name: "capture", send: email });
    vi.mocked(publishFamilyEvent).mockClear();
    setPushProviders([provider]);
  });

  afterAll(async () => {
    setPushProviders(null);
    setEmailSender(null);
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  it("the same press is one alert, one push and one e-mail, and both requests are answered with it", async () => {
    const home = await family();
    const [a, b] = await inTheSameMoment(home, () => [sos(home, 1_000), sos(home, 1_000)]);
    expect([a.deduplicated, b.deduplicated].sort()).toEqual([false, true]);
    expect(b.alert.id).toBe(a.alert.id);
    expect(await prisma.alert.count({ where: { deviceId: home.device.id } })).toBe(1);
    expect(push).toHaveBeenCalledTimes(1);
    expect(email).toHaveBeenCalledTimes(1);
    expect(publishFamilyEvent).toHaveBeenCalledTimes(1);
  });

  it("two presses are two alerts, two pushes and two e-mails", async () => {
    const home = await family();
    const [a, b] = await inTheSameMoment(home, () => [sos(home, 1_000), sos(home, 2_000)]);
    expect([a.deduplicated, b.deduplicated]).toEqual([false, false]);
    expect(await prisma.alert.count({ where: { deviceId: home.device.id } })).toBe(2);
    expect(push).toHaveBeenCalledTimes(2);
    expect(email).toHaveBeenCalledTimes(2);
  });
});
