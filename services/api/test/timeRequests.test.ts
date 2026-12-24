import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { FastifyInstance } from "fastify";
import { timeRequestMinutes } from "../src/lib/timeRequests.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const ALERT_ID = "time-request-1";
const CHILD_ID = "child-1";
const FAMILY = { id: "fam-1", region: "AE", timezone: "Asia/Dubai" };
const PARENTS = [
  { id: "parent-1", displayName: "Sarah", familyId: FAMILY.id, role: "owner", permissions: [] },
  { id: "parent-2", displayName: "Mariam", familyId: FAMILY.id, role: "co-parent", permissions: ["alerts", "rules"] },
];

type Resolution = {
  alertId: string;
  action: "grant" | "decline";
  minutes: number | null;
  actorName: string;
  resolvedAt: Date;
};

function wireTimeRequest(
  arg:
    | number
    | string
    | {
        requestedMinutes?: number | string;
        createdAt?: Date;
        timezone?: string;
        resolution?: Resolution | null;
        acknowledged?: boolean;
      } = {},
) {
  const options = typeof arg === "object" && arg !== null ? arg : { requestedMinutes: arg };
  const requestedMinutes = options.requestedMinutes ?? "15";
  const family = { ...FAMILY, timezone: options.timezone ?? FAMILY.timezone };
  const child = { id: CHILD_ID, familyId: family.id, family };
  const alert = {
    id: ALERT_ID,
    childId: CHILD_ID,
    category: "app_blocked",
    metadata: { requestType: "time", reason: "daily_limit", minutes: requestedMinutes },
    heldDuringSetup: false,
    createdAt: options.createdAt ?? new Date(),
    child,
  };
  const state = {
    acknowledged: options.acknowledged ?? false,
    bonus: 0,
    commands: 0,
    resolution: (options.resolution ?? null) as Resolution | null,
  };
  const parentFor = ({ where }: { where: { id: string } }) =>
    PARENTS.find((row) => row.id === where.id) ?? null;
  const consent = { childId: CHILD_ID, jurisdiction: family.region, revokedAt: null, expiresAt: null };
  prismaMock.parent.findUnique.mockImplementation(async (args) => parentFor(args));
  prismaMock.parent.findFirst.mockImplementation(async (args) => parentFor(args));
  prismaMock.family.findUnique.mockResolvedValue(family);
  prismaMock.alert.findUnique.mockImplementation(async () => ({ ...alert, ...state }));

  let failAck = false;
  let consentActive = true;
  let lastTransaction = Promise.resolve();
  prismaMock.$transaction.mockImplementation((work) => {
    // The real row lock serializes updates to this alert. This test double also keeps a private
    // copy until commit so a failed acknowledgement cannot publish a grant or command.
    const transaction = lastTransaction.then(async () => {
      const draft = { ...state };
      const tx = {
        $queryRaw: async () => [{ id: ALERT_ID }],
        parent: prismaMock.parent,
        consentRecord: { findFirst: async () => consentActive ? consent : null },
        alert: {
          findUnique: async () => ({
            ...alert,
            acknowledged: draft.acknowledged,
            timeRequestResolution: draft.resolution,
          }),
          update: async () => {
            if (failAck) throw new Error("ack write failed");
            draft.acknowledged = true;
            return { ...alert, acknowledged: true };
          },
        },
        timeRequestResolution: {
          create: async ({ data }: { data: Resolution }) => {
            draft.resolution = data;
            return data;
          },
        },
        ruleSet: {
          upsert: async ({ update }: { update: { bonusMinutesToday: { increment: number } } }) => {
            draft.bonus += update.bonusMinutesToday.increment;
            return { childId: CHILD_ID, bonusMinutesToday: draft.bonus };
          },
        },
        device: { findMany: async () => [{ id: "dev-1" }] },
        deviceCommand: {
          createManyAndReturn: async ({ data }: { data: Record<string, unknown>[] }) => {
            draft.commands += data.length;
            return data.map((row) => ({ ...row, id: "cmd-1", attempts: 0 }));
          },
        },
      };
      const result = await work(tx);
      Object.assign(state, draft);
      return result;
    });
    lastTransaction = transaction.then(() => undefined, () => undefined);
    return transaction;
  });

  return {
    state,
    failAck: () => { failAck = true; },
    removeConsent: () => { consentActive = false; },
  };
}

