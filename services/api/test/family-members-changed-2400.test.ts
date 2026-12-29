import { beforeEach, describe, expect, it, vi } from "vitest";
import { eraseParentAccount } from "../src/lib/accountDeletion.js";
import { eraseChildData } from "../src/lib/usageModel.js";
import { prismaMock, resetPrismaMock } from "./helpers.js";

/** #2400: the family remembers when a parent or a paired device last left it. */
vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("../src/redis.js", () => ({
  getRedis: () => new Proxy({}, { get: (_t, k) => (k === "then" ? undefined : async () => (k === "smembers" || k === "keys" ? [] : k === "scan" ? ["0", []] : "OK")) }),
  publishJson: async () => undefined, getJson: async () => null, setJson: async () => undefined, setJsonNx: async () => true,
}));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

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
});
