import { beforeEach, describe, expect, it, vi } from "vitest";
import { CapabilitiesSchema, parseCapabilities, setupFor, withStoredAlwaysOpen } from "../src/lib/capabilities.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * #1627: the iPhone reports how many apps a parent keeps always open, never which ones. Mutants: the phone's own time
 * stored; a repeated report moving the time; a change with the same count missed; a report without the field erasing
 * it; more than 20 accepted; another platform accepted.
 */

const DEVICE = { id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } };
const REV_A = "6f1c9a2e-0b7d-4c55-9a51-2f3c8e0d1a77";
const REV_B = "0d4b5c6a-7e8f-4a1b-9c2d-3e4f5a6b7c8d";
const BEFORE = "2026-12-20T08:00:00.000Z";
const NOW = new Date("2026-12-25T12:00:00.000Z");

function report(alwaysOpen?: unknown, overrides: Record<string, unknown> = {}) {
  return {
    client: { app: "child-ios", version: "0.1.0", build: 1, flavour: "testflight" },
    grants: { family_controls: "granted" },
    features: { app_blocking: "ready" },
    ...(alwaysOpen === undefined ? {} : { alwaysOpen }),
    ...overrides,
  };
}

const ok = (alwaysOpen: unknown, overrides: Record<string, unknown> = {}) =>
  parseCapabilities(report(alwaysOpen, overrides)).ok;

describe("always-open apps in the iPhone's report (#1627)", () => {
  beforeEach(() => resetPrismaMock());

  it("takes a count of at most 20 and nothing that names an app", () => {
    expect(ok({ apps: 0, revision: REV_A })).toBe(true);
    expect(ok({ apps: 20, revision: REV_A })).toBe(true);
    expect(ok({ apps: 21, revision: REV_A })).toBe(false);
    expect(ok({ apps: -1, revision: REV_A })).toBe(false);
    expect(ok({ apps: 1, revision: "1" })).toBe(false);
    expect(ok({ apps: 1, revision: REV_A, bundleIds: ["com.example"] })).toBe(false);
    const android = { client: { app: "child-android", version: "0.2.0", build: 2, flavour: "play" } };
    expect(ok({ apps: 1, revision: REV_A }, android)).toBe(false);
  });

  it("drops a time the phone sends", () => {
    const parsed = parseCapabilities(report({ apps: 1, revision: REV_A, changedAt: BEFORE }));
    expect(parsed.ok && parsed.value.alwaysOpen).toEqual({ apps: 1, revision: REV_A });
  });

  it("gives a new choice the server's time, and a repeated report keeps it", () => {
    const stored = report({ apps: 2, revision: REV_A, changedAt: BEFORE });
    const merge = (next: unknown, from: unknown = stored) =>
      withStoredAlwaysOpen(CapabilitiesSchema.parse(report(next)), from, NOW).alwaysOpen;
    expect(merge({ apps: 2, revision: REV_A })?.changedAt).toBe(BEFORE);
    expect(merge({ apps: 2, revision: REV_B })?.changedAt).toBe(NOW.toISOString());
    expect(merge({ apps: 1, revision: REV_A })?.changedAt).toBe(NOW.toISOString());
    expect(merge({ apps: 2, revision: REV_A }, null)?.changedAt).toBe(NOW.toISOString());
    expect(merge(undefined)).toEqual({ apps: 2, revision: REV_A, changedAt: BEFORE });
    expect(merge(undefined, null)).toBeUndefined();
  });

  it("shows the parent the count and the time, and nothing before the first choice", () => {
    const at = new Date(NOW.getTime() - 60_000);
    const setup = (capabilities: unknown) => setupFor({ capabilities, capabilitiesReportedAt: at }, NOW.getTime());
    expect(setup(report({ apps: 3, revision: REV_A, changedAt: BEFORE })).alwaysOpen).toEqual({ apps: 3, changedAt: BEFORE });
    expect(setup(report())).not.toHaveProperty("alwaysOpen");
  });

  it("an upload stores the server's time, also when the report carries profiles and groups", async () => {
    prismaMock.device.findUnique.mockImplementation(async (args: { select?: { capabilities?: boolean } }) =>
      args?.select?.capabilities ? { capabilities: report({ apps: 2, revision: REV_A, changedAt: BEFORE }) } : DEVICE,
    );
    prismaMock.device.update.mockResolvedValue(DEVICE);
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const post = async (alwaysOpen: unknown) => {
      const res = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: { capabilities: report(alwaysOpen, { profiles: { others: 0, kinds: [] }, groups: [] }) },
      });
      expect(res.statusCode).toBe(202);
      return prismaMock.device.update.mock.calls.at(-1)?.[0]?.data?.capabilities?.alwaysOpen;
    };
    expect(await post({ apps: 2, revision: REV_A })).toEqual({ apps: 2, revision: REV_A, changedAt: BEFORE });
    const changed = await post({ apps: 5, revision: REV_B });
    expect(changed).toMatchObject({ apps: 5, revision: REV_B });
    expect(Math.abs(Date.parse(changed.changedAt) - Date.now())).toBeLessThan(60_000);
  });
});
