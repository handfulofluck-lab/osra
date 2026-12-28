import { beforeEach, describe, expect, it, vi } from "vitest";
import { callAndTextListOpen } from "../src/lib/marketGate.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

const DEVICE = { id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } };
const family = (region: string, timezone = "UTC", timezoneSource = "default") => ({ region, timezone, timezoneSource });
const CALL = { type: "call", payload: { number: "+10000000250", durationSec: 9, direction: "incoming" } };
const SMS = { type: "sms", payload: { number: "+10000000252", bodyPreview: "synthetic words" } };
const LOCK = { type: "lock_period", payload: { attempts: 1 } };

/**
 * OSRA Kids Full: no call and no text message of a family in the United States is stored.
 *
 * Mutants:
 * - Leave the check out of the route -> the US rows are stored.
 * - Refuse the whole batch -> the lock row is lost.
 * - Close every country -> the UAE family loses its rows.
 * - Ask the region only -> a US time zone on an "OTHER" family stays open.
 * - Treat a family that cannot be read as open -> the last row of the table fails.
 */
describe("calls and text messages are closed in the United States", () => {
  beforeEach(() => resetPrismaMock());

  it.each([
    ["US region", family("US"), false],
    ["US region with another zone", family("US", "Asia/Dubai", "device"), false],
    ["US zone on an OTHER family", family("OTHER", "America/New_York", "device"), false],
    ["US zone set by the parent", family("OTHER", "America/Chicago", "parent"), false],
    ["United Arab Emirates", family("OTHER", "Asia/Dubai", "device"), true],
    ["United Kingdom", family("UK", "Europe/London", "device"), true],
    ["zone never set", family("OTHER"), true],
    ["family not found", null, false],
  ])("%s", (_name, signals, open) => {
    expect(callAndTextListOpen(signals)).toBe(open);
  });

  async function upload(signals: ReturnType<typeof family>, events: object[]) {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", family: signals });
    const res = await app.inject({
      method: "POST", url: "/v1/devices/dev-1/activity", headers: deviceHeader(app), payload: { events },
    });
    await app.close();
    const stored = prismaMock.activityEvent.createMany.mock.calls
      .flatMap(([arg]) => (arg as { data: Array<{ type: string }> }).data.map((row) => row.type));
    return { res, stored };
  }

  it("stores the rest of a US batch and answers 202, so the phone does not send the rows again", async () => {
    const { res, stored } = await upload(family("US"), [CALL, SMS, LOCK]);
    expect(res.statusCode).toBe(202);
    expect(res.json()).toEqual({ accepted: 1, refused: 2, refusedReasons: { calls_and_texts_not_available: 2 } });
    expect(res.body).not.toContain("synthetic words");
    expect(stored).toEqual(["lock_period"]);
  });

  it("writes nothing for a US batch of only calls and text messages", async () => {
    const { res, stored } = await upload(family("OTHER", "America/New_York", "device"), [CALL, SMS]);
    expect(res.statusCode).toBe(202);
    expect(stored).toEqual([]);
  });

  it("keeps calls and text messages of a family elsewhere", async () => {
    const { res, stored } = await upload(family("OTHER", "Asia/Dubai", "device"), [CALL, SMS]);
    expect(res.json()).toEqual({ accepted: 2 });
    expect(stored).toEqual(["call", "sms"]);
  });
});
