import { beforeEach, describe, expect, it, vi } from "vitest";
import { alertsRoutes } from "../src/routes/alerts.js";
import { isCriticalPrefsBypassAlert, takenWhilePaused } from "../src/lib/alerts.js";
import { encryptSecret } from "../src/lib/secretVault.js";
import { getRedis } from "../src/redis.js";
import { signV2 } from "../src/lib/internalAuth.js";
import { MockRedis, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const KEY = "b".repeat(64);
const SERVER_KEY = "a".repeat(32);

/** #628: OSRA was removed from a computer with an administrator's password. */
describe("#628 POST /v1/alerts/internal computer_removed", () => {
  beforeEach(() => {
    resetPrismaMock();
    process.env.INTERNAL_HMAC_SECRET = SERVER_KEY;
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockResolvedValue("OK");
    redis.publish.mockResolvedValue(1);
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null });
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", displayName: "Zayd", family: { timezone: "Asia/Dubai" } });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-1", createdAt: new Date(), ...data }));
    prismaMock.parent.findMany.mockResolvedValue([]);
    prismaMock.device.update.mockResolvedValue({});
  });

  const device = (names: Record<string, unknown>) => ({
    id: "mac-1", childId: "child-1", platform: "macos", status: "online", pairedAt: new Date(), setupCompletedAt: null,
    internalSecret: encryptSecret(KEY), ...names,
  });

  async function send(category: string, key = KEY, caller = "device:mac-1") {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const raw = JSON.stringify({
      childId: "child-1", deviceId: "mac-1", severity: "info", category,
      title: "SENT TITLE", body: "SENT BODY", dedupeKey: "SENT-KEY",
      metadata: { type: "computer_removed", model: "SENT MODEL" },
    });
    const res = await app.inject({
      method: "POST", url: "/v1/alerts/internal", payload: raw,
      headers: { "content-type": "application/json", ...signV2(key, raw, { caller }) },
    });
    await app.close();
    return res;
  }

  // Mutants: the computer's own words, name or key stored; a computer that stays "online" or is reported as silent later;
  // no alert for a computer without a model.
  it.each([
    [{ model: "Mac (Mac14,2)", displayName: null }, "Mac"],
    [{ model: "Mac (Mac14,2)", displayName: "Study (blue)" }, "Study (blue)"],
    [{ model: null, displayName: null }, null],
  ])("names the computer %j as %s and takes it offline", async (names, expected) => {
    prismaMock.device.findUnique.mockResolvedValue(device(names));
    const res = await send("tamper");
    expect(res.statusCode, res.body).toBe(201);
    const { alert } = res.json();
    expect(JSON.stringify(alert)).not.toContain("SENT");
    expect(alert).toMatchObject({
      title: "OSRA was removed from a computer", severity: "critical", dedupeKey: "computer_removed:mac-1",
      metadata: expected
        ? { type: "computer_removed", bodyKey: "alertBodyComputerRemoved", bodyParams: { model: expected } }
        : { type: "computer_removed", bodyKey: "alertBodyTamper" },
    });
    expect(alert.body).toContain(`OSRA was removed from ${expected ?? "the computer"} with an administrator's password.`);
    expect(prismaMock.device.update).toHaveBeenCalledWith({
      where: { id: "mac-1" },
      data: { status: "offline", protectionRemovedAt: expect.any(Date), protectionRemovedReason: "computer_removed" },
    });
  });

  // Mutant: the alert lost because the device's row could not be written.
  it("is stored although the device's row could not be written", async () => {
    prismaMock.device.findUnique.mockResolvedValue(device({ model: "Mac", displayName: null }));
    prismaMock.device.update.mockRejectedValue(new Error("busy"));
    expect((await send("tamper")).statusCode).toBe(201);
  });

  // Mutant: another category that takes a computer offline without the alert's words.
  it("is taken only as a tamper alert", async () => {
    prismaMock.device.findUnique.mockResolvedValue(device({ model: "Mac", displayName: null }));
    const res = await send("vpn_detected");
    expect(res.statusCode).toBe(400);
    expect(res.json()).toMatchObject({ error: "computer_removed_requires_tamper" });
    expect(prismaMock.device.update).not.toHaveBeenCalled();
  });

  // Mutant: anybody but the computer itself could say that OSRA was removed from it.
  it("is taken only from the computer itself", async () => {
    prismaMock.device.findUnique.mockResolvedValue(device({ model: "Mac", displayName: null }));
    const res = await send("tamper", SERVER_KEY, "ai-engine");
    expect(res.statusCode).toBe(403);
    expect(res.json()).toMatchObject({ error: "computer_removed_device_only" });
    expect(prismaMock.device.update).not.toHaveBeenCalled();
  });

  // Mutant: a phone that says a computer was removed, or a computer that is refused.
  it.each([["android", 400], ["ios", 400], ["windows", 201]])("from %s: %i", async (platform, status) => {
    prismaMock.device.findUnique.mockResolvedValue(device({ model: "Study", displayName: null, platform }));
    const res = await send("tamper");
    expect(res.statusCode).toBe(status);
    if (status === 400) {
      expect(res.json()).toMatchObject({ error: "computer_removed_computer_only" });
      expect(prismaMock.device.update).not.toHaveBeenCalled();
    }
  });

  // Mutants: an alert that a parent who switched notifications off never gets, or one dropped during a pause.
  it("rings for every parent, also during a pause", () => {
    expect(isCriticalPrefsBypassAlert({ category: "tamper", metadata: { type: "computer_removed" } })).toBe(true);
    expect(takenWhilePaused("computer_removed")).toBe(true);
  });
});
