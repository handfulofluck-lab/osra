import { readFileSync } from "node:fs";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

import { runUnconfirmedChildDeletion, startUnconfirmedChildDeletionScheduler, stopUnconfirmedChildDeletionScheduler } from "../src/jobs/unconfirmedChildDeletion.js";
import { settleOverdueChild } from "../src/lib/unconfirmedChild.js";
import { familyRoutes } from "../src/routes/family.js";

/** #1372: which children get a deletion date, the switch, and what the job writes. The deletion itself is tested on a real database. */
const NOW = new Date("2026-12-23T12:00:00Z");
const DUE = new Date("2027-01-22T12:00:00Z");
const US = { region: "US", timezone: "America/New_York", timezoneSource: "device" };
const OTHER = { region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "device" };
let lines: string[];

beforeEach(() => {
  resetPrismaMock();
  vi.useFakeTimers({ toFake: ["Date", "setInterval", "clearInterval"], now: NOW });
  vi.stubEnv("US_CONSENT_DELETION_ENABLED", "1");
  lines = [];
  vi.spyOn(console, "log").mockImplementation((line) => void lines.push(String(line)));
  vi.spyOn(console, "error").mockImplementation((line) => void lines.push(String(line)));
});
afterEach(() => {
  stopUnconfirmedChildDeletionScheduler();
  vi.useRealTimers();
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
});

describe("the date a new child gets", () => {
  async function dateFor(family: { region: string }, birthDate: string) {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [] });
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", ...family });
    prismaMock.child.create.mockResolvedValue({ id: "child-1", consentDueAt: DUE });
    prismaMock.consentRecord.create.mockResolvedValue({ id: "consent-1" });
    const res = await app.inject({
      method: "POST", url: "/v1/family/children", headers: authHeader(app),
      payload: { displayName: "Sam", birthDate, consent: { method: "checkbox_attestation", jurisdiction: family.region } },
    });
    await app.close();
    expect(res.statusCode).toBe(201);
    expect(res.json().child).toEqual({ id: "child-1" }); // the date is the server's own
    return prismaMock.child.create.mock.calls[0][0].data.consentDueAt;
  }

  // Mutants: a date for every child; only the region counts; the tick box counts as consent; 13 is still "under 13".
  it.each([
    ["US under 13, with the tick box", US, "2016-06-15", DUE],
    ["a US time zone alone", { ...US, region: "OTHER" }, "2016-06-15", DUE],
    ["the day before the 13th birthday", US, "2013-12-24", DUE],
    ["the 13th birthday", US, "2013-12-23", null],
    ["outside the US", OTHER, "2016-06-15", null],
  ])("%s", async (_name, family, birthDate, expected) => {
    expect(await dateFor(family, birthDate)).toEqual(expected);
  });

  // Mutant: store the date also while the switch is off, so switching it on deletes at once.
  it.each(["0", "", "true"])("none while the switch is %j", async (value) => {
    vi.stubEnv("US_CONSENT_DELETION_ENABLED", value);
    expect(await dateFor(US, "2016-06-15")).toBeNull();
  });
});

