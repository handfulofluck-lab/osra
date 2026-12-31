import { beforeEach, describe, expect, it, vi } from "vitest";
import { prismaMock, resetPrismaMock, buildApp, deviceHeader } from "./helpers.js";

vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/redis.js", async () => {
  const { MockRedis } = await import("./helpers.js");
  const redis = new MockRedis();
  return {
    getRedis: () => redis,
    publishJson: vi.fn(async () => undefined),
    setJson: vi.fn(async () => undefined),
    getJson: vi.fn(async () => null),
    setJsonNx: vi.fn(async () => true),
  };
});

import { enqueueDeviceCommand } from "../src/lib/deviceCommands.js";
import { LOCK_DECISION_HEADER, formatLockDecision, lockStateOf, parseLockDecision, shouldWriteEndFallback } from "../src/lib/lockDecision.js";
import { sanitizeDevice } from "../src/middleware/requireFamily.js";
import { deviceRoutes } from "../src/routes/devices.js";

const DEVICE = { id: "dev-1", childId: "child-1", child: { familyId: "fam-1" }, pairedAt: new Date(0) };

describe("#287 the parent's lock decision on the poll answer", () => {
  beforeEach(() => resetPrismaMock());

  it("a decided pairing carries X-Lock-Decision: state, revision (epoch ms of the server time) and that time", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const decidedAt = new Date("2026-12-31T07:40:00.123Z");
    prismaMock.device.findUnique.mockResolvedValue({ ...DEVICE, lockState: "unlocked", lockDecidedAt: decidedAt });
    prismaMock.deviceCommand.findMany.mockResolvedValue([]);

    const res = await app.inject({ method: "GET", url: "/v1/devices/dev-1/commands?peek=1", headers: deviceHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.headers[LOCK_DECISION_HEADER.toLowerCase()]).toBe(
      JSON.stringify({ state: "unlocked", revision: decidedAt.getTime(), decidedAt: decidedAt.toISOString() }),
    );
    expect(parseLockDecision(String(res.headers[LOCK_DECISION_HEADER.toLowerCase()]))).toEqual({
      state: "unlocked",
      revision: decidedAt.getTime(),
      decidedAt: decidedAt.toISOString(),
    });
    await app.close();
  });

  it("an unknown decision (never decided) leaves the header out: an old app ignores it and a new one behaves as today", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({ ...DEVICE, lockState: null, lockDecidedAt: null });
    prismaMock.deviceCommand.findMany.mockResolvedValue([]);

    const res = await app.inject({ method: "GET", url: "/v1/devices/dev-1/commands?peek=1", headers: deviceHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.headers[LOCK_DECISION_HEADER.toLowerCase()]).toBeUndefined();
    await app.close();
  });

  it("a parent's Lock writes the decision in the command's transaction, with the command's own server time", async () => {
    const now = 1700000000000;
    prismaMock.deviceCommand.findFirst.mockResolvedValue(null);
    prismaMock.deviceCommand.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "c1", status: "pending", attempts: 0, createdAt: data.createdAt ?? new Date(now), ...data,
    }));
    await enqueueDeviceCommand("dev-1", "lock", {}, { requestedBy: "parent-1", now: () => now });

    const created = prismaMock.deviceCommand.create.mock.calls[0][0].data as { createdAt: Date };
    expect(prismaMock.device.updateMany).toHaveBeenCalledWith({
      where: { id: { in: ["dev-1"] }, OR: [{ lockDecidedAt: null }, { lockDecidedAt: { lt: created.createdAt } }] },
      data: { lockState: "locked", lockDecidedAt: created.createdAt },
    });
  });

  it("a 428 refusal carries no X-Lock-Decision: the refusal path is separate from the 200 answer", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({ ...DEVICE, lockState: "locked", lockDecidedAt: new Date("2026-12-31T07:40:00.123Z") });
    prismaMock.consentRecord.findFirst.mockResolvedValue(null); // no active consent: 428
    const res = await app.inject({ method: "GET", url: "/v1/devices/dev-1/commands?peek=1", headers: deviceHeader(app) });
    expect(res.statusCode).toBe(428);
    expect(res.headers[LOCK_DECISION_HEADER.toLowerCase()]).toBeUndefined();
    await app.close();
  });

  it("lockState and lockDecidedAt never travel in a device body, only as the poll header (F4)", async () => {
    const cleaned = sanitizeDevice({
      id: "dev-1", childId: "child-1", model: "m", pushToken: "t", lockState: "locked", lockDecidedAt: new Date(),
    }) as Record<string, unknown>;
    expect("lockState" in cleaned).toBe(false);
    expect("lockDecidedAt" in cleaned).toBe(false);
    expect("pushToken" in cleaned).toBe(false);

    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({
      ...DEVICE, model: "m", pushToken: "t", lockState: "locked", lockDecidedAt: new Date("2026-12-31T07:40:00.000Z"),
    });
    const res = await app.inject({ method: "GET", url: "/v1/devices/dev-1", headers: deviceHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().device).not.toHaveProperty("lockState");
    expect(res.json().device).not.toHaveProperty("lockDecidedAt");
    await app.close();
  });

  it("the poll header is read fresh after settle and the claim, never from the pre-settle snapshot (F6)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const staleAt = new Date("2026-12-31T07:40:00.000Z");
    const freshAt = new Date("2026-12-31T07:41:00.000Z");
    (prismaMock.device.findUnique as unknown as { mockImplementation: (fn: (args: { select?: Record<string, unknown> }) => Promise<unknown>) => void }).mockImplementation(async (args) => {
      const select = args?.select ?? {};
      if (select.lockState === true && select.lockDecidedAt === true && Object.keys(select).length === 2) {
        return { lockState: "unlocked", lockDecidedAt: freshAt };
      }
      return { ...DEVICE, lockState: "locked", lockDecidedAt: staleAt };
    });
    prismaMock.deviceCommand.findMany.mockResolvedValue([]);
    const res = await app.inject({ method: "GET", url: "/v1/devices/dev-1/commands?peek=1", headers: deviceHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.headers[LOCK_DECISION_HEADER.toLowerCase()]).toBe(
      JSON.stringify({ state: "unlocked", revision: freshAt.getTime(), decidedAt: freshAt.toISOString() }),
    );
    await app.close();
  });

  it("a fresh read that fails leaves the header out instead of a stale snapshot (F6)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const staleAt = new Date("2026-12-31T07:40:00.000Z");
    (prismaMock.device.findUnique as unknown as { mockImplementation: (fn: (args: { select?: Record<string, unknown> }) => Promise<unknown>) => void }).mockImplementation(async (args) => {
      const select = args?.select ?? {};
      if (select.lockState === true && select.lockDecidedAt === true && Object.keys(select).length === 2) {
        throw new Error("read failed");
      }
      return { ...DEVICE, lockState: "locked", lockDecidedAt: staleAt };
    });
    prismaMock.deviceCommand.findMany.mockResolvedValue([]);
    const res = await app.inject({ method: "GET", url: "/v1/devices/dev-1/commands?peek=1", headers: deviceHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.headers[LOCK_DECISION_HEADER.toLowerCase()]).toBeUndefined();
    await app.close();
  });

  it("a device gone at the fresh read leaves the header out, not the request's snapshot (F6)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const staleAt = new Date("2026-12-31T07:40:00.000Z");
    (prismaMock.device.findUnique as unknown as { mockImplementation: (fn: (args: { select?: Record<string, unknown> }) => Promise<unknown>) => void }).mockImplementation(async (args) => {
      const select = args?.select ?? {};
      if (select.lockState === true && select.lockDecidedAt === true && Object.keys(select).length === 2) {
        return null;
      }
      return { ...DEVICE, lockState: "locked", lockDecidedAt: staleAt };
    });
    prismaMock.deviceCommand.findMany.mockResolvedValue([]);
    const res = await app.inject({ method: "GET", url: "/v1/devices/dev-1/commands?peek=1", headers: deviceHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.headers[LOCK_DECISION_HEADER.toLowerCase()]).toBeUndefined();
    await app.close();
  });

  it("the end-of-protection fallback is used only where the record has no recorded decision at or after it (F5)", () => {
    const endAt = "2026-12-31T12:00:02.000Z";
    const acts = [
      { kind: "consent_withdrawn", subjectId: "child-1", at: "2026-12-31T12:00:02.000Z" },
      // The live end wrote its decision in the same transaction, with the API clock (its RestoreAct.at is DB time).
      { kind: "lock_decided", subjectId: "dev-1", at: "2026-12-31T12:00:02.300Z" },
    ];
    expect(shouldWriteEndFallback(acts, "dev-1", endAt), "no act-time fallback where the record already has the end's decision").toBe(false);
    expect(shouldWriteEndFallback(acts, "dev-2", endAt), "a device with no recorded decision (legacy end) falls back to the act's own time").toBe(true);
    expect(shouldWriteEndFallback([], "dev-1", endAt)).toBe(true);

    // The helper compares the record clock (`at`) of the recorded act with the end act's, as intended: the
    // decision's own timestamp in `detail` is applied by the lock_decided step and plays no part here. A decision
    // act recorded before the end falls back even when its detail time is later ...
    const earlierActLaterDetail = [
      { kind: "lock_decided", subjectId: "dev-1", at: "2026-12-31T12:00:01.000Z", detail: { lockState: "locked", lockDecidedAt: "2026-12-31T12:00:09.000Z" } },
    ];
    expect(shouldWriteEndFallback(earlierActLaterDetail, "dev-1", endAt), "recorded before the end: the fallback still applies").toBe(true);
    // ... and a decision act recorded at the end's own time blocks the fallback even when its detail time is earlier.
    const atEndEarlierDetail = [
      { kind: "lock_decided", subjectId: "dev-1", at: endAt, detail: { lockState: "locked", lockDecidedAt: "2026-12-31T12:00:00.000Z" } },
    ];
    expect(shouldWriteEndFallback(atEndEarlierDetail, "dev-1", endAt), "recorded at the end: no fallback").toBe(false);
    // Another device's recorded decision never blocks this device's fallback.
    const otherDevice = [
      { kind: "lock_decided", subjectId: "dev-2", at: "2026-12-31T12:00:05.000Z", detail: { lockState: "locked", lockDecidedAt: "2026-12-31T12:00:05.000Z" } },
    ];
    expect(shouldWriteEndFallback(otherDevice, "dev-1", endAt), "another device's decision does not count").toBe(true);
  });

  it("commands outside the lock pair write no decision", async () => {
    prismaMock.deviceCommand.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "c1", status: "pending", attempts: 0, createdAt: data.createdAt ?? new Date(1700000000000), ...data,
    }));
    await enqueueDeviceCommand("dev-1", "ring", {}, { requestedBy: "parent-1", now: () => 1700000000000 });
    expect(prismaMock.device.updateMany).not.toHaveBeenCalled();
  });

  it("the lock pair maps to the decision and anything else to none; malformed values read as unknown", () => {
    expect(lockStateOf("lock")).toBe("locked");
    expect(lockStateOf("unlock")).toBe("unlocked");
    for (const type of ["ring", "pause", "resume", "pause_internet", "resume_internet", "rules_updated"]) {
      expect(lockStateOf(type)).toBeNull();
    }
    expect(formatLockDecision(null)).toBeNull();
    expect(formatLockDecision({ lockState: null, lockDecidedAt: new Date(0) })).toBeNull();
    expect(formatLockDecision({ lockState: "locked", lockDecidedAt: null })).toBeNull();
    expect(formatLockDecision({ lockState: "other", lockDecidedAt: new Date(0) })).toBeNull();
    expect(parseLockDecision(undefined)).toBeNull();
    expect(parseLockDecision("")).toBeNull();
    expect(parseLockDecision("not json")).toBeNull();
    expect(parseLockDecision("\"2026-12-31T07:40:00.123Z\"")).toBeNull();
    expect(parseLockDecision(JSON.stringify({ state: "open", revision: 1, decidedAt: "x" }))).toBeNull();
    expect(parseLockDecision(JSON.stringify({ state: "locked", revision: "1", decidedAt: "x" }))).toBeNull();
  });
});
