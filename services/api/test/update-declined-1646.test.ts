import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { FastifyInstance } from "fastify";
import { ALERT_BODY_KEYS } from "@familyshield/shared-types";
import { signV2 } from "../src/lib/internalAuth.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { parseCapabilities, setupFor } from "../src/lib/capabilities.js";
import { NOTIFICATION_CATEGORIES } from "../src/lib/notificationLevels.js";
import {
  findOverdueFullUpdate,
  OUTDATED_UPDATE_BACKSTOP_MS,
  runOutdatedFullUpdateCheck,
  updateDeclinedDedupeKey,
  updateOverdueDedupeKey,
} from "../src/jobs/outdatedFullUpdate.js";
import { buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

/**
 * #1646: Child Full Play Protect update alerts (`update_declined` immediate + 24h old-version backstop)
 * and `pendingUpdate` capability validation/projection.
 *
 * Mutants caught:
 * - M1: Remove `"update_declined"` from `InternalAlertSchema` or skip server canonicalization ->
 *   immediate alert test fails.
 * - M2: Drop `readyBuild > currentBuild` check or Full-only guard in `CapabilitiesSchema` ->
 *   capability validation tests fail.
 * - M3: Skip 24h threshold check or existing-declined dedupe check in `runOutdatedFullUpdateCheck` ->
 *   backstop tests fail.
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

function fullCapabilities(overrides: Record<string, unknown> = {}) {
  return {
    client: { app: "child-android", version: "0.2.0", build: 1688, flavour: "full" },
    grants: { install_updates: "granted" },
    features: { app_blocking: "ready" },
    ...overrides,
  };
}

describe("#1646 capabilities pendingUpdate", () => {
  it("accepts and projects pendingUpdate for Full Android builds and rejects Play or non-newer builds", () => {
    const valid = parseCapabilities(
      fullCapabilities({
        pendingUpdate: { currentBuild: 1688, readyBuild: 1719, detectedAt: "2026-12-10T00:00:00.000Z" },
      }),
      "android",
    );
    expect(valid.ok).toBe(true);
    if (!valid.ok) return;

    const setup = setupFor(
      { capabilities: valid.value, capabilitiesReportedAt: "2026-12-11T00:00:00.000Z" },
      Date.parse("2026-12-11T00:05:00.000Z"),
      {},
    );
    expect(setup.pendingUpdate).toEqual({
      currentBuild: 1688,
      readyBuild: 1719,
      detectedAt: "2026-12-10T00:00:00.000Z",
    });

    const playRejected = parseCapabilities(
      fullCapabilities({
        client: { app: "child-android", version: "0.2.0", build: 1688, flavour: "play" },
        grants: {},
        pendingUpdate: { currentBuild: 1688, readyBuild: 1719 },
      }),
      "android",
    );
    expect(playRejected.ok).toBe(false);

    const notNewer = parseCapabilities(
      fullCapabilities({
        pendingUpdate: { currentBuild: 1719, readyBuild: 1719 },
      }),
      "android",
    );
    expect(notNewer.ok).toBe(false);
  });

  it("merges FULL_ANDROID_LATEST_BUILD env so offline phones still show waiting updates", () => {
    const setup = setupFor(
      { capabilities: fullCapabilities(), capabilitiesReportedAt: "2026-12-11T00:00:00.000Z" },
      Date.parse("2026-12-11T00:05:00.000Z"),
      {
        FULL_ANDROID_LATEST_BUILD: "1719",
        FULL_ANDROID_LATEST_RELEASED_AT: "2026-12-09T12:00:00.000Z",
      },
    );
    expect(setup.pendingUpdate).toEqual({
      currentBuild: 1688,
      readyBuild: 1719,
      detectedAt: "2026-12-09T12:00:00.000Z",
    });
  });
});

describe("#1646 POST /v1/alerts/internal update_declined", () => {
  let app: FastifyInstance;

  const SECRET = "test-internal-secret-1646";

  beforeEach(async () => {
    resetPrismaMock();
    process.env.INTERNAL_HMAC_SECRET = SECRET;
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

  it("canonicalizes update_declined with server-owned bodyKey and enforces one-alert-per-version dedupe", async () => {
    expect(ALERT_BODY_KEYS).toContain("alertBodyUpdateDeclined");
    expect(ALERT_BODY_KEYS).toContain("alertBodyUpdateOverdue");
    expect(NOTIFICATION_CATEGORIES).toContain("update_declined");

    const payload = {
      childId: "child-1",
      deviceId: "dev-1",
      severity: "critical",
      category: "update_declined",
      title: "RAW STATUS_FAILURE_ABORTED",
      body: "Client spoofed text STATUS_FAILURE_BLOCKED",
      metadata: { targetBuild: "1719", reason: "blocked", bodyKey: "spoofed" },
      dedupeKey: "client-supplied-key",
    };
    const raw = JSON.stringify(payload);
    const headers = {
      "content-type": "application/json",
      ...signV2(SECRET, raw, { caller: "ai-engine" }),
    };

    let storedAlert: Record<string, unknown> | null = null;
    prismaMock.alert.findFirst.mockImplementation(async () => storedAlert);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      storedAlert = { id: "alert-upd-1", ...data };
      return storedAlert;
    });

    const first = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(first.statusCode).toBe(201);
    const firstAlert = first.json().alert;
    expect(firstAlert.category).toBe("update_declined");
    expect(firstAlert.severity).toBe("warning");
    expect(firstAlert.title).toBe("OSRA update not installed");
    expect(firstAlert.body).toContain("Zayd didn't install the OSRA update");
    expect(firstAlert.body).not.toContain("STATUS_FAILURE");
    expect(firstAlert.metadata).toMatchObject({
      type: "update_declined",
      targetBuild: 1719,
      reason: "blocked",
      bodyKey: "alertBodyUpdateDeclined",
      bodyParams: { childName: "Zayd" },
    });
    expect(firstAlert.dedupeKey).toBe(updateDeclinedDedupeKey("dev-1", 1719));

    const second = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(second.statusCode).toBe(200);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
  });
});

describe("#1646 24h outdated Full update backstop job", () => {
  beforeEach(() => resetPrismaMock());

  it("only flags Full Android devices behind for >= 24h", () => {
    const detectedAt = "2026-12-10T00:00:00.000Z";
    const caps = fullCapabilities({
      pendingUpdate: { currentBuild: 1688, readyBuild: 1719, detectedAt },
    });
    const justUnder = new Date(Date.parse(detectedAt) + OUTDATED_UPDATE_BACKSTOP_MS - 1_000);
    expect(findOverdueFullUpdate(caps, justUnder, {})).toBeNull();

    const at24h = new Date(Date.parse(detectedAt) + OUTDATED_UPDATE_BACKSTOP_MS);
    expect(findOverdueFullUpdate(caps, at24h, {})).toEqual({
      currentBuild: 1688,
      readyBuild: 1719,
      overdueSince: new Date(detectedAt),
    });
  });

  it("raises one alertBodyUpdateOverdue alert after 24h and skips if already alerted for that version", async () => {
    const detectedAt = "2026-12-09T00:00:00.000Z";
    prismaMock.device.findMany.mockResolvedValue([
      {
        id: "dev-1",
        childId: "child-1",
        capabilities: fullCapabilities({
          pendingUpdate: { currentBuild: 1688, readyBuild: 1719, detectedAt },
        }),
        child: { familyId: "fam-1", displayName: "Zayd" },
      },
    ]);
    prismaMock.alert.findFirst.mockResolvedValueOnce(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-overdue-1",
      ...data,
    }));

    const raised = await runOutdatedFullUpdateCheck(new Date("2026-12-10T01:00:00.000Z"), {});
    expect(raised).toBe(1);
    const created = prismaMock.alert.create.mock.calls[0][0].data as Record<string, unknown>;
    expect(created.category).toBe("update_declined");
    expect(created.dedupeKey).toBe(updateOverdueDedupeKey("dev-1", 1719));
    expect(created.metadata).toMatchObject({
      type: "update_overdue",
      installedBuild: 1688,
      targetBuild: 1719,
      bodyKey: "alertBodyUpdateOverdue",
      bodyParams: { childName: "Zayd" },
    });

    // If a declined or overdue alert already exists for build 1719, do not alert again.
    prismaMock.alert.findFirst.mockResolvedValueOnce({ id: "existing-declined-1719" });
    const secondRun = await runOutdatedFullUpdateCheck(new Date("2026-12-10T02:00:00.000Z"), {});
    expect(secondRun).toBe(0);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
  });
});