describe("the job", () => {
  const child = (over: object = {}) => ({
    birthDate: new Date("2016-06-15T00:00:00Z"), consentDueAt: NOW, family: US, _count: { devices: 0, pairingDecisions: 0 }, ...over,
  });
  /** The parent was told long ago (`consent-wait-notice.test.ts` has the message itself). */
  const told = (...ids: string[]) => {
    prismaMock.parent.findMany.mockResolvedValue([{ id: "p1" }]);
    prismaMock.digestSend.findMany.mockResolvedValue(ids.map((id) => ({ period: `${id}:${NOW.toISOString()}:p1` })));
  };
  const events = () => lines.map((l) => JSON.parse(l) as Record<string, unknown>);

  it("off: reads nothing, deletes nothing, and is not started", async () => {
    vi.stubEnv("US_CONSENT_DELETION_ENABLED", "0");
    await runUnconfirmedChildDeletion(NOW);
    startUnconfirmedChildDeletionScheduler({ NODE_ENV: "production" });
    expect(vi.getTimerCount()).toBe(0);
    expect(prismaMock.child.findMany).not.toHaveBeenCalled();
    expect(lines).toEqual([]);
  });

  it("on: runs at start and every hour, also after a failed run", async () => {
    prismaMock.child.findMany.mockRejectedValueOnce(new Error("down")).mockResolvedValue([]);
    startUnconfirmedChildDeletionScheduler({ NODE_ENV: "production", US_CONSENT_DELETION_ENABLED: "1" });
    await vi.advanceTimersByTimeAsync(2 * 3_600_000);
    expect(prismaMock.child.findMany).toHaveBeenCalledTimes(3);
  });

  // Mutants: stop at the first failure; write the error's text.
  it("one failure does not stop the others, and only counts and a short code are written", async () => {
    prismaMock.child.findMany.mockResolvedValue([{ id: "c1", familyId: "f1", consentDueAt: NOW }, { id: "c2", familyId: "f1", consentDueAt: NOW }]);
    told("c1", "c2");
    prismaMock.child.findUnique
      .mockRejectedValueOnce(Object.assign(new Error("Layla 2016-06-15"), { code: "P2024" }))
      .mockResolvedValue(child());
    await runUnconfirmedChildDeletion(NOW);
    expect(prismaMock.child.delete).toHaveBeenCalledWith({ where: { id: "c2" } });
    expect(events()).toEqual([
      { event: "unconfirmed_child_deletion_failed", told: 0, deleted: 1, kept: 0, waiting: 0, failed: 1, reason: "P2024" },
    ]);
  });

  // The 13th birthday has started in the first place on Earth but not in the last. Mutant: delete on the younger age.
  it("waits while it is not sure whether the child is already 13", async () => {
    prismaMock.child.findMany.mockResolvedValue([{ id: "c1", familyId: "f1", consentDueAt: NOW }]);
    told("c1");
    prismaMock.child.findUnique.mockResolvedValue(child({
      birthDate: new Date("2013-12-24T00:00:00Z"), family: { ...US, timezone: "UTC", timezoneSource: "default" },
    }));
    await runUnconfirmedChildDeletion(NOW);
    expect(prismaMock.child.delete).not.toHaveBeenCalled();
    expect(prismaMock.child.update).not.toHaveBeenCalled();
    expect(events()).toEqual([{ event: "unconfirmed_child_deletion_completed", told: 0, deleted: 0, kept: 0, waiting: 1 }]);
  });

  // Mutant: leave the check to the step that sends. The deletion itself looks again.
  it("does not delete a child whose parent was not told", async () => {
    prismaMock.child.findUnique.mockResolvedValue(child());
    told("somebody-else");
    expect(await settleOverdueChild({ id: "c1", familyId: "f1" }, NOW)).toBe("waiting");
    told("c1");
    prismaMock.parent.findMany.mockResolvedValueOnce([]);
    expect(await settleOverdueChild({ id: "c1", familyId: "f1" }, NOW)).toBe("waiting");
    expect(await settleOverdueChild({ id: "c1", familyId: "f1" }, NOW)).toBe("deleted");
  });

  // Mutants: rename an event in one of the two places; an alarm without the job's switch.
  it("each event the job writes has its CloudWatch filter, and the alarms come with the variable that switches the job", () => {
    const read = (path: string) => readFileSync(new URL(path, import.meta.url), "utf8");
    const names = (text: string, pattern: RegExp) => [...new Set([...text.matchAll(pattern)].map((m) => m[1]))].sort();
    const terraform = read("../../../infra/terraform/env/unconfirmed_child_alarms.tf");
    const emitted = names(read("../src/jobs/unconfirmedChildDeletion.ts"), /event: "([a-z_]+)"/g);
    expect(emitted).toEqual(["unconfirmed_child_deletion_completed", "unconfirmed_child_deletion_failed"]);
    expect(names(terraform, /event\s*=\s*"([a-z_]+)"/g)).toEqual(emitted);
    expect(terraform.match(/= var\.alarms_enabled && var\.us_consent_deletion_enabled \?/g)).toHaveLength(3);
  });

  it("the server starts it", () => {
    expect(readFileSync(new URL("../src/server.ts", import.meta.url), "utf8")).toMatch(/^startUnconfirmedChildDeletionScheduler\(\);$/m);
  });
});
