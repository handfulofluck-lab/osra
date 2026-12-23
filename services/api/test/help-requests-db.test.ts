import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import type { FastifyInstance } from "fastify";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #2031 "Ask for help" on a real Postgres: the migration, who can read, and that nothing outlives its deletion.
 * Runs on the loopback, trust-only osra_test_* database CI provides, in its own schema. Synthetic families only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "help_requests_2031";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The help request tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "help_requests_2031");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});
const counters = new Map<string, number>();
const fakeRedis = {
  get: async () => null,
  set: async () => "OK",
  del: async () => 1,
  expire: async () => 1,
  incr: async (key: string) => {
    counters.set(key, (counters.get(key) ?? 0) + 1);
    return counters.get(key)!;
  },
};
vi.mock("../src/redis.js", () => ({
  getRedis: () => fakeRedis, publishJson: vi.fn(async () => undefined), getJson: vi.fn(async () => null),
  setJson: vi.fn(async () => undefined), setJsonNx: vi.fn(async () => undefined),
}));
vi.mock("../src/lib/push/notify.js", async (original) => ({
  ...(await original<typeof import("../src/lib/push/notify.js")>()), notifyParentsOfAlert: vi.fn(async () => undefined),
}));

const { prisma } = await import("../src/db.js");
const { authHeader, buildApp, deviceHeader } = await import("./helpers.js");
const { setEmailSender } = await import("../src/lib/email/index.js");
const { hasReadableHelpRequests, purgeExpiredHelpRequests } = await import("../src/lib/helpRequests.js");
const { signV2 } = await import("../src/lib/internalAuth.js");
const { eraseChildData } = await import("../src/lib/usageModel.js");
const { familyRoutes } = await import("../src/routes/family.js");
const { helpRequestRoutes } = await import("../src/routes/helpRequests.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const SECRET = "device-secret-1";
const MESSAGE = "please talk to me tonight";
const KEPT = 30 * 86_400_000 - 2 * 3_600_000;
let n = 0;
let app: FastifyInstance;
let ids: { family: string; child: string; device: string; owner: string; coParent: string; guardian: string };

const parent = (familyId: string, role: string) => prisma.parent.create({
  data: { familyId, role, displayName: `${role} ${n}`, email: `${role}-${familyId}@example.test`, passwordHash: "x" },
});
const signed = (path: string, body: Record<string, unknown>) => {
  const payload = JSON.stringify({ childId: ids.child, deviceId: ids.device, ...body });
  return app.inject({
    method: "POST", url: `/v1/help-requests/${path}`, payload,
    headers: { "content-type": "application/json", ...signV2(SECRET, payload) },
  });
};
const shownKey = async () => (await app.inject({
  url: "/v1/help-requests/recipients",
  headers: deviceHeader(app, { deviceId: ids.device, childId: ids.child, familyId: ids.family }),
})).json().recipientsKey as string;
const send = async (clientRequestId: string, recipientsKey?: string) =>
  signed("internal", { clientRequestId, recipientsKey: recipientsKey ?? await shownKey(), message: MESSAGE });
const uuid = (i: number) => `00000000-0000-4000-8000-${String(n * 1000 + i).padStart(12, "0")}`;
const read = (sub: string, path = "") =>
  app.inject({ url: `/v1/help-requests${path}`, headers: authHeader(app, ids.family, sub) });

describeDatabase("Ask for help messages (real Postgres)", () => {
  beforeAll(async () => {
    vi.stubEnv("HELP_REQUESTS_ENABLED", "1");
    setEmailSender({ name: "none", send: async () => ({ ok: true as const, id: "e" }) });
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: target!.toString() }, maxBuffer: 4 * 1024 * 1024 },
    );
    app = await buildApp(helpRequestRoutes, "/v1/help-requests");
  }, 120_000);

  beforeEach(async () => {
    n++;
    counters.clear();
    await prisma.helpRequest.deleteMany(); // the clean-up counts every family's rows
    const family = await prisma.family.create({ data: { name: "Help Request Test", region: "EU" } });
    const [owner, coParent, guardian] = [
      await parent(family.id, "owner"), await parent(family.id, "co-parent"), await parent(family.id, "guardian"),
    ];
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
    await prisma.consentRecord.create({
      data: { childId: child.id, parentId: owner.id, method: "checkbox_attestation", jurisdiction: "EU" },
    });
    const device = await prisma.device.create({
      data: { childId: child.id, platform: "ios", model: "Test iPhone", osVersion: "19", pairedAt: new Date(), internalSecret: SECRET },
    });
    ids = { family: family.id, child: child.id, device: device.id, owner: owner.id, coParent: coParent.id, guardian: guardian.id };
  });

  afterAll(async () => {
    await app?.close();
    setEmailSender(null);
    vi.unstubAllEnvs();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  it("the named parents read it; a guardian and a co-parent who joined later do not", async () => {
    const sent = await send(uuid(1));
    expect(sent.statusCode).toBe(201);
    const { id } = sent.json();
    const row = await prisma.helpRequest.findUniqueOrThrow({ where: { id } });
    expect(row.messageEncrypted).not.toContain(MESSAGE);
    expect([...row.recipientIds].sort()).toEqual([ids.owner, ids.coParent].sort());
    for (const sub of [ids.owner, ids.coParent]) {
      expect((await read(sub)).json().items.map((i: { id: string }) => i.id)).toEqual([id]);
      expect((await read(sub, `/${id}`)).json().message).toBe(MESSAGE);
    }
    expect((await read(ids.guardian)).statusCode).toBe(403);
    const later = await prisma.parent.create({
      data: { familyId: ids.family, role: "co-parent", displayName: "Later", email: `later-${ids.family}@example.test`, passwordHash: "x" },
    });
    expect((await read(later.id)).json().items).toEqual([]);
    expect((await read(later.id, `/${id}`)).statusCode).toBe(404);
    // The same person made a guardian afterwards loses it at once.
    await prisma.parent.update({ where: { id: ids.coParent }, data: { role: "guardian" } });
    expect((await read(ids.coParent, `/${id}`)).statusCode).toBe(403);
  });

  it("the same tap twice stores one message, also when both arrive together", async () => {
    const key = await shownKey();
    const answers = await Promise.all([send(uuid(1), key), send(uuid(1), key)]);
    expect(answers.map((a) => a.statusCode).sort()).toEqual([200, 201]);
    expect(await prisma.helpRequest.count({ where: { childId: ids.child } })).toBe(1);
  });

  it("a renamed parent refuses the send and stores nothing", async () => {
    const key = await shownKey();
    await prisma.parent.update({ where: { id: ids.owner }, data: { displayName: "Someone Else" } });
    expect((await send(uuid(1), key)).statusCode).toBe(409);
    expect(await prisma.helpRequest.count({ where: { childId: ids.child } })).toBe(0);
  });

  it("a message past its time is never returned, although no clean-up has run", async () => {
    const familyApp = await buildApp(familyRoutes, "/v1/family");
    try {
      const { id } = (await send(uuid(1))).json();
      const exported = async () => {
        const res = await familyApp.inject({ url: "/v1/family/export", headers: authHeader(familyApp, ids.family, ids.owner) });
        expect(res.statusCode).toBe(200);
        return res.body;
      };
      expect(await exported()).toContain(MESSAGE);
      expect(await hasReadableHelpRequests(ids.owner, ids.family)).toBe(true);

      await prisma.helpRequest.update({ where: { id }, data: { createdAt: new Date(Date.now() - KEPT) } });
      expect((await read(ids.owner)).json().items).toEqual([]);
      expect((await read(ids.owner, `/${id}`)).statusCode).toBe(404);
      expect(await hasReadableHelpRequests(ids.owner, ids.family)).toBe(false);
      const after = await exported();
      expect(after).not.toContain(MESSAGE);
      expect(after).not.toContain(id);
      expect(await prisma.helpRequest.count({ where: { id } }), "the row is still there").toBe(1);
    } finally {
      await familyApp.close();
    }
  });

  it("take back, delete now, the 30 days and erasing the child each remove the row", async () => {
    const left = () => prisma.helpRequest.count({ where: { childId: ids.child } });
    const first = (await send(uuid(1))).json().id;
    expect((await signed("internal/take-back", { requestId: first })).json()).toEqual({ deleted: true });
    expect(await left()).toBe(0);

    const second = (await send(uuid(2))).json().id;
    const deleted = await app.inject({
      method: "DELETE", url: `/v1/help-requests/${second}`, headers: authHeader(app, ids.family, ids.coParent),
    });
    expect(deleted.json()).toEqual({ deleted: true });
    expect(await left()).toBe(0);

    const third = (await send(uuid(3))).json().id;
    const now = Date.now();
    await prisma.helpRequest.update({ where: { id: third }, data: { createdAt: new Date(now - KEPT + 60_000) } });
    expect(await purgeExpiredHelpRequests(new Date(now))).toBe(0);
    expect((await read(ids.owner, `/${third}`)).statusCode).toBe(200);
    await prisma.helpRequest.update({ where: { id: third }, data: { createdAt: new Date(now - KEPT) } });
    expect((await read(ids.owner, `/${third}`)).statusCode).toBe(404);
    expect(await purgeExpiredHelpRequests(new Date(now))).toBe(1);
    expect(await left()).toBe(0);

    await send(uuid(4));
    expect(await left()).toBe(1);
    await eraseChildData(ids.child, 3600);
    expect(await left()).toBe(0);
  });
});
