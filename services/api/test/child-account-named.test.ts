import { beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";
import { childAccountSinceUpdate, parseCapabilities, setupFor, type Capabilities } from "../src/lib/capabilities.js";
import { sanitizeDevice } from "../src/middleware/requireFamily.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { familyRoutes } from "../src/routes/family.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const previewStatuses = vi.hoisted(() => vi.fn(async () => new Map<string, string>()));
vi.mock("../src/lib/incomingPreviews.js", async (original) => ({
  ...(await original<typeof import("../src/lib/incomingPreviews.js")>()),
  messagePreviewStatuses: previewStatuses,
}));

/**
 * The account report follows the child's account: a Windows computer says whether a parent has chosen the child's
 * account there (`childAccountNamed`), and the server keeps since when that state holds.
 *
 * Mutants: let another app send the field; move the time on a repeated report; read the day against "now" instead
 * of the latest report; show the step from a stale report; keep the time when the field is gone.
 */
const HOUR = 60 * 60 * 1000;
const SINCE = new Date("2026-12-26T09:00:00.000Z");
const later = (ms: number) => new Date(SINCE.getTime() + ms);

function report(named: boolean | undefined, admin?: string, client: Record<string, unknown> = {}) {
  return {
    client: { app: "agent-desktop", version: "0.1.0", build: 1, flavour: "dev", ...client },
    grants: {},
    features: { web_filter: "degraded", ...(admin === undefined ? {} : { child_account_admin: admin }) },
    source: "tray",
    ...(named === undefined ? {} : { childAccountNamed: named }),
  } as unknown as Capabilities;
}

describe("childAccountNamed: what a device may send", () => {
  it("a Windows computer sends yes or no", () => {
    for (const named of [true, false]) {
      const parsed = parseCapabilities(report(named, "unavailable"), "windows");
      expect(parsed.ok && parsed.value.childAccountNamed).toBe(named);
    }
  });

  it("nothing but yes or no: a name or a Windows ID is refused", () => {
    for (const value of ["Sara", "S-1-5-21-1-2-3-1001", 1, null, { name: "Sara" }]) {
      expect(parseCapabilities({ ...report(true), childAccountNamed: value }, "windows").ok, String(value)).toBe(false);
    }
  });

  it("a phone and a Mac cannot send it", () => {
    for (const [app, platform, flavour] of [
      ["child-android", "android", "full"],
      ["child-ios", "ios", "testflight"],
      ["agent-macos", "macos", "dev"],
    ]) {
      const base = { client: { app, version: "0.1.0", build: 1, flavour }, grants: {}, features: {} };
      expect(parseCapabilities(base, platform).ok, app).toBe(true);
      expect(parseCapabilities({ ...base, childAccountNamed: true }, platform).ok, app).toBe(false);
    }
  });
});

describe("since when the state holds", () => {
  const now = later(5 * HOUR);
  const stored = (capabilities: unknown) => ({ capabilities, childAccountSince: SINCE });

  it("a repeated report does not move the time", () => {
    for (const r of [report(false, "unavailable"), report(true, "unavailable"), report(true, "ready")]) {
      expect(childAccountSinceUpdate(r, stored(r), now)).toEqual({});
    }
    // Only the account's state counts: another feature changing is not a change here.
    const other = report(true, "unavailable");
    other.features.web_filter = "unavailable";
    expect(childAccountSinceUpdate(other, stored(report(true, "unavailable")), now)).toEqual({});
    // Administrator or standard are both an answer, and an absent answer is the same as `unavailable`.
    expect(childAccountSinceUpdate(report(true, "degraded"), stored(report(true, "ready")), now)).toEqual({});
    expect(childAccountSinceUpdate(report(true), stored(report(true, "unavailable")), now)).toEqual({});
  });

  it("every change starts it again, by the server's clock", () => {
    const none = report(false, "unavailable");
    const noAnswer = report(true, "unavailable");
    const answered = report(true, "ready");
    for (const [from, to] of [[none, noAnswer], [noAnswer, answered], [answered, noAnswer], [answered, none], [noAnswer, none]]) {
      expect(childAccountSinceUpdate(to!, stored(from), now)).toEqual({ childAccountSince: now });
    }
  });

  it("starts with a new pairing and with the first report that carries the field", () => {
    const r = report(true, "unavailable");
    expect(childAccountSinceUpdate(r, null, now)).toEqual({ childAccountSince: now });
    expect(childAccountSinceUpdate(r, { capabilities: report(undefined, "ready"), childAccountSince: null }, now)).toEqual({ childAccountSince: now });
  });

  it("a report without the field clears it, and writes nothing where there was nothing", () => {
    expect(childAccountSinceUpdate(report(undefined, "ready"), stored(report(true, "ready")), now)).toEqual({ childAccountSince: null });
    expect(childAccountSinceUpdate(report(undefined, "ready"), { capabilities: null, childAccountSince: null }, now)).toEqual({});
  });
});

describe("what the parent's setup list is told", () => {
  const setup = (capabilities: unknown, reportedAt: Date, now = reportedAt, since: Date | null = SINCE) =>
    setupFor({ capabilities, capabilitiesReportedAt: reportedAt, childAccountSince: since }, now.getTime());

  it("no account chosen: open at once, also while the computer is off", () => {
    expect(setup(report(false, "unavailable"), SINCE).childAccount).toBe("not_named");
    expect(setup(report(false, "unavailable"), SINCE, later(72 * HOUR)).childAccount).toBe("not_named");
  });

  it("no answer: only after more than a day of reports", () => {
    const r = report(true, "unavailable");
    expect(setup(r, later(24 * HOUR))).not.toHaveProperty("childAccount");
    expect(setup(r, later(24 * HOUR + 1)).childAccount).toBe("no_answer");
    expect(setup(report(true), later(24 * HOUR + 1)).childAccount).toBe("no_answer");
  });

  it("a computer that stopped reporting has not been without an answer all that time", () => {
    const r = report(true, "unavailable");
    expect(setup(r, later(HOUR), later(72 * HOUR))).not.toHaveProperty("childAccount");
    // The day was over, but the computer is off now: "restart the computer" is not the answer to that.
    expect(setup(r, later(25 * HOUR), later(26 * HOUR))).not.toHaveProperty("childAccount");
  });

  it("nothing once the answer is there, without the field, or without a time", () => {
    const at = later(48 * HOUR);
    expect(setup(report(true, "ready"), at)).not.toHaveProperty("childAccount");
    expect(setup(report(true, "degraded"), at)).not.toHaveProperty("childAccount");
    expect(setup(report(undefined, "unavailable"), at)).not.toHaveProperty("childAccount");
    expect(setup(report(true, "unavailable"), at, at, null)).not.toHaveProperty("childAccount");
  });

  it("the stored time itself stays on the server", () => {
    expect(sanitizeDevice({ id: "dev-1", childAccountSince: SINCE })).toEqual({ id: "dev-1" });
    // Together with what other changes take out or reshape in the same place.
    const opened = { openedAt: SINCE, openUntil: null, lockedAgainAt: null };
    expect(sanitizeDevice({
      id: "dev-1", childAccountSince: SINCE, pinOpening: { ...opened, deviceId: "dev-1", closedAt: null },
      previewDisclosureId: "d-1", previewAccess: true, previewRevision: 3, previewReportedAt: SINCE,
    })).toEqual({ id: "dev-1", pinOpening: opened });
  });
});

describe("at the routes", () => {
  beforeEach(() => resetPrismaMock());
  const row = (capabilities: unknown, childAccountSince: Date | null) => ({
    id: "dev-1", childId: "child-1", child: { familyId: "fam-1" }, platform: "windows",
    capabilities, capabilitiesReportedAt: SINCE, childAccountSince,
  });

  async function post(stored: ReturnType<typeof row>, capabilities: unknown) {
    prismaMock.device.findUnique.mockResolvedValue(stored);
    prismaMock.device.update.mockResolvedValue(stored);
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const res = await app.inject({
      method: "POST", url: "/v1/devices/dev-1/telemetry", headers: deviceHeader(app), payload: { batteryPct: 31, capabilities },
    });
    expect(res.statusCode).toBe(202);
    return prismaMock.device.update.mock.calls.at(-1)?.[0]?.data ?? {};
  }

  it("a change is written with the report, a repeated state is not", async () => {
    const before = Date.now();
    const changed = await post(row(report(false, "unavailable"), SINCE), report(true, "unavailable"));
    expect(changed.childAccountSince.getTime()).toBeGreaterThanOrEqual(before);
    expect(changed.capabilities.childAccountNamed).toBe(true);
    const repeated = await post(row(report(true, "unavailable"), SINCE), report(true, "unavailable"));
    expect(repeated).toHaveProperty("capabilities");
    expect(repeated).not.toHaveProperty("childAccountSince");
  });

  it("a refused report leaves the time alone", async () => {
    const stored = row(report(true, "unavailable"), SINCE);
    prismaMock.device.findUnique.mockResolvedValue(stored);
    prismaMock.device.update.mockResolvedValue(stored);
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const res = await app.inject({
      method: "POST", url: "/v1/devices/dev-1/telemetry", headers: deviceHeader(app),
      payload: { batteryPct: 31, capabilities: { ...report(true), childAccountNamed: "Sara" } },
    });
    expect(res.statusCode).toBe(400);
    expect(prismaMock.device.update.mock.calls.at(-1)?.[0]?.data).not.toHaveProperty("childAccountSince");
  });

  it("the parent's list carries the open step and not the stored time", async () => {
    prismaMock.device.findMany.mockResolvedValue([row(report(false, "unavailable"), SINCE)]);
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const res = await app.inject({ method: "GET", url: "/v1/devices", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().devices[0].setup.childAccount).toBe("not_named");
    expect(res.json().devices[0]).not.toHaveProperty("childAccountSince");
  });

  it("the list says both what is open and the message previews, each only where it applies", async () => {
    prismaMock.device.findMany.mockResolvedValue([
      row(report(false, "unavailable"), SINCE),
      { ...row(null, null), id: "dev-2", platform: "android" },
    ]);
    previewStatuses.mockResolvedValueOnce(new Map([["dev-2", "running"]]));
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const [computer, phone] = (await app.inject({ method: "GET", url: "/v1/devices", headers: authHeader(app) })).json().devices;
    expect(computer.setup.childAccount).toBe("not_named");
    expect(computer).not.toHaveProperty("messagePreviews");
    expect(phone.messagePreviews).toBe("running");
    expect(phone.setup).not.toHaveProperty("childAccount");
  });

  it("the family answer, which the Parent app draws its setup list from, says the same", async () => {
    const device = row(report(false, "unavailable"), SINCE);
    prismaMock.family.findUnique.mockResolvedValue({
      id: "fam-1", timezone: "Asia/Dubai", parents: [], children: [{ id: "child-1", displayName: "Sara", ruleSet: null, devices: [device] }],
    });
    const app = await buildApp(familyRoutes, "/v1/family");
    const res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().family.children[0].devices[0].setup.childAccount).toBe("not_named");
    expect(res.body).not.toContain("childAccountSince");
  });
});
