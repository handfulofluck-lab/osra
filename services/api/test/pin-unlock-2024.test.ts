import { beforeEach, describe, expect, it, vi } from "vitest";
import { alertsRoutes } from "../src/routes/alerts.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { signV2 } from "../src/lib/internalAuth.js";
import { getRedis } from "../src/redis.js";
import { recordPinUnlock } from "../src/lib/pinUnlock.js";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("../src/lib/pinUnlock.js", async (original) => ({
  ...(await original<typeof import("../src/lib/pinUnlock.js")>()),
  recordPinUnlock: vi.fn(async () => ({ deduplicated: false })),
}));

const DEVICE = { id: "dev-1", childId: "child-1", child: { familyId: "fam-1", displayName: "Alex" } };
const INTERNAL_TEST_HMAC = "a".repeat(32);
const ID = "6f1c0a52-3a5e-4c1f-9b1e-0d6f1c0a5231";

/** #2024: what the server does with the report is in `pin-unlock-2024-db.test.ts`. */
describe("POST /v1/devices/:id/pin-unlock", () => {
  beforeEach(() => {
    resetPrismaMock();
    vi.mocked(recordPinUnlock).mockClear();
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    process.env.INTERNAL_HMAC_SECRET = INTERNAL_TEST_HMAC;
    (getRedis() as unknown as MockRedis).set.mockResolvedValue("OK");
  });

  const post = async (payload: object, header?: (app: Awaited<ReturnType<typeof buildApp>>) => Record<string, string>) => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const res = await app.inject({
      method: "POST", url: "/v1/devices/dev-1/pin-unlock", headers: (header ?? deviceHeader)(app), payload,
    });
    await app.close();
    return res.statusCode;
  };

  it("takes the report with and without the waited time", async () => {
    expect(await post({ id: ID, waitedMs: 1200 })).toBe(204);
    expect(await post({ id: ID })).toBe(204);
    expect(vi.mocked(recordPinUnlock).mock.calls.map((c) => c[1])).toEqual([{ id: ID, waitedMs: 1200 }, { id: ID }]);
  });

  it("refuses a broken report for good", async () => {
    for (const body of [{}, { id: "x" }, { id: ID, waitedMs: -1 }, { id: ID, waitedMs: 1.5 }, { id: ID, waitedMs: 1e15 }]) {
      expect(await post(body), JSON.stringify(body)).toBe(400);
    }
    expect(recordPinUnlock).not.toHaveBeenCalled();
  });

  /** Mutant: drop a guard -> a parent token or a sibling's phone could write "unlocked" for this one. */
  it("accepts only the phone itself", async () => {
    expect(await post({ id: ID }, (app) => authHeader(app))).toBe(403);
    expect(await post({ id: ID }, (app) => deviceHeader(app, { deviceId: "dev-2", childId: "child-1", familyId: "fam-1" }))).toBe(403);
    expect(recordPinUnlock).not.toHaveBeenCalled();
  });

  it("nobody writes this alert through the alerts route", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const rawBody = JSON.stringify({
      childId: "child-1", severity: "warning", category: "tamper", title: "t", body: "b", metadata: { type: "unlocked_by_parent_pin" },
    });
    const res = await app.inject({
      method: "POST", url: "/v1/alerts/internal", payload: rawBody,
      headers: { "content-type": "application/json", ...signV2(INTERNAL_TEST_HMAC, rawBody, { caller: "ai-engine" }) },
    });
    expect(res.statusCode, res.body).toBe(403);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    await app.close();
  });
});
