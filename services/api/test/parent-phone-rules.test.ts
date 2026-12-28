import { beforeEach, describe, expect, it, vi } from "vitest";

const { prisma } = vi.hoisted(() => ({
  prisma: {
    child: { findMany: vi.fn() },
    ruleSet: { updateMany: vi.fn(), findUnique: vi.fn() },
    device: { findMany: vi.fn(async () => [] as Array<{ id: string }>) },
  },
}));

vi.mock("../src/db.js", () => ({ prisma }));
vi.mock("../src/redis.js", () => ({
  publishJson: vi.fn(async () => undefined),
  getRedis: () => ({}),
}));

import { republishRulesAfterParentPhoneChange } from "../src/lib/ruleSync.js";

/**
 * #1394 review (Claude, 7315494522): verifying or changing a parent phone changes the `parentCall`
 * contacts projected into the child rules. The family's children must bump their rules version and
 * republish; a child with no ruleset row yet is skipped (it serves defaults).
 *
 * Mutants: dropping the `increment` fails row 1; bumping when `updateMany.count` is 0 fails row 2.
 */
describe("republishRulesAfterParentPhoneChange", () => {
  beforeEach(() => {
    prisma.child.findMany.mockReset();
    prisma.ruleSet.updateMany.mockReset();
    prisma.ruleSet.findUnique.mockReset();
    prisma.device.findMany.mockClear();
  });

  it("bumps every child's rules version and republishes only the ones with a ruleset", async () => {
    prisma.child.findMany.mockResolvedValue([{ id: "child-1" }, { id: "child-2" }]);
    prisma.ruleSet.updateMany
      .mockResolvedValueOnce({ count: 1 })
      .mockResolvedValueOnce({ count: 0 });
    // publishChildRules stops at `findUnique` returning null: no row, nothing to publish.
    prisma.ruleSet.findUnique.mockResolvedValue(null);

    await republishRulesAfterParentPhoneChange("fam-1");

    expect(prisma.child.findMany).toHaveBeenCalledWith({
      where: { familyId: "fam-1" },
      select: { id: true },
    });
    expect(prisma.ruleSet.updateMany).toHaveBeenNthCalledWith(1, {
      where: { childId: "child-1" },
      data: { rulesVersion: { increment: 1 } },
    });
    expect(prisma.ruleSet.updateMany).toHaveBeenNthCalledWith(2, {
      where: { childId: "child-2" },
      data: { rulesVersion: { increment: 1 } },
    });
    // Only child-1 had a ruleset row, so only it reaches the publish step.
    expect(prisma.ruleSet.findUnique).toHaveBeenCalledTimes(1);
    expect(prisma.ruleSet.findUnique).toHaveBeenCalledWith({ where: { childId: "child-1" } });
  });

  it("does nothing when the family has no children", async () => {
    prisma.child.findMany.mockResolvedValue([]);

    await republishRulesAfterParentPhoneChange("fam-empty");

    expect(prisma.ruleSet.updateMany).not.toHaveBeenCalled();
  });
});
