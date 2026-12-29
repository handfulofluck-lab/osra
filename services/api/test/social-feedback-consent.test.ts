import { existsSync, readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { approval2Row } from "./approval2-row.js";
import { prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});

const dimensions = { topCategory: "self_harm", modelVersion: "v9b" };
const groupedVotes = [{ ...dimensions, verdict: "concerning", _count: { _all: 5 } }];
const activeConsent = {
  id: "consent-1", childId: "child-1", parentId: "parent-1", method: "sms_plus",
  jurisdiction: "EU", grantedAt: new Date("2026-01-01T00:00:00Z"), expiresAt: null,
  revokedAt: null, thirdPartySharing: false,
};

const voter = { parentId: "parent-1", childId: "child-1", region: "EU", sameFamily: true };

beforeEach(() => {
  resetPrismaMock();
  prismaMock.$queryRaw.mockResolvedValue([voter]);
  prismaMock.socialEventFeedback.groupBy.mockResolvedValue(groupedVotes);
  prismaMock.consentRecord.findFirst.mockResolvedValue(activeConsent);
  prismaMock.approval2ConsentEvent.findFirst.mockResolvedValue(approval2Row);
});

describe("consent at social-feedback export time (#1113)", () => {
  it("aggregates only children whose current consent passes the shared gate", async () => {
    const { aggregateSocialEventFeedback } = await import("../src/lib/socialFeedback.js");
    await expect(aggregateSocialEventFeedback()).resolves.toEqual([
      { ...dimensions, concerning: 5, notConcerning: 0, total: 5 },
    ]);
    expect(prismaMock.consentRecord.findFirst).toHaveBeenCalledWith({
      where: {
        childId: "child-1",
        revokedAt: null,
        OR: [{ expiresAt: null }, { expiresAt: { gt: expect.any(Date) } }],
      },
      orderBy: { grantedAt: "desc" },
    });
    expect(prismaMock.socialEventFeedback.groupBy).toHaveBeenCalledWith({
      by: ["topCategory", "modelVersion", "verdict"],
      where: { OR: [{ parentId: "parent-1", socialEvent: { childId: "child-1" } }] },
      _count: { _all: true },
    });
  });

  it.each([
    ["missing", null],
    ["revoked", null],
    ["expired", null],
    ["wrong-jurisdiction", { ...activeConsent, jurisdiction: "US" }],
  ])("excludes %s consent without reading vote buckets", async (_case, consent) => {
    prismaMock.consentRecord.findFirst.mockResolvedValue(consent);
    const { aggregateSocialEventFeedback } = await import("../src/lib/socialFeedback.js");
    await expect(aggregateSocialEventFeedback()).resolves.toEqual([]);
    expect(prismaMock.socialEventFeedback.groupBy).not.toHaveBeenCalled();
  });

  it("drops a family that revokes after voting from the very next export", async () => {
    const { aggregateSocialEventFeedback } = await import("../src/lib/socialFeedback.js");
    await expect(aggregateSocialEventFeedback()).resolves.toHaveLength(1);

    prismaMock.consentRecord.findFirst.mockResolvedValue(null);
    await expect(aggregateSocialEventFeedback()).resolves.toEqual([]);
    expect(prismaMock.socialEventFeedback.groupBy).toHaveBeenCalledTimes(1);
  });
});

describe("the separate approval for AI model learning (#1373)", () => {
  // Mutant: ask only for the consent for the child, as before.
  it("counts nothing on the consent for the child alone", async () => {
    prismaMock.approval2ConsentEvent.findFirst.mockResolvedValue(null);
    const { aggregateSocialEventFeedback } = await import("../src/lib/socialFeedback.js");
    await expect(aggregateSocialEventFeedback()).resolves.toEqual([]);
    expect(prismaMock.socialEventFeedback.groupBy).not.toHaveBeenCalled();
  });

  it.each([
    ["declined", { state: "declined" }],
    ["withdrawn", { state: "withdrawn" }],
    ["stopped", { intakeStoppedAt: new Date("2026-02-01T00:00:00Z") }],
    ["expired", { expiresAt: new Date("2026-02-01T00:00:00Z") }],
    ["waiting for a check", { state: "pending_verification" }],
    ["given for an older notice", { noticeVersion: "approval2-2026-11-29" }],
    ["given without this purpose", { purposes: ["train_own_models"] }],
  ])("counts nothing when the approval is %s", async (_case, change) => {
    prismaMock.approval2ConsentEvent.findFirst.mockResolvedValue({ ...approval2Row, ...change });
    const { aggregateSocialEventFeedback } = await import("../src/lib/socialFeedback.js");
    await expect(aggregateSocialEventFeedback()).resolves.toEqual([]);
  });

  // Mutant: read only the row of the account.
  it("lets a parent's no for one child win over the yes for the account", async () => {
    prismaMock.approval2ConsentEvent.findFirst.mockImplementation(async ({ where }: { where: { childId: string | null } }) =>
      where.childId === null ? approval2Row : { ...approval2Row, childId: "child-1", state: "declined" });
    const { aggregateSocialEventFeedback } = await import("../src/lib/socialFeedback.js");
    await expect(aggregateSocialEventFeedback()).resolves.toEqual([]);
  });

  // Mutant: keep the approval per child instead of per parent.
  it("counts only the votes of the parent who approved", async () => {
    prismaMock.$queryRaw.mockResolvedValue([voter, { ...voter, parentId: "parent-2" }]);
    prismaMock.approval2ConsentEvent.findFirst.mockImplementation(async ({ where }: { where: { parentId: string; childId: string | null } }) =>
      where.parentId === "parent-1" && where.childId === null ? approval2Row : null);
    const { aggregateSocialEventFeedback } = await import("../src/lib/socialFeedback.js");
    await aggregateSocialEventFeedback();
    expect(prismaMock.socialEventFeedback.groupBy.mock.calls[0]![0].where)
      .toEqual({ OR: [{ parentId: "parent-1", socialEvent: { childId: "child-1" } }] });
  });

  it.each([["a US child", { region: "US" }], ["a voter from another family", { sameFamily: false }]])(
    "never counts %s", async (_case, change) => {
      prismaMock.$queryRaw.mockResolvedValue([{ ...voter, ...change }]);
      prismaMock.consentRecord.findFirst.mockResolvedValue({ ...activeConsent, jurisdiction: "region" in change ? "US" : "EU" });
      const { aggregateSocialEventFeedback } = await import("../src/lib/socialFeedback.js");
      await expect(aggregateSocialEventFeedback()).resolves.toEqual([]);
    });
});

describe("parent-name copy removal (#1113)", () => {
  it("drops the denormalised column with a migration that is safe on an empty table", () => {
    const schema = readFileSync(fileURLToPath(new URL("../prisma/schema.prisma", import.meta.url)), "utf8");
    const feedbackModel = schema.match(/model SocialEventFeedback \{([\s\S]*?)\n\}/)?.[1] ?? "";
    expect(feedbackModel).not.toMatch(/\bparentName\b/);

    const path = fileURLToPath(new URL("../prisma/migrations/0067_drop_social_feedback_parent_name/migration.sql", import.meta.url));
    expect(existsSync(path)).toBe(true);
    const migration = existsSync(path) ? readFileSync(path, "utf8") : "";
    expect(migration).toContain('ALTER TABLE "SocialEventFeedback" DROP COLUMN "parentName"');
    expect(migration).not.toContain("CREATE TABLE");
    expect(migration).toContain("rollback restores the column but not old values");
  });
});
