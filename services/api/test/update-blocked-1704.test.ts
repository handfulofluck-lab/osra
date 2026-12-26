import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { FastifyInstance } from "fastify";
import { ALERT_BODY_KEYS } from "@familyshield/shared-types";
import { signV2 } from "../src/lib/internalAuth.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import {
  fullUpdateAttentionDedupeKey,
  runOutdatedFullUpdateCheck,
  updateBlockedDedupeKey,
  updateDeclinedDedupeKey,
  updateOverdueDedupeKey,
} from "../src/jobs/outdatedFullUpdate.js";
import { clearOpenUpdateBlockedAlertsForBuild } from "../src/lib/updateBlockedRecovery.js";
import { notifyParentsOfAlert } from "../src/lib/push/notify.js";
import { buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

/**
 * #1704: MIUI / OEM blocked Child Full auto-update recovery (`update_blocked` immediate parent
 * alert, 24 h backstop dedupe across both arrival orders & simultaneous delivery, and clearing
 * when telemetry reports the new build).
 *
 * Fail-first mutants caught:
 * - M1: Remove `"alertBodyUpdateBlocked"` from `ALERT_BODY_KEYS` or skip `isUpdateBlocked`
 *   canonicalization in `alerts.ts` -> canonicalization + dedupe test fails.
 * - M2: Give `updateBlockedDedupeKey` a separate namespace from `updateOverdueDedupeKey`
 *   (breaking the shared attention claim) -> reverse-order (overdue-then-blocked) and concurrent
 *   `P2002` arrival tests both fail (2 alerts / 2 pushes instead of 1).
 * - M3: Skip `type === "update_blocked"` or `reportedBuild < targetBuild` check in
 *   `clearOpenUpdateBlockedAlertsForBuild` -> build-report clearing test fails.
 */

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("../src/lib/push/notify.js", () => ({ notifyParentsOfAlert: vi.fn(async () => undefined) }));

describe("#1704 POST /v1/alerts/internal update_blocked", () => {
  let app: FastifyInstance;
  beforeEach(async () => {
    resetPrismaMock();
    process.env.INTERNAL_HMAC_SECRET = "update-blocked-test-fixture";
    app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue({
      id: "child-1",
      familyId: "fam-1",
      displayName: "Zayd",
      family: { timezone: "Asia/Dubai" },
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null });
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1",
      childId: "child-1",
      deviceKeyHash: null,
      revokedAt: null,
      pairedAt: new Date("2026-12-01T00:00:00.000Z"),
      setupCompletedAt: new Date("2026-12-01T00:10:00.000Z"),
    });
  });

  afterEach(async () => app.close());

  it("canonicalizes update_blocked with server-owned bodyKey and dedupes once per (device, targetBuild)", async () => {
    expect(ALERT_BODY_KEYS).toContain("alertBodyUpdateBlocked");

    const payload = {
      childId: "child-1",
      deviceId: "dev-1",
      severity: "critical",
      category: "update_declined",
      title: "RAW PKMSImpl error",
      body: "Spoofed client text",
      metadata: { type: "update_blocked", targetBuild: "1788", reason: "aborted" },
      dedupeKey: "arbitrary-client-key",
    };
    const raw = JSON.stringify(payload);
    const headers = {
      "content-type": "application/json",
      ...signV2(process.env.INTERNAL_HMAC_SECRET!, raw, { caller: "ai-engine" }),
    };

    let stored: Record<string, unknown> | null = null;
    prismaMock.alert.findFirst.mockImplementation(async () => stored);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      stored = { id: "alert-blk-1", ...data };
      return stored;
    });

    const first = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(first.statusCode).toBe(201);
    const alert = first.json().alert;
    expect(alert.category).toBe("update_declined");
    expect(alert.severity).toBe("warning");
    expect(alert.title).toBe("OSRA update needed on Zayd's phone");
    expect(alert.body).toBe(
      "The phone could not update OSRA Kids automatically. Open OSRA Kids on that phone and follow the update instructions.",
    );
    expect(alert.metadata).toMatchObject({
      type: "update_blocked",
      targetBuild: 1788,
      reason: "system_blocked",
      bodyKey: "alertBodyUpdateBlocked",
      bodyParams: { childName: "Zayd" },
    });
    expect(alert.dedupeKey).toBe(updateBlockedDedupeKey("dev-1", 1788));

    // Repeated MIUI pre-prompt failure for the same target build deduplicates onto the single row.
    const second = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(second.statusCode).toBe(200);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
  });

  // Mutant: overwrite a known blocked reason with system_blocked or retain the client text.
  it.each([
    ["notifications_blocked", "Notifications for OSRA Kids are off on that phone."],
    ["verification_refused", "Android blocked the OSRA Kids update during verification."],
  ])("keeps the %s reason and server-owned guidance", async (reason, bodyPrefix) => {
    const raw = JSON.stringify({
      childId: "child-1",
      deviceId: "dev-1",
      severity: "warning",
      category: "update_declined",
      title: "Spoofed title",
      body: "Spoofed client text",
      metadata: { type: "update_blocked", targetBuild: 1945, reason },
    });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-blk-reason", ...data,
    }));
    const response = await app.inject({
      method: "POST", url: "/v1/alerts/internal", payload: raw,
      headers: {
        "content-type": "application/json",
        ...signV2(process.env.INTERNAL_HMAC_SECRET!, raw, { caller: "ai-engine" }),
      },
    });
    expect(response.statusCode).toBe(201);
    expect(response.json().alert.metadata.reason).toBe(reason);
    expect(response.json().alert.body).toContain(bodyPrefix);
  });

  it("preserves update_declined classification unchanged for real declines", async () => {
    const payload = {
      childId: "child-1",
      deviceId: "dev-1",
      severity: "warning",
      category: "update_declined",
      title: "OSRA update not installed",
      body: "Fallback",
      metadata: { type: "update_declined", targetBuild: "1788", reason: "aborted" },
    };
    const raw = JSON.stringify(payload);
    const headers = {
      "content-type": "application/json",
      ...signV2(process.env.INTERNAL_HMAC_SECRET!, raw, { caller: "ai-engine" }),
    };
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-dec-1",
      ...data,
    }));

    const res = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(res.statusCode).toBe(201);
    const alert = res.json().alert;
    expect(alert.metadata).toMatchObject({
      type: "update_declined",
      bodyKey: "alertBodyUpdateDeclined",
    });
    expect(alert.dedupeKey).toBe(updateDeclinedDedupeKey("dev-1", 1788));
  });

  it("#1833 keeps a device-signed system refusal separate from an older decline for the same build", async () => {
    const deviceSecret = "fixture-device-signing-key";
    const declined = {
      id: "older-decline",
      deviceId: "dev-1",
      category: "update_declined",
      dedupeKey: updateDeclinedDedupeKey("dev-1", 1963),
      metadata: { type: "update_declined", bodyKey: "alertBodyUpdateDeclined" },
    };
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1",
      childId: "child-1",
      internalSecret: deviceSecret,
      revokedAt: null,
    });
    prismaMock.alert.findFirst.mockImplementation(async ({ where }) =>
      where.dedupeKey === declined.dedupeKey ? declined : null);
    prismaMock.alert.create.mockImplementation(async ({ data }) => ({
      id: "system-refusal",
      ...data,
    }));

    const raw = JSON.stringify({
      childId: "child-1",
      deviceId: "dev-1",
      severity: "warning",
      category: "update_declined",
      title: "OSRA update needed",
      body: "The phone could not install the update automatically.",
      metadata: { type: "update_blocked", targetBuild: "1963", reason: "system_blocked" },
      dedupeKey: "dev-1|update_blocked|1963",
    });
    const response = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", "x-device-id": "dev-1", ...signV2(deviceSecret, raw) },
      payload: raw,
    });

    // Mutant: canonicalize the blocked subtype through the declined branch. It reuses the old row.
    expect(response.statusCode).toBe(201);
    expect(response.json().alert).toMatchObject({
      id: "system-refusal",
      title: "OSRA update needed on Zayd's phone",
      body: "The phone could not update OSRA Kids automatically. Open OSRA Kids on that phone and follow the update instructions.",
      dedupeKey: updateBlockedDedupeKey("dev-1", 1963),
      metadata: { type: "update_blocked", bodyKey: "alertBodyUpdateBlocked", reason: "system_blocked", targetBuild: 1963 },
    });
  });
});

