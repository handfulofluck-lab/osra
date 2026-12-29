import { readFileSync, readdirSync } from "node:fs";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { eraseParentAccount } from "../src/lib/accountDeletion.js";
import { eraseChildData } from "../src/lib/usageModel.js";
import { acceptInvite } from "../src/routes/invites.js";
import { prismaMock, resetPrismaMock } from "./helpers.js";

/** #2400: the family remembers when a parent or a paired device last left it. */
vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("../src/redis.js", () => ({
  getRedis: () => new Proxy({}, { get: (_t, k) => (k === "then" ? undefined : async () => (k === "smembers" || k === "keys" ? [] : k === "scan" ? ["0", []] : "OK")) }),
  publishJson: async () => undefined, getJson: async () => invitation, setJson: async () => undefined, setJsonNx: async () => true,
}));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

let invitation: Record<string, unknown> | null = null;
const written = () => prismaMock.family.updateMany.mock.calls.map(([call]) => call as { where: { id: string }; data: { membersChangedAt: Date } });
beforeEach(() => {
  resetPrismaMock();
  prismaMock.parent.update.mockResolvedValue({ sessionVersion: 4 });
});

describe("#2400 the day somebody left the family", () => {
  it("a parent who deletes their own account", async () => {
    await eraseParentAccount({ id: "parent-2", familyId: "fam-1", email: "guardian@example.com" });
    expect(written()).toEqual([{ where: { id: "fam-1" }, data: { membersChangedAt: expect.any(Date) } }]);
  });
  it.each([[new Date("2027-01-01T00:00:00Z"), 1], [null, 0]])("a child whose device was paired at %s", async (pairedAt, times) => {
    prismaMock.device.findMany.mockResolvedValue([{ id: "device-1", pushToken: null, platform: "android", pairedAt, child: { familyId: "fam-1" } }]);
    await eraseChildData("child-1", 60);
    expect(written()).toHaveLength(times);
    if (times) expect(written()[0]!.where).toEqual({ id: "fam-1" });
  });
  it.each([
    ["a co-parent who joins another family", "co-parent", "fam-9", "co-parent", 1],
    ["a guardian who joins another family", "guardian", "fam-9", "guardian", 1],
    ["a co-parent who becomes a guardian in the same family", "co-parent", "fam-1", "guardian", 1],
    ["a guardian who becomes a co-parent in the same family", "guardian", "fam-1", "co-parent", 0],
    ["a co-parent who accepts the same role again", "co-parent", "fam-1", "co-parent", 0],
  ])("%s", async (_name, role, familyId, newRole, times) => {
    invitation = { familyId, email: "guardian@example.com", role: newRole, permissions: [] };
    prismaMock.familyInvite.findUnique.mockResolvedValue({ id: "inv-1", status: "pending" });
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-2", familyId: "fam-1", role, emailVerifiedAt: new Date(0) });
    const done = await acceptInvite("inv-1", { id: "parent-2", email: "guardian@example.com" }, "session", { warn: () => {} });
    expect(done.ok).toBe(true);
    // The family that was left, never the one that was joined.
    expect(written()).toEqual(times ? [{ where: { id: "fam-1" }, data: { membersChangedAt: expect.any(Date) } }] : []);
  });
  it("no other place moves a parent or changes a role: a new one has to write the day too", () => {
    const files = readdirSync("src", { recursive: true, encoding: "utf8" }).filter((f) => f.endsWith(".ts"));
    const places = files.flatMap((file) => {
      const calls = readFileSync(`src/${file}`, "utf8").split(/\bparent\.(?:update|updateMany|upsert)\(/).slice(1);
      return calls.filter((rest) => /\b(?:familyId|role)\b/.test(dataOf(rest))).map(() => file.replaceAll("\\", "/"));
    });
    // The replay after a restored backup sets the day to now for every family.
    expect(places.sort()).toEqual(["lib/restoreReplay.ts", "routes/invites.ts"]);
  });
});

/** The `data: { … }` of a Prisma call, up to its closing brace. */
function dataOf(call: string): string {
  const from = call.search(/\bdata\b/);
  if (from < 0) return "";
  let depth = 0;
  for (let i = from; i < call.length; i++) {
    if (call[i] === "{") depth++;
    else if ((call[i] === "}" && --depth <= 0) || (depth === 0 && call[i] === ")")) return call.slice(from, i);
  }
  return call.slice(from);
}
