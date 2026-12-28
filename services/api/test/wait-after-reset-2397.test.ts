import argon2 from "argon2";
import type { FastifyInstance } from "fastify";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { hashDeletionToken } from "../src/lib/accountDeletionLink.js";
import { FAMILY_SCOPED_DELETES } from "../src/lib/accountDeletion.js";
import { SECURITY_CHANGE_COOLDOWN_MS } from "../src/lib/securityChange.js";
import { CHILD_SCOPED_DELETE_ORDER } from "../src/lib/usageModel.js";
import { accountRoutes } from "../src/routes/account.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { familyRoutes } from "../src/routes/family.js";
import { inviteRoutes } from "../src/routes/invites.js";
import { meRoutes } from "../src/routes/me.js";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

/**
 * After a completed reset of two-step verification (ADR-0031, amendment of 28 December 2026) that parent waits 24
 * hours before they can remove a device, delete a child, or delete the family or their own account.
 */

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("argon2", () => ({ default: { verify: vi.fn(async () => true), hash: vi.fn(async () => "argon2$stub") } }));

const HOUR = 60 * 60 * 1000;
const TOKEN = "a".repeat(64);
const base = {
  familyId: "fam-1", displayName: "Nadia", permissions: [] as string[], passwordHash: "hash",
  mfaEnabled: false, mfaSecret: null as string | null, sessionVersion: 1, lastSecurityChangeAt: null as Date | null,
};
const OWNER = { ...base, id: "parent-1", email: "owner@example.com", role: "owner" };
const CO_PARENT = { ...base, id: "parent-2", email: "co@example.com", role: "co-parent", permissions: ["devices"] };
const DEVICE = { id: "dev-1", childId: "child-1", platform: "android", pushToken: null, child: { familyId: "fam-1" } };

type Reset = { parentId: string; state: string; completedAt: Date | null };
let resets: Reset[];
let people: (typeof OWNER)[];

beforeEach(() => {
  resetPrismaMock();
  vi.mocked(argon2.verify).mockReset().mockResolvedValue(true);
  resets = [];
  people = [{ ...OWNER }, { ...CO_PARENT }];
  for (const model of new Set([...CHILD_SCOPED_DELETE_ORDER, ...Object.keys(FAMILY_SCOPED_DELETES)])) {
    if (model !== "child") (prismaMock as unknown as Record<string, Record<string, ReturnType<typeof vi.fn>>>)[model].deleteMany.mockResolvedValue({ count: 1 });
  }
  prismaMock.mfaResetRequest.findFirst.mockImplementation(async ({ where, orderBy }: { where: Partial<Reset>; orderBy: { completedAt: "asc" | "desc" } }) =>
    resets.filter((r) => r.parentId === where.parentId && r.state === where.state)
      .sort((a, b) => (orderBy.completedAt === "desc" ? 1 : -1) * (b.completedAt!.getTime() - a.completedAt!.getTime()))[0] ?? null);
  prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { id?: string } }) => people.find((p) => p.id === where.id) ?? null);
  prismaMock.parent.findMany.mockResolvedValue([]);
  prismaMock.child.findMany.mockResolvedValue([{ id: "child-1" }]);
  prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", displayName: "Sami" });
  prismaMock.device.findMany.mockResolvedValue([]);
  prismaMock.device.findUnique.mockResolvedValue(DEVICE);
  prismaMock.consentRecord.count.mockResolvedValue(0);
  prismaMock.family.findUnique.mockResolvedValue({ timezone: "Asia/Dubai" });
  prismaMock.accountDeletionToken.findUnique.mockImplementation(async ({ where }: { where: { tokenHash: string } }) =>
    where.tokenHash === hashDeletionToken(TOKEN) ? { id: "link-1", parentId: "parent-1", usedAt: null, expiresAt: new Date(Date.now() + HOUR) } : null);
  prismaMock.accountDeletionToken.updateMany.mockResolvedValue({ count: 1 });
});

const reset = (parentId: string, msAgo: number, state = "completed") => {
  const completedAt = new Date(Date.now() - msAgo);
  resets.push({ parentId, state, completedAt });
  return completedAt;
};
const gone = () => [prismaMock.device.delete, prismaMock.child.delete, prismaMock.family.delete, prismaMock.parent.delete, prismaMock.parent.deleteMany]
  .reduce((n, f) => n + f.mock.calls.length, 0);

const STEPS: [string, (app: FastifyInstance) => Promise<void>, string, string, string][] = [
  ["remove a device", deviceRoutes, "/v1/devices", "/dev-1", "parent-1"],
  ["delete a child", familyRoutes, "/v1/family", "/children/child-1", "parent-1"],
  ["delete the family", familyRoutes, "/v1/family", "/", "parent-1"],
  ["delete their own account", meRoutes, "/v1/me", "/", "parent-2"],
];

