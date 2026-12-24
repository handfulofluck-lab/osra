import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { FastifyInstance } from "fastify";
import { MockRedis, authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

import { filterAgentRules } from "../src/lib/ruleSync.js";
import { alertsRoutes } from "../src/routes/alerts.js";

const CHILD_ID = "child-1";
const FAMILY_ID = "fam-1";
const NOW = new Date("2026-12-03T07:45:00.000Z");

describe("#1295 explicit request reply projection and wake", () => {
  const apps: FastifyInstance[] = [];

  beforeEach(() => {
    resetPrismaMock();
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(NOW);
  });

  afterEach(async () => {
    await Promise.all(apps.splice(0).map((app) => app.close()));
    vi.useRealTimers();
  });

  it("projects recent explicit access and time request decisions for the child agent and omits when empty", async () => {
    // Mutant: always include empty recentRequestDecisions or include stale/unresolved rows.
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: FAMILY_ID });
    prismaMock.parent.findMany.mockResolvedValue([]);
    prismaMock.alert.findMany.mockResolvedValue([]);

    const emptyProjected = await filterAgentRules(CHILD_ID, { childId: CHILD_ID });
    expect(emptyProjected).toEqual({
      childId: CHILD_ID, parentCall: { contacts: [] }, adultNames: [], suggestiveSiteAlerts: false, incomingPreviewsEnabled: false, incomingPreviewsVersion: 0,
        service: "running", serviceVersion: 0,
    });
    expect(emptyProjected).not.toHaveProperty("recentRequestDecisions");

    prismaMock.alert.findMany.mockResolvedValue([
      {
        metadata: { requestType: "access", packageId: "com.game.app", requestId: "req-1" },
        accessRequestResolution: { action: "kept_blocked", resolvedAt: new Date(NOW.getTime() - 60_000) },
        timeRequestResolution: null,
      },
      {
        metadata: { requestType: "time", minutes: "15" },
        accessRequestResolution: null,
        timeRequestResolution: { action: "decline", minutes: null, resolvedAt: new Date(NOW.getTime() - 30_000) },
      },
      {
        // Older than 2h cutoff: must be excluded.
        metadata: { requestType: "access", packageId: "com.old.app", requestId: "req-old" },
        accessRequestResolution: { action: "kept_blocked", resolvedAt: new Date(NOW.getTime() - 3 * 3600 * 1000) },
        timeRequestResolution: null,
      },
    ]);

    const projected = await filterAgentRules(CHILD_ID, { childId: CHILD_ID }) as Record<string, unknown>;
    expect(projected.recentRequestDecisions).toEqual([
      {
        requestType: "access",
        decision: "kept_blocked",
        packageId: "com.game.app",
        requestId: "req-1",
        resolvedAt: new Date(NOW.getTime() - 60_000).toISOString(),
      },
      {
        requestType: "time",
        decision: "decline",
        resolvedAt: new Date(NOW.getTime() - 30_000).toISOString(),
      },
    ]);
  });

  it("records kept_blocked and wakes paired devices when an unacknowledged app access request is acked", async () => {
    // Mutant: skip accessRequestResolution.create or skip rules_updated wake on /ack.
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    apps.push(app);
    const alertRow = {
      id: "alert-access-1",
      childId: CHILD_ID,
      category: "app_blocked",
      title: "Access requested",
      metadata: { requestType: "access", packageId: "com.game.app", requestId: "req-1" },
      acknowledged: false,
      heldDuringSetup: false,
      accessRequestResolution: null,
      child: { familyId: FAMILY_ID },
    };
    prismaMock.alert.findUnique
      .mockResolvedValueOnce(alertRow)
      .mockResolvedValueOnce({ ...alertRow, acknowledged: true });
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: FAMILY_ID, displayName: "Sarah", role: "owner", permissions: [] });
    prismaMock.accessRequestResolution.create.mockResolvedValue({ alertId: alertRow.id, action: "kept_blocked" });
    prismaMock.ruleSet.findUnique.mockResolvedValue(null);
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: FAMILY_ID });
    prismaMock.parent.findMany.mockResolvedValue([]);
    prismaMock.alert.findMany.mockResolvedValue([]);
    prismaMock.device.findMany.mockResolvedValue([{ id: "dev-1" }]);
    prismaMock.deviceCommand.findFirst.mockResolvedValue(null);
    prismaMock.deviceCommand.create.mockResolvedValue({
      id: "cmd-1",
      deviceId: "dev-1",
      type: "rules_updated",
      payload: { reason: "access_request_denied" },
      status: "pending",
      createdAt: NOW,
      expiresAt: new Date(NOW.getTime() + 3600_000),
      attempts: 0,
    });

    const res = await app.inject({
      method: "POST",
      url: `/v1/alerts/${alertRow.id}/ack`,
      headers: authHeader(app, FAMILY_ID, "parent-1"),
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.accessRequestResolution.create).toHaveBeenCalledWith(expect.objectContaining({
      data: expect.objectContaining({
        alertId: alertRow.id,
        action: "kept_blocked",
        actorName: "Sarah",
        actorParentId: "parent-1",
      }),
    }));
    // Flush fire-and-forget notifyDevicesForRequestDecision microtasks.
    await vi.waitFor(() => {
      expect(prismaMock.deviceCommand.create).toHaveBeenCalledWith(expect.objectContaining({
        data: expect.objectContaining({
          deviceId: "dev-1",
          type: "rules_updated",
          payload: expect.objectContaining({ reason: "access_request_denied" }),
        }),
      }));
    });
  });

  it("does not record kept_blocked on idempotent ack replay after an Allow already acknowledged the request", async () => {
    // Mutant: omit the target.acknowledged === true guard so Allow followed by /ack overwrites with kept_blocked.
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    apps.push(app);
    prismaMock.alert.findUnique.mockResolvedValue({
      id: "alert-allowed-1",
      childId: CHILD_ID,
      category: "app_blocked",
      title: "Access requested",
      metadata: { requestType: "access", packageId: "com.game.app", requestId: "req-2" },
      acknowledged: true,
      heldDuringSetup: false,
      accessRequestResolution: { action: "allowed", actorName: "Sarah", resolvedAt: NOW },
      child: { familyId: FAMILY_ID },
    });

    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/alert-allowed-1/ack",
      headers: authHeader(app, FAMILY_ID, "parent-1"),
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.accessRequestResolution.create).not.toHaveBeenCalled();
    expect(prismaMock.deviceCommand.create).not.toHaveBeenCalled();
  });
});