describe("#1704 outdatedFullUpdate backstop & version-report clearing", () => {
  let app: FastifyInstance;

  beforeEach(async () => {
    resetPrismaMock();
    vi.mocked(notifyParentsOfAlert).mockClear();
    process.env.INTERNAL_HMAC_SECRET = "update-blocked-test-fixture";
    app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue({
      id: "child-1",
      familyId: "fam-1",
      displayName: "Zayd",
      family: { timezone: "Asia/Dubai" },
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null });
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1",
      childId: "child-1",
      deviceKeyHash: null,
      revokedAt: null,
      pairedAt: new Date("2026-12-01T00:00:00.000Z"),
      setupCompletedAt: new Date("2026-12-01T00:10:00.000Z"),
    });
  });

  afterEach(async () => app.close());

  function mockOverdueDevice() {
    prismaMock.device.findMany.mockResolvedValue([
      {
        id: "dev-1",
        childId: "child-1",
        capabilities: {
          client: { app: "child-android", version: "0.2.0", build: 1688, flavour: "full" },
          grants: { install_updates: "granted" },
          features: { app_blocking: "ready" },
          pendingUpdate: { currentBuild: 1688, readyBuild: 1788, detectedAt: "2026-12-10T00:00:00.000Z" },
        },
        child: { familyId: "fam-1", displayName: "Zayd" },
      },
    ]);
  }

  function signedBlockedRequest() {
    const raw = JSON.stringify({
      childId: "child-1",
      deviceId: "dev-1",
      severity: "warning",
      category: "update_declined",
      title: "OSRA update needed",
      body: "Fallback",
      metadata: { type: "update_blocked", targetBuild: "1788", reason: "system_blocked" },
    });
    const headers = {
      "content-type": "application/json",
      ...signV2(process.env.INTERNAL_HMAC_SECRET!, raw, { caller: "ai-engine" }),
    };
    return { raw, headers };
  }

  it("rule 1 (blocked first, overdue later): does not raise a second alert or push for the same build", async () => {
    const now = new Date("2026-12-12T12:00:00.000Z");
    mockOverdueDevice();
    expect(updateBlockedDedupeKey("dev-1", 1788)).toBe(fullUpdateAttentionDedupeKey("dev-1", 1788));
    expect(updateOverdueDedupeKey("dev-1", 1788)).toBe(fullUpdateAttentionDedupeKey("dev-1", 1788));
    expect(updateDeclinedDedupeKey("dev-1", 1788)).not.toBe(fullUpdateAttentionDedupeKey("dev-1", 1788));

    const storedByKey = new Map<string, Record<string, unknown>>();
    prismaMock.alert.findFirst.mockImplementation(
      async (args: { where?: { dedupeKey?: string | { in?: string[] } } }) => {
        const dk = args?.where?.dedupeKey;
        if (typeof dk === "string") return storedByKey.get(dk) ?? null;
        for (const k of dk?.in ?? []) {
          const hit = storedByKey.get(k);
          if (hit) return hit;
        }
        return null;
      },
    );
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      const key = String(data.dedupeKey ?? "");
      if (storedByKey.has(key)) throw Object.assign(new Error("unique violation"), { code: "P2002" });
      const row = { id: `alert-${storedByKey.size + 1}`, ...data };
      storedByKey.set(key, row);
      return row;
    });

    const { raw, headers } = signedBlockedRequest();
    const first = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(first.statusCode).toBe(201);

    const raised = await runOutdatedFullUpdateCheck(now, {});
    expect(raised).toBe(0);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    expect(notifyParentsOfAlert).toHaveBeenCalledTimes(1);
  });

  it("rule 2 (overdue first, blocked later): late blocked report deduplicates with zero new alert or push", async () => {
    const now = new Date("2026-12-12T12:00:00.000Z");
    mockOverdueDevice();

    const storedByKey = new Map<string, Record<string, unknown>>();
    prismaMock.alert.findFirst.mockImplementation(
      async (args: { where?: { dedupeKey?: string | { in?: string[] } } }) => {
        const dk = args?.where?.dedupeKey;
        if (typeof dk === "string") return storedByKey.get(dk) ?? null;
        for (const k of dk?.in ?? []) {
          const hit = storedByKey.get(k);
          if (hit) return hit;
        }
        return null;
      },
    );
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      const key = String(data.dedupeKey ?? "");
      if (storedByKey.has(key)) throw Object.assign(new Error("unique violation"), { code: "P2002" });
      const row = { id: `alert-${storedByKey.size + 1}`, ...data };
      storedByKey.set(key, row);
      return row;
    });

    const raised = await runOutdatedFullUpdateCheck(now, {});
    expect(raised).toBe(1);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    expect(notifyParentsOfAlert).toHaveBeenCalledTimes(1);

    const { raw, headers } = signedBlockedRequest();
    const lateBlocked = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(lateBlocked.statusCode).toBe(200);
    expect(lateBlocked.json().alert.id).toBe("alert-1");
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    expect(notifyParentsOfAlert).toHaveBeenCalledTimes(1);
  });

  it("rule 3 (simultaneous arrival): shared DB unique claim settles concurrent overdue + blocked to one alert and one push", async () => {
    const now = new Date("2026-12-12T12:00:00.000Z");
    mockOverdueDevice();

    const storedByKey = new Map<string, Record<string, unknown>>();
    let preCreateBarrier = 0;
    prismaMock.alert.findFirst.mockImplementation(
      async (args: { where?: { dedupeKey?: string | { in?: string[] } } }) => {
        if (preCreateBarrier < 3) {
          preCreateBarrier += 1;
          return null;
        }
        const dk = args?.where?.dedupeKey;
        if (typeof dk === "string") return storedByKey.get(dk) ?? null;
        for (const k of dk?.in ?? []) {
          const hit = storedByKey.get(k);
          if (hit) return hit;
        }
        return null;
      },
    );
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      const key = String(data.dedupeKey ?? "");
      if (storedByKey.has(key)) throw Object.assign(new Error("unique violation"), { code: "P2002" });
      const row = { id: `alert-${storedByKey.size + 1}`, ...data };
      storedByKey.set(key, row);
      return row;
    });

    const { raw, headers } = signedBlockedRequest();
    const [blockedRes, overdueRaised] = await Promise.all([
      app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw }),
      runOutdatedFullUpdateCheck(now, {}),
    ]);

    expect(storedByKey.size).toBe(1);
    const createdByBlocked = blockedRes.statusCode === 201 ? 1 : 0;
    expect(createdByBlocked + overdueRaised).toBe(1);
    expect([200, 201]).toContain(blockedRes.statusCode);
    expect(notifyParentsOfAlert).toHaveBeenCalledTimes(1);
  });

  it("clears an open update_overdue alert once the phone runs that build, but not before", async () => {
    const now = new Date("2026-12-24T04:00:00.000Z");
    prismaMock.alert.findMany.mockResolvedValue([
      { id: "old-1788", metadata: { type: "update_overdue", installedBuild: 1719, targetBuild: 1788 } },
    ]);
    prismaMock.alert.update.mockResolvedValue({ id: "old-1788" });

    expect(await clearOpenUpdateBlockedAlertsForBuild("dev-1", 1787, now)).toBe(0);
    expect(prismaMock.alert.update).not.toHaveBeenCalled();
    expect(await clearOpenUpdateBlockedAlertsForBuild("dev-1", 1788, now)).toBe(1);
    expect(prismaMock.alert.update).toHaveBeenCalledWith(
      expect.objectContaining({
        where: { id: "old-1788" },
        data: expect.objectContaining({
          acknowledged: true,
          metadata: expect.objectContaining({ type: "update_overdue", resolvedByBuild: 1788 }),
        }),
      }),
    );
  });

  it("keeps an update_overdue alert open when its target build is missing or unreadable", async () => {
    prismaMock.alert.findMany.mockResolvedValue([
      { id: "ovd-missing", metadata: { type: "update_overdue" } },
      { id: "ovd-invalid", metadata: { type: "update_overdue", targetBuild: "invalid" } },
      { id: "blk-legacy", metadata: { type: "update_blocked" } },
    ]);
    prismaMock.alert.update.mockResolvedValue({ id: "blk-legacy" });

    expect(await clearOpenUpdateBlockedAlertsForBuild("dev-1", 1719)).toBe(1);
    expect(prismaMock.alert.update).toHaveBeenCalledTimes(1);
    expect(prismaMock.alert.update).toHaveBeenCalledWith(expect.objectContaining({ where: { id: "blk-legacy" } }));
  });

  it("clears only open update_blocked alerts whose targetBuild <= reportedBuild, leaving declines and newer targets open", async () => {
    const now = new Date("2026-12-12T04:00:00.000Z");
    prismaMock.alert.findMany.mockResolvedValue([
      { id: "blk-1788", metadata: { type: "update_blocked", targetBuild: 1788, reason: "system_blocked" } },
      { id: "blk-1800", metadata: { type: "update_blocked", targetBuild: 1800, reason: "system_blocked" } },
      { id: "dec-1788", metadata: { type: "update_declined", targetBuild: 1788, reason: "aborted" } },
    ]);
    const updated: Array<{ id: string; data: Record<string, unknown> }> = [];
    prismaMock.alert.update.mockImplementation(
      async ({ where, data }: { where: { id: string }; data: Record<string, unknown> }) => {
        updated.push({ id: where.id, data });
        return { id: where.id, ...data };
      },
    );

    const cleared = await clearOpenUpdateBlockedAlertsForBuild("dev-1", 1788, now);
    expect(cleared).toBe(1);
    expect(updated).toHaveLength(1);
    expect(updated[0].id).toBe("blk-1788");
    expect(updated[0].data).toMatchObject({
      acknowledged: true,
      metadata: {
        type: "update_blocked",
        targetBuild: 1788,
        resolvedByBuild: 1788,
        resolvedAt: now.toISOString(),
      },
    });
  });
});
