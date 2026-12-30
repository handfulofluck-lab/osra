import { beforeEach, describe, expect, it, vi } from "vitest";
import { prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/redis.js", () => ({ publishJson: vi.fn(async () => undefined) }));
vi.mock("../src/lib/deviceCommands.js", () => ({ enqueueDeviceCommand: vi.fn(async () => undefined) }));

import { publishJson } from "../src/redis.js";
import { normalizeSocialMonitoring, publishChildRules, toApiRuleSet } from "../src/lib/ruleSync.js";
import { PREMIUM_FEATURES } from "../src/lib/planGate.js";

beforeEach(() => resetPrismaMock());

describe("agent rule sync with no enforceable plan", () => {
  it("omits only configured premium fields without deleting the stored rules", async () => {
    PREMIUM_FEATURES.socialMonitoring = true;
    try {
      const stored = { id: "rs-1", childId: "child-1", socialMonitoring: { enabled: true }, appRules: [{ packageId: "keep" }] };
      prismaMock.ruleSet.findUnique.mockResolvedValue(stored);
      prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1" });
      prismaMock.familyPurchase.findMany.mockResolvedValue([]);
      prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", timezone: "UTC" });
      prismaMock.device.findMany.mockResolvedValue([]);
      await publishChildRules("child-1");
      const [channel, json] = vi.mocked(publishJson).mock.calls[0];
      expect(channel).toBe("child:child-1:rules");
      const projected = json as Record<string, unknown>;
      expect(projected.socialMonitoring).toBeUndefined();
      expect(projected.appRules).toEqual([{ packageId: "keep" }]);
      expect(stored.socialMonitoring).toEqual({ enabled: true });
    } finally {
      delete PREMIUM_FEATURES.socialMonitoring;
    }
  });

  it("preserves an empty or omitted socialMonitoring map as {} without backfilling keys (#1024)", () => {
    expect(toApiRuleSet({ id: "rs-1", childId: "child-1", socialMonitoring: {} }).socialMonitoring).toEqual({});
    expect(toApiRuleSet({ id: "rs-2", childId: "child-1", socialMonitoring: undefined }).socialMonitoring).toEqual({});
    expect(toApiRuleSet({ id: "rs-3", childId: "child-1", socialMonitoring: { whatsapp: false } }).socialMonitoring)
      .toEqual({ whatsapp: false });
  });

  it("maps legacy x to canonical twitter when twitter is absent without overwriting explicit twitter (#1036)", () => {
    expect(toApiRuleSet({ id: "rs-1", childId: "child-1", socialMonitoring: { x: false } }).socialMonitoring.twitter).toBe(false);
    expect(toApiRuleSet({ id: "rs-2", childId: "child-1", socialMonitoring: { x: true } }).socialMonitoring.twitter).toBe(true);
    expect(toApiRuleSet({ id: "rs-3", childId: "child-1", socialMonitoring: { twitter: true, x: false } }).socialMonitoring.twitter).toBe(true);
    expect(toApiRuleSet({ id: "rs-4", childId: "child-1", socialMonitoring: { twitter: false, x: true } }).socialMonitoring.twitter).toBe(false);
    expect(normalizeSocialMonitoring({ whatsapp: true })).toEqual({ whatsapp: true });
    // A damaged old value is off for the phone and the Parent app too, not "no choice".
    expect(toApiRuleSet({ id: "rs-5", childId: "child-1", socialMonitoring: { x: "no" } }).socialMonitoring.twitter).toBe(false);
    expect(normalizeSocialMonitoring(undefined)).toEqual({});
  });
});
