import { beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/realtime/gateway.js", () => ({
  publishFamilyEvent: vi.fn(async () => undefined),
}));

import { publishFamilyEvent } from "../src/realtime/gateway.js";
import { alertsRoutes } from "../src/routes/alerts.js";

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
    prismaMock.alert.update.mockResolvedValue({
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
});