describe("request-keyed screen time decisions", () => {
  let app: FastifyInstance;
  let request: ReturnType<typeof wireTimeRequest>;
  beforeEach(async () => {
    resetPrismaMock();
    request = wireTimeRequest();
    app = await buildApp(alertsRoutes, "/v1/alerts");
  });
  afterEach(async () => {
    vi.useRealTimers();
    await app.close();
  });

  function resolve(payload: Record<string, unknown>, parentId = "parent-1") {
    return app.inject({
      method: "POST",
      url: `/v1/alerts/${ALERT_ID}/time-decision`,
      headers: authHeader(app, FAMILY.id, parentId),
      payload,
    });
  }

  it("grants once when the same parent submits the decision twice", async () => {
    const responses = await Promise.all([
      resolve({ action: "grant", minutes: 15 }),
      resolve({ action: "grant", minutes: 15 }),
    ]);
    expect(responses.map((r) => r.statusCode).sort()).toEqual([200, 409]);
    expect(request.state).toMatchObject({ acknowledged: true, bonus: 15, commands: 1 });
    expect(responses.find((r) => r.statusCode === 409)?.json().resolution)
      .toMatchObject({ actorName: "Sarah", action: "grant", minutes: 15 });
  });

  it("keeps the first decision when two caregivers answer the same request", async () => {
    const responses = await Promise.all([
      resolve({ action: "grant", minutes: 15 }),
      resolve({ action: "grant", minutes: 30 }, "parent-2"),
    ]);
    const winner = responses.find((r) => r.statusCode === 200)?.json().resolution;
    const duplicate = responses.find((r) => r.statusCode === 409)?.json().resolution;
    expect(winner).toBeDefined();
    expect(duplicate).toEqual(winner);
    expect(request.state).toMatchObject({ acknowledged: true, bonus: winner.minutes, commands: 1 });
  });

  it("rolls back a grant and queued commands if the acknowledgement fails", async () => {
    request.failAck();
    const res = await resolve({ action: "grant", minutes: 30 });
    expect(res.statusCode).toBe(500);
    expect(request.state).toEqual({ acknowledged: false, bonus: 0, commands: 0, resolution: null });
  });

  it("acknowledges Not today without granting bonus time", async () => {
    const res = await resolve({ action: "decline" });
    expect(res.statusCode).toBe(200);
    expect(res.json().resolution).toMatchObject({ actorName: "Sarah", action: "decline", minutes: null });
    expect(request.state).toMatchObject({ acknowledged: true, bonus: 0, commands: 0 });
  });

  // Mutant: reverting `z.literal(60)` from `timeDecisionSchema` or `60`/`"60"` from `timeRequestMinutes`
  // breaks the 60-minute grant and metadata parsing assertions; widening the union to accept 45 breaks
  // the 400 refusal assertion.
  it("accepts a 60-minute child ask (numeric or string) and grants 60 minutes (#1577)", async () => {
    expect(timeRequestMinutes({ category: "app_blocked", metadata: { requestType: "time", reason: "daily_limit", minutes: 60 } })).toBe(60);
    expect(timeRequestMinutes({ category: "app_blocked", metadata: { requestType: "time", reason: "daily_limit", minutes: "60" } })).toBe(60);
    expect(timeRequestMinutes({ category: "app_blocked", metadata: { requestType: "time", reason: "daily_limit", minutes: 45 } })).toBeNull();
    expect(timeRequestMinutes({ category: "app_blocked", metadata: { requestType: "time", reason: "daily_limit", minutes: "45" } })).toBeNull();

    request = wireTimeRequest("60");
    const res = await resolve({ action: "grant", minutes: 60 });
    expect(res.statusCode).toBe(200);
    expect(res.json().resolution).toMatchObject({ actorName: "Sarah", action: "grant", minutes: 60 });
    expect(request.state).toMatchObject({ acknowledged: true, bonus: 60, commands: 1 });
  });

  it("rejects unsupported durations (45 min) before writing or acknowledging (#1577)", async () => {
    const res = await resolve({ action: "grant", minutes: 45 });
    expect(res.statusCode).toBe(400);
    expect(request.state).toEqual({ acknowledged: false, bonus: 0, commands: 0, resolution: null });
  });

  it("requires active consent before deciding a time request", async () => {
    request.removeConsent();
    const res = await resolve({ action: "grant", minutes: 15 });
    expect(res.statusCode).toBe(428);
    expect(res.json().error).toBe("parental_consent_required");
    expect(request.state).toEqual({ acknowledged: false, bonus: 0, commands: 0, resolution: null });
  });

  it("leaves a time request open when the ordinary acknowledgement route is used", async () => {
    const res = await app.inject({
      method: "POST",
      url: `/v1/alerts/${ALERT_ID}/ack`,
      headers: authHeader(app, FAMILY.id, "parent-1"),
    });
    expect(res.statusCode).toBe(409);
    expect(res.json().error).toBe("time_request_requires_decision");
    expect(prismaMock.alert.update).not.toHaveBeenCalled();
    expect(request.state).toEqual({ acknowledged: false, bonus: 0, commands: 0, resolution: null });
  });

  // #1602 regressions: Dec 6 -> Dec 8 expiry, same-day actionable, and cross-timezone family-day boundary.
  it("rejects granting or declining a Dec 6 request on Dec 8 without adding bonus time", async () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-08T08:00:00Z"));
    request = wireTimeRequest({
      createdAt: new Date("2026-12-06T12:00:00Z"),
      timezone: "Asia/Dubai",
    });

    const grantRes = await resolve({ action: "grant", minutes: 30 });
    expect(grantRes.statusCode).toBe(409);
    expect(grantRes.json()).toEqual({
      error: "time_request_expired",
      timeRequestDay: "2026-12-06",
      timeRequestExpired: true,
    });
    expect(request.state).toEqual({ acknowledged: false, bonus: 0, commands: 0, resolution: null });

    const declineRes = await resolve({ action: "decline" });
    expect(declineRes.statusCode).toBe(409);
    expect(declineRes.json()).toEqual({
      error: "time_request_expired",
      timeRequestDay: "2026-12-06",
      timeRequestExpired: true,
    });
    expect(request.state).toEqual({ acknowledged: false, bonus: 0, commands: 0, resolution: null });
  });

  it("uses Family.timezone for expiry at midnight even when UTC/traveling parent is still on the prior day", async () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    // 2026-12-07T20:05:00Z = 2026-12-08 00:05 in Asia/Dubai (UTC+4),
    // but still 2026-12-07 in UTC and 2026-12-07 12:05 in America/Los_Angeles (UTC-8).
    vi.setSystemTime(new Date("2026-12-07T20:05:00Z"));
    request = wireTimeRequest({
      // 2026-12-07 23:50 in Asia/Dubai -> prior family day once Dubai crosses midnight.
      createdAt: new Date("2026-12-07T19:50:00Z"),
      timezone: "Asia/Dubai",
    });

    const expiredRes = await resolve({ action: "grant", minutes: 15 });
    expect(expiredRes.statusCode).toBe(409);
    expect(expiredRes.json()).toEqual({
      error: "time_request_expired",
      timeRequestDay: "2026-12-07",
      timeRequestExpired: true,
    });
    expect(request.state).toEqual({ acknowledged: false, bonus: 0, commands: 0, resolution: null });

    // A request created 10 minutes after Dubai midnight (2026-12-08 00:01 Dubai = 2026-12-07T20:01:00Z)
    // is same-day in Asia/Dubai and remains grantable.
    request = wireTimeRequest({
      createdAt: new Date("2026-12-07T20:01:00Z"),
      timezone: "Asia/Dubai",
    });
    const sameDayRes = await resolve({ action: "grant", minutes: 15 });
    expect(sameDayRes.statusCode).toBe(200);
    expect(request.state).toMatchObject({ acknowledged: true, bonus: 15, commands: 1 });
  });

  it("keeps already_resolved ahead of expired when an answered Dec 6 request is retried on Dec 8", async () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-08T08:00:00Z"));
    const saved: Resolution = {
      alertId: ALERT_ID,
      action: "grant",
      minutes: 30,
      actorName: "Sarah",
      resolvedAt: new Date("2026-12-06T12:05:00Z"),
    };
    request = wireTimeRequest({
      createdAt: new Date("2026-12-06T12:00:00Z"),
      timezone: "Asia/Dubai",
      acknowledged: true,
      resolution: saved,
    });

    const res = await resolve({ action: "grant", minutes: 15 });
    expect(res.statusCode).toBe(409);
    expect(res.json().error).toBe("time_request_already_resolved");
    expect(res.json().resolution).toMatchObject({ action: "grant", minutes: 30, actorName: "Sarah" });
  });

  it("attaches server-owned timeRequestDay and timeRequestExpired on GET /v1/alerts for Dec 6, boundary, and current-day requests", async () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    // 2026-12-07T20:10:00Z = 2026-12-08 00:10 in Asia/Dubai (still Dec 7 in UTC / Los Angeles).
    vi.setSystemTime(new Date("2026-12-07T20:10:00Z"));
    prismaMock.family.findUnique.mockResolvedValue({ id: FAMILY.id, region: "AE", timezone: "Asia/Dubai" });
    const rows = [
      {
        id: "req-dec6",
        childId: CHILD_ID,
        category: "app_blocked",
        metadata: { requestType: "time", reason: "daily_limit", minutes: "30" },
        createdAt: new Date("2026-12-06T11:00:00Z"),
        acknowledged: false,
        heldDuringSetup: false,
        timeRequestResolution: null,
        accessRequestResolution: null,
      },
      {
        id: "req-boundary-expired",
        childId: CHILD_ID,
        category: "app_blocked",
        metadata: { requestType: "time", reason: "daily_limit", minutes: "15" },
        // 2026-12-07 23:55 Dubai -> expired once Dubai reaches Dec 8 00:10.
        createdAt: new Date("2026-12-07T19:55:00Z"),
        acknowledged: false,
        heldDuringSetup: false,
        timeRequestResolution: null,
        accessRequestResolution: null,
      },
      {
        id: "req-today-dubai",
        childId: CHILD_ID,
        category: "app_blocked",
        metadata: { requestType: "time", reason: "daily_limit", minutes: "15" },
        // 2026-12-08 00:05 Dubai -> today in family zone even though UTC is Dec 7.
        createdAt: new Date("2026-12-07T20:05:00Z"),
        acknowledged: false,
        heldDuringSetup: false,
        timeRequestResolution: null,
        accessRequestResolution: null,
      },
      {
        id: "ordinary-block",
        childId: CHILD_ID,
        category: "app_blocked",
        metadata: { packageId: "com.game" },
        createdAt: new Date("2026-12-06T11:00:00Z"),
        acknowledged: false,
        heldDuringSetup: false,
        timeRequestResolution: null,
        accessRequestResolution: null,
      },
    ];
    prismaMock.alert.count.mockResolvedValue(rows.length);
    prismaMock.alert.findMany.mockResolvedValue(rows);

    const res = await app.inject({
      method: "GET",
      url: "/v1/alerts",
      headers: authHeader(app, FAMILY.id, "parent-1"),
    });
    expect(res.statusCode).toBe(200);
    const items = res.json().items as Array<Record<string, unknown>>;
    expect(items[0]).toMatchObject({
      id: "req-dec6",
      timeRequestDay: "2026-12-06",
      timeRequestExpired: true,
    });
    expect(items[1]).toMatchObject({
      id: "req-boundary-expired",
      timeRequestDay: "2026-12-07",
      timeRequestExpired: true,
    });
    expect(items[2]).toMatchObject({
      id: "req-today-dubai",
      timeRequestDay: "2026-12-08",
      timeRequestExpired: false,
    });
    expect(items[3]).not.toHaveProperty("timeRequestDay");
    expect(items[3]).not.toHaveProperty("timeRequestExpired");
  });
});