describe.each(STEPS)("to %s", (_name, routes, prefix, path, who) => {
  const send = async () => {
    const app = await buildApp(routes, prefix);
    const res = await app.inject({ method: "DELETE", url: `${prefix}${path === "/" ? "" : path}`, headers: authHeader(app, "fam-1", who), payload: { password: "Right-Password-1" } });
    await app.close();
    return res;
  };

  it("a parent waits 24 hours after a completed reset, and is told until when", async () => {
    const at = reset(who, HOUR);
    const res = await send();
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "recent_two_step_reset", retryAt: new Date(at.getTime() + SECURITY_CHANGE_COOLDOWN_MS).toISOString() });
    expect(gone()).toBe(0);
  });

  it("the newest reset counts, and after 24 hours it works", async () => {
    reset(who, 40 * HOUR);
    reset(who, 23 * HOUR);
    expect((await send()).statusCode).toBe(409);
    resets.pop();
    expect((await send()).statusCode).toBe(200);
    expect(gone()).toBeGreaterThan(0);
  });

  it("a wrong password says nothing about the reset", async () => {
    reset(who, HOUR);
    vi.mocked(argon2.verify).mockResolvedValue(false);
    const res = await send();
    expect(res.statusCode).toBe(401);
    expect(res.json()).toEqual({ error: "reauth_failed" });
  });

  it("another parent's reset, an open or cancelled one, and a new password don't start the wait", async () => {
    reset(who === "parent-1" ? "parent-2" : "parent-1", HOUR);
    reset(who, HOUR, "witness_passed");
    reset(who, HOUR, "cancelled_by_link");
    for (const p of people) p.lastSecurityChangeAt = new Date(Date.now() - HOUR);
    expect((await send()).statusCode).toBe(200);
  });
});

it("a co-parent who may remove devices doesn't wait for the owner's reset", async () => {
  reset("parent-1", HOUR);
  const app = await buildApp(deviceRoutes, "/v1/devices");
  const res = await app.inject({ method: "DELETE", url: "/v1/devices/dev-1", headers: authHeader(app, "fam-1", "parent-2"), payload: { password: "Right-Password-1" } });
  expect(res.statusCode).toBe(200);
  await app.close();
});

it("the parent can't send an invitation for 24 hours", async () => {
  prismaMock.familyInvite.create.mockResolvedValue({ id: "inv-1", familyId: "fam-1", email: "new@example.com", role: "guardian", status: "pending" });
  const app = await buildApp(inviteRoutes, "/v1/family");
  const invite = () => app.inject({ method: "POST", url: "/v1/family/invites", headers: authHeader(app), payload: { email: "new@example.com", role: "guardian", permissions: ["alerts"] } });
  reset("parent-1", HOUR);
  const refused = await invite();
  expect(refused.statusCode).toBe(409);
  expect(refused.json()).toMatchObject({ error: "recent_two_step_reset", retryAt: expect.any(String) });
  expect(prismaMock.familyInvite.create).not.toHaveBeenCalled();
  resets = [];
  reset("parent-1", 25 * HOUR);
  reset("parent-2", HOUR);
  expect((await invite()).statusCode).toBe(201);
  await app.close();
});

describe("the page for deleting on the web", () => {
  const open = (app: FastifyInstance, extra = "") => app.inject({ method: "GET", url: `/v1/account/delete/confirm?token=${TOKEN}${extra}` });
  const send = (app: FastifyInstance, fields: Record<string, string>) => app.inject({
    method: "POST", url: "/v1/account/delete/confirm",
    headers: { "content-type": "application/x-www-form-urlencoded" }, payload: new URLSearchParams({ token: TOKEN, ...fields }).toString(),
  });

  it.each([
    ["a password only", { mfaEnabled: false, mfaSecret: null }],
    ["an authenticator", { mfaEnabled: true, mfaSecret: "enc" }],
    ["no authenticator", { mfaEnabled: true, mfaSecret: null }],
  ])("shows the time in the place of the form, for an account with %s", async (_name, state) => {
    Object.assign(people[0]!, state);
    vi.useFakeTimers({ toFake: ["Date"], now: new Date("2026-12-28T06:00:00Z") });
    try {
      reset("parent-1", HOUR); // over on 29 December, 09:00 in Dubai
      const app = await buildApp(accountRoutes, "/v1/account");
      const answers = [await open(app), await open(app, "&way=recovery")];
      for (const step of ["", "password", "code", "recovery"]) {
        answers.push(await send(app, { step, password: "Right-Password-1", mfaCode: "123456", smsCode: "123456", recoveryCode: "ABCD-1234-ABCD-1234" }));
      }
      for (const res of answers) {
        expect(res.statusCode).toBe(409);
        expect(res.body).not.toContain("<form");
        expect(res.body).toMatch(/You can delete this after <bdi>[^<]*29[^<]*9:00[^<]*<\/bdi>/);
      }
      expect(argon2.verify).not.toHaveBeenCalled();
      expect(prismaMock.accountDeletionToken.updateMany).not.toHaveBeenCalled();
      expect(gone()).toBe(0);
      await app.close();
    } finally {
      vi.useRealTimers();
    }
  });

  it("works again after 24 hours, and at once for a parent without a reset", async () => {
    reset("parent-1", 24 * HOUR + 1000);
    reset("parent-2", HOUR);
    const app = await buildApp(accountRoutes, "/v1/account");
    expect((await open(app)).body).toContain("<form");
    expect((await send(app, { password: "Right-Password-1" })).statusCode).toBe(200);
    expect(prismaMock.family.delete).toHaveBeenCalledTimes(1);
    await app.close();
  });
});
