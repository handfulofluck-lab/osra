import { beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

// Match the social-window harness so session checks never depend on local Redis.
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/realtime/gateway.js", () => ({
  publishFamilyEvent: vi.fn(async () => undefined),
}));

import { publishFamilyEvent } from "../src/realtime/gateway.js";
import { alertsRoutes } from "../src/routes/alerts.js";

/** #1562: the generic ack is an atomic transition then a re-read; requireFamily's lookup includes `child`. */
function mockAckedRow(acked: unknown) {
  const before = prismaMock.alert.findUnique.getMockImplementation();
  prismaMock.alert.findUnique.mockImplementation((async (args: { include?: { child?: boolean } }) =>
    args?.include?.child ? before?.(args as never) : acked) as never);
}


/**
 * #1515 / #1292: acknowledging a non-SOS safety alert broadcasts a family-scoped
 * `alert_acknowledged` event once (so a second parent already on Home clears the card live),
 * replays stay silent, and SOS alerts keep their single `sos_dismissed` broadcast unchanged.
 *
 * Mutant: omit the `alert_acknowledged` publish branch in `services/api/src/routes/alerts.ts`
 * -> the first assertion fails (`publishFamilyEvent` called 0 times).
 */
describe("POST /v1/alerts/:id/ack realtime broadcast (#1515)", () => {
  beforeEach(() => {
    resetPrismaMock();
    vi.mocked(publishFamilyEvent).mockClear();
  });

  const social = {
    id: "grouped", childId: "child-1", child: { familyId: "fam-1" },
    category: "social_concern", acknowledged: false, heldDuringSetup: false,
    attemptCount: 2, metadata: { flaggedCount: 2, reviewedFlaggedCount: 1 },
  };

  // #1905: the family read still sees two lines. The third arrives before the SQL write.
  // Mutant: omit the predicate or bind the live count instead of the rendered count.
  it.each(["social_concern", "gaming_chat"])("#1905 stale %s review never clears the new line", async (category) => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    try {
      prismaMock.alert.findUnique.mockResolvedValue({ ...social, category });
      mockAckedRow({ ...social, category, attemptCount: 3,
        metadata: { flaggedCount: 3, reviewedFlaggedCount: 1 } });
      prismaMock.$executeRaw.mockResolvedValue(0);
      const res = await app.inject({
        method: "POST", url: "/v1/alerts/grouped/ack", headers: authHeader(app, "fam-1"),
        payload: { seenCount: 2 },
      });
      expect(res.statusCode).toBe(409);
      expect(res.json()).toMatchObject({ error: "alert_changed", alert: {
        acknowledged: false, attemptCount: 3, metadata: { reviewedFlaggedCount: 1 },
      } });
      const [sql, id, seenCount] = prismaMock.$executeRaw.mock.calls[0]!;
      expect((sql as TemplateStringsArray).join("?")).toMatch(/WHERE[^;]+"attemptCount" = COALESCE\(\?::integer, "attemptCount"\)/);
      expect([id, seenCount]).toEqual(["grouped", 2]);
      expect(publishFamilyEvent).not.toHaveBeenCalled();
    } finally {
      await app.close();
    }
  });

  it("#1905 exact review updates once and replay remains idempotent", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    try {
      const reviewed = { ...social, acknowledged: true, metadata: { flaggedCount: 2, reviewedFlaggedCount: 2 } };
      prismaMock.alert.findUnique.mockResolvedValueOnce(social).mockResolvedValue(reviewed);
      prismaMock.$executeRaw.mockResolvedValueOnce(1);
      for (let i = 0; i < 2; i++) {
        const res = await app.inject({
          method: "POST", url: "/v1/alerts/grouped/ack", headers: authHeader(app, "fam-1"),
          payload: { seenCount: 2 },
        });
        expect(res.statusCode).toBe(200);
        expect(res.json().alert.acknowledged).toBe(true);
      }
      expect(prismaMock.$executeRaw).toHaveBeenCalledTimes(1);
      expect(publishFamilyEvent).toHaveBeenCalledTimes(1);
    } finally {
      await app.close();
    }
  });

  it("#1905 does not publish a stale clearance when ingest reopens just after a successful write", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    try {
      prismaMock.alert.findUnique.mockResolvedValue(social);
      mockAckedRow({ ...social, attemptCount: 3, metadata: { flaggedCount: 3, reviewedFlaggedCount: 2 } });
      prismaMock.$executeRaw.mockResolvedValueOnce(1);
      const res = await app.inject({
        method: "POST", url: "/v1/alerts/grouped/ack", headers: authHeader(app, "fam-1"),
        payload: { seenCount: 2 },
      });
      expect(res.statusCode).toBe(409);
      expect(res.json().alert).toMatchObject({ acknowledged: false, attemptCount: 3 });
      expect(publishFamilyEvent).not.toHaveBeenCalled();
    } finally {
      await app.close();
    }
  });

  it("#1905 a malformed version never becomes an unconditional ack", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    try {
      prismaMock.alert.findUnique.mockResolvedValue(social);
      for (const seenCount of [null, 0, -1, 2.2, "2", 2147483648]) {
        const res = await app.inject({
          method: "POST", url: "/v1/alerts/grouped/ack", headers: authHeader(app, "fam-1"),
          payload: { seenCount },
        });
        expect(res.statusCode).toBe(400);
      }
      expect(prismaMock.$executeRaw).not.toHaveBeenCalled();
      expect(publishFamilyEvent).not.toHaveBeenCalled();
    } finally {
      await app.close();
    }
  });

  it("broadcasts alert_acknowledged once for non-SOS ack and skips broadcast on replay", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");

    prismaMock.alert.findUnique.mockResolvedValue({
      id: "tamper-1",
      childId: "child-1",
      category: "tamper",
      acknowledged: false,
      heldDuringSetup: false,
      metadata: { type: "location_disabled" },
      child: { familyId: "fam-1" },
    });
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    mockAckedRow({
      id: "tamper-1",
      childId: "child-1",
      category: "tamper",
      acknowledged: true,
    });

    const first = await app.inject({
      method: "POST",
      url: "/v1/alerts/tamper-1/ack",
      headers: authHeader(app, "fam-1"),
    });
    expect(first.statusCode).toBe(200);
    expect(publishFamilyEvent).toHaveBeenCalledTimes(1);
    expect(publishFamilyEvent).toHaveBeenCalledWith(
      "fam-1",
      expect.objectContaining({
        type: "alert_acknowledged",
        payload: { alertId: "tamper-1", childId: "child-1", category: "tamper" },
      }),
    );

    // Replay when already acknowledged: 200 idempotent, zero duplicate broadcast.
    vi.mocked(publishFamilyEvent).mockClear();
    prismaMock.alert.findUnique.mockResolvedValue({
      id: "tamper-1",
      childId: "child-1",
      category: "tamper",
      acknowledged: true,
      heldDuringSetup: false,
      metadata: { type: "location_disabled" },
      child: { familyId: "fam-1" },
    });

    const replay = await app.inject({
      method: "POST",
      url: "/v1/alerts/tamper-1/ack",
      headers: authHeader(app, "fam-1"),
    });
    expect(replay.statusCode).toBe(200);
    expect(publishFamilyEvent).not.toHaveBeenCalled();

    await app.close();
  });
  it("two parents acking at once publish alert_acknowledged once, and both get the reviewed row (#1562)", async () => {
    // Mutant: an unconditional update + broadcast in the generic branch publishes twice here.
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const unacked = {
      id: "tamper-2", childId: "child-1", category: "tamper", acknowledged: false, heldDuringSetup: false,
      metadata: { type: "location_disabled" }, child: { familyId: "fam-1" },
    };
    prismaMock.alert.findUnique.mockResolvedValue(unacked);
    mockAckedRow({ id: "tamper-2", childId: "child-1", category: "tamper", acknowledged: true });
    // Both requests read the alert as unacknowledged; only the first atomic transition wins.
    prismaMock.alert.updateMany.mockResolvedValueOnce({ count: 1 }).mockResolvedValueOnce({ count: 0 });
    vi.mocked(publishFamilyEvent).mockClear();

    const [a, b] = await Promise.all([
      app.inject({ method: "POST", url: "/v1/alerts/tamper-2/ack", headers: authHeader(app, "fam-1") }),
      app.inject({ method: "POST", url: "/v1/alerts/tamper-2/ack", headers: authHeader(app, "fam-1", "parent-2") }),
    ]);
    expect(a.statusCode).toBe(200);
    expect(b.statusCode).toBe(200);
    expect(a.json().alert.acknowledged).toBe(true);
    expect(b.json().alert.acknowledged).toBe(true);
    expect(prismaMock.alert.updateMany).toHaveBeenCalledTimes(2);
    expect(publishFamilyEvent).toHaveBeenCalledTimes(1);
    await app.close();
  });
});
