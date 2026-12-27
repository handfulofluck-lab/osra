import { beforeEach, describe, expect, it, vi } from "vitest";
import { alertsRoutes } from "../src/routes/alerts.js";
import { lockScreenAlertText } from "../src/lib/lockScreenAlert.js";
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

/**
 * #628: the alert of a computer that could not show the lock screen.
 *
 * Mutants: the computer's own words or name stored; "Mac (Mac14,2)" in the sentence; the parent's own name with
 * its brackets cut; no alert at all for a computer without a model.
 */
describe("#628 POST /v1/alerts/internal lock_screen_missing", () => {
  beforeEach(() => {
    resetPrismaMock();
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockResolvedValue("OK");
    redis.publish.mockResolvedValue(1);
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null });
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", displayName: "Zayd", family: { timezone: "Asia/Dubai" } });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-1", createdAt: new Date(), ...data }));
    prismaMock.parent.findMany.mockResolvedValue([]);
  });

  it.each([
    [{ model: "Mac (Mac14,2)", displayName: null }, "Mac"],
    [{ model: "Mac (Mac14,2)", displayName: "Study (blue)" }, "Study (blue)"],
    [{ model: null, displayName: null }, null],
  ])("names the paired computer %j as %s", async (names, expected) => {
    prismaMock.device.findUnique.mockResolvedValue({
      id: "mac-1", childId: "child-1", platform: "macos", status: "online", pairedAt: new Date(), setupCompletedAt: null,
      internalSecret: encryptSecret(KEY), ...names,
    });
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const raw = JSON.stringify({
      childId: "child-1", deviceId: "mac-1", severity: "critical", category: "tamper",
      title: "SENT TITLE", body: "SENT BODY", dedupeKey: "lock_screen_missing:mac-1:lock:1",
      metadata: { type: "lock_screen_missing", model: "SENT MODEL", missingAt: "SENT TIME", waitedMs: "0" },
    });
    const res = await app.inject({
      method: "POST", url: "/v1/alerts/internal", payload: raw,
      headers: { "content-type": "application/json", ...signV2(KEY, raw, { caller: "device:mac-1" }) },
    });
    expect(res.statusCode, res.body).toBe(201);
    const { alert } = res.json();
    expect(JSON.stringify(alert)).not.toContain("SENT");
    expect(alert).toMatchObject({
      title: "The lock screen isn't showing", severity: "warning", dedupeKey: "lock_screen_missing:mac-1:lock:1",
      metadata: expected
        ? { type: "lock_screen_missing", bodyKey: "alertBodyLockScreenMissing", bodyParams: { model: expected } }
        : { type: "lock_screen_missing", bodyKey: "alertBodyTamper" },
    });
    expect(alert.body).toContain(` on ${expected ?? "the computer"} right now`);
    await app.close();
  });

  // Mutants: "right now" for an alert that waited for hours; ten minutes counted as now; a time after a restart or
  // from a wait longer than a day; a computer without a name told nothing or given a key it has no words for.
  it.each([
    ["599999", "alertBodyLockScreenMissing", null],
    ["600000", "alertBodyLockScreenMissingAt", "2027-01-01T17:50:00.000Z"],
    ["86400000", "alertBodyLockScreenMissingAt", "2026-12-31T18:00:00.000Z"],
    ["86400001", "alertBodyLockScreenWasMissing", null],
    ["-1", "alertBodyLockScreenWasMissing", null],
    [undefined, "alertBodyLockScreenWasMissing", null],
  ])("after a wait of %s the words are %s", (waitedMs, bodyKey, missingAt) => {
    const now = Date.parse("2027-01-01T18:00:00.000Z");
    const text = lockScreenAlertText("Study", waitedMs, now);
    expect(text).toMatchObject({ bodyKey, params: { model: "Study", ...(missingAt ? { missingAt } : {}) } });
    expect(Object.keys(text.params ?? {})).toHaveLength(missingAt ? 2 : 1);
    expect(text.body).toContain(bodyKey === "alertBodyLockScreenMissing" ? "Study right now" : "Study for at least two minutes.");
    const unnamed = lockScreenAlertText("", waitedMs, now);
    expect(unnamed.bodyKey).toBeUndefined();
    expect(unnamed.body).toContain("on the computer");
  });
});
