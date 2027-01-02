import { beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { DEFAULT_RULESET } from "../src/lib/defaultRules.js";
import { callAndTextListOpen } from "../src/lib/marketGate.js";
import { filterAgentRules } from "../src/lib/ruleSync.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

const DEVICE = { id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } };
const family = (region: string, timezone = "UTC", timezoneSource = "default") => ({ region, timezone, timezoneSource });
const YES = { socialMonitoring: { call_text_list: true } };
const CALL = { type: "call", payload: { number: "+10000000250", durationSec: 9, direction: "incoming" } };
const SMS = { type: "sms", payload: { number: "+10000000252", bodyPreview: "synthetic words" } };
const LOCK = { type: "lock_period", payload: { attempts: 1 } };

/**
 * OSRA Kids Full: no call and no text message of a family in the United States, the EU or the UK is stored.
 *
 * Mutants:
 * - Leave the check out of the route -> the US rows are stored.
 * - Refuse the whole batch -> the lock row is lost.
 * - Close every country -> the UAE family loses its rows.
 * - Take the EU or the UK out of the list -> their rows are stored, and the phone keeps the switch on.
 * - Ask the region only -> a US time zone on an "OTHER" family stays open.
 * - Leave the check out of the alert route -> the alert with the number is stored.
 * - Refuse every alert of a US family -> the tamper alert is lost.
 * - Treat a family that cannot be read as open -> the last row of the table fails.
 */
describe("calls and text messages are closed in the US, the EU and the UK", () => {
  beforeEach(() => resetPrismaMock());

  it.each([
    ["US region", family("US"), false],
    ["US region with another zone", family("US", "Asia/Dubai", "device"), false],
    ["US zone on an OTHER family", family("OTHER", "America/New_York", "device"), false],
    ["US zone set by the parent", family("OTHER", "America/Chicago", "parent"), false],
    ["United Arab Emirates", family("OTHER", "Asia/Dubai", "device"), true],
    ["Pakistan", family("OTHER", "Asia/Karachi", "device"), true],
    ["United Kingdom", family("UK", "Europe/London", "device"), false],
    ["UK region, zone never set", family("UK"), false],
    ["UK region with another zone", family("UK", "Asia/Dubai", "device"), false],
    ["UK zone on an OTHER family", family("OTHER", "Europe/London", "device"), false],
    ["EU region, zone never set", family("EU"), false],
    ["EU region with another zone", family("EU", "Asia/Dubai", "parent"), false],
    ["EU zone on an OTHER family", family("OTHER", "Europe/Berlin", "parent"), false],
    ["EEA zone on an OTHER family", family("OTHER", "Europe/Oslo", "device"), false],
    ["Switzerland", family("OTHER", "Europe/Zurich", "device"), true],
    ["zone never set", family("OTHER"), true],
    ["family not found", null, false],
  ])("%s", (_name, signals, open) => {
    expect(callAndTextListOpen(signals)).toBe(open);
  });

  async function upload(signals: ReturnType<typeof family>, events: object[]) {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", family: signals, ruleSet: YES });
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

  it.each([family("EU"), family("UK"), family("OTHER", "Europe/Paris", "device"), family("OTHER", "Europe/London", "parent")])(
    "stores none from the EU or the UK, also those the phone had kept: %o", async (signals) => {
      const { res, stored } = await upload(signals, [CALL, SMS, LOCK]);
      expect(res.statusCode).toBe(202);
      expect(res.json()).toEqual({ accepted: 1, refused: 2, refusedReasons: { calls_and_texts_not_available: 2 } });
      expect(stored).toEqual(["lock_period"]);
    });

  it("tells the phone in the EU and the UK not to collect, and leaves the switch on elsewhere", async () => {
    const sent = async (signals: ReturnType<typeof family>) => {
      prismaMock.child.findUnique.mockResolvedValue({ familyId: "fam-1", family: signals });
      prismaMock.parent.findMany.mockResolvedValue([]);
      prismaMock.alert.findMany.mockResolvedValue([]);
      const rules = await filterAgentRules("child-1", { ...DEFAULT_RULESET, ...YES });
      return (rules.socialMonitoring as Record<string, boolean>).call_text_list;
    };
    for (const closed of [family("EU"), family("UK"), family("OTHER", "Europe/Rome", "device"), family("OTHER", "Europe/London", "device")]) {
      expect(await sent(closed), `${closed.region} ${closed.timezone}`).toBe(false);
    }
    expect(await sent(family("OTHER", "Asia/Dubai", "device"))).toBe(true);
  });

  it("keeps calls and text messages of a family elsewhere", async () => {
    const { res, stored } = await upload(family("OTHER", "Asia/Dubai", "device"), [CALL, SMS]);
    expect(res.json()).toEqual({ accepted: 2 });
    expect(stored).toEqual(["call", "sms"]);
  });

  // The phone sends this alert by itself, with the other person's number in it.
  async function alertFrom(signals: ReturnType<typeof family>, category: string) {
    vi.stubEnv("INTERNAL_HMAC_SECRET", "test-internal-secret");
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", family: signals, ruleSet: YES });
    prismaMock.alert.create.mockResolvedValue({ id: "a-new", category });
    const raw = JSON.stringify({
      childId: "child-1", severity: "info", category, title: "t", body: "Child contacted/received from 10000000250",
      metadata: { contact: "10000000250" },
    });
    const res = await app.inject({
      method: "POST", url: "/v1/alerts/internal", payload: raw,
      headers: { "content-type": "application/json", ...signV2("test-internal-secret", raw, { caller: "ai-engine" }) },
    });
    await app.close();
    vi.unstubAllEnvs();
    return res;
  }

  it.each([
    family("US"), family("OTHER", "America/New_York", "device"), family("EU"), family("UK"), family("OTHER", "Europe/Madrid", "device"),
  ])("refuses the unknown contact alert where the list is closed: %o", async (signals) => {
    const res = await alertFrom(signals, "unknown_contact");
    expect(res.statusCode).toBe(403);
    expect(res.json()).toEqual({ error: "calls_and_texts_not_available" });
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("keeps the unknown contact alert elsewhere, and every other alert in the US", async () => {
    expect((await alertFrom(family("OTHER", "Asia/Dubai", "device"), "unknown_contact")).statusCode).toBe(201);
    expect((await alertFrom(family("US"), "tamper")).statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(2);
  });
});
