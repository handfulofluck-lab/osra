import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import Fastify, { type FastifyInstance } from "fastify";
import fastifyJwt from "@fastify/jwt";
import { controlsRoutes } from "../src/routes/controls.js";
import { enqueueDeviceCommand } from "../src/lib/deviceCommands.js";
import { wakeDeviceDetached } from "../src/lib/push/notify.js";
import { authHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("../src/lib/push/notify.js", () => ({
  wakeDeviceDetached: vi.fn(),
  wakeRevokedDeviceDetached: vi.fn(),
}));

const CHILD = { id: "child-1", familyId: "fam-1" };
const T0 = new Date("2026-12-15T20:00:00.000Z").getTime();
const at = (ms: number) => new Date(T0 + ms);
const FUTURE = at(3_600_000);
const PAST = at(-60_000);

type Row = { id: string; deviceId: string; type: string; status: string; expiresAt: Date; createdAt: Date; payload?: unknown };

async function buildApp(): Promise<FastifyInstance> {
  const app = Fastify({ logger: false });
  await app.register(fastifyJwt, { secret: "test-secret" });
  await app.register(controlsRoutes, { prefix: "/v1/controls" });
  await app.ready();
  return app;
}

interface Wire {
  operation?: Record<string, unknown> | null;
  paired?: string[];
  targetCommands?: Row[];
  allInternetCommands?: Row[];
}

function wire({ operation = null, paired = ["dev-1"], targetCommands = [], allInternetCommands = [] }: Wire) {
  prismaMock.child.findUnique.mockResolvedValue(CHILD);
  prismaMock.$queryRaw.mockResolvedValue([{ id: CHILD.id }]);
  prismaMock.childInternetOperation.findUnique.mockResolvedValue(operation);
  prismaMock.childInternetOperation.upsert.mockImplementation(async ({ create }: any) => {
    const saved = { ...create };
    prismaMock.childInternetOperation.findUnique.mockResolvedValue(saved);
    return saved;
  });
  prismaMock.device.findMany.mockResolvedValue(paired.map((id) => ({ id })));
  prismaMock.deviceCommand.findMany.mockImplementation(async (args: any) => {
    const where = args?.where ?? {};
    if (where.id?.in) return targetCommands.filter((c) => where.id.in.includes(c.id));
    if (where.OR) {
      return allInternetCommands.filter((c) =>
        where.OR.some(
          (o: any) =>
            o.deviceId === c.deviceId &&
            (!o.createdAt?.gt || c.createdAt.getTime() > o.createdAt.gt.getTime()),
        ),
      );
    }
    if (where.deviceId?.in) return allInternetCommands.filter((c) => where.deviceId.in.includes(c.deviceId));
    return [];
  });
  let seq = 0;
  prismaMock.deviceCommand.createManyAndReturn.mockImplementation(async ({ data }: any) =>
    data.map((d: any) => {
      seq += 1;
      return { id: `new-cmd-${seq}`, status: "pending", attempts: 0, ...d };
    }),
  );
  prismaMock.$transaction.mockImplementation((arg: any) =>
    typeof arg === "function" ? arg(prismaMock) : Promise.all(arg),
  );
}

function operation(overrides: Record<string, unknown> = {}) {
  return {
    id: "op-1",
    childId: "child-1",
    generation: 1,
    desiredPaused: true,
    requestedAt: at(-1000),
    targets: [{ deviceId: "dev-1", commandId: "cmd-1" }],
    ...overrides,
  };
}

function target(overrides: Partial<Row> = {}): Row {
  return {
    id: "cmd-1",
    deviceId: "dev-1",
    type: "pause_internet",
    status: "failed",
    expiresAt: FUTURE,
    createdAt: PAST,
    ...overrides,
  };
}

const RETRY_BODY = { retryOf: { requestId: "op-1", generation: 1 } };

describe("#969 conditional group retry and capability flags", () => {
  beforeEach(() => {
    resetPrismaMock();
    // Freeze Date at T0 so fixed fixture expiries never age with the real clock; ordering tests
    // set their own explicit times and afterEach restores real timers.
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(T0);
    vi.mocked(wakeDeviceDetached).mockClear();
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllEnvs();
  });

  it.each([
    ["null", { retryOf: null }],
    ["string", { retryOf: "op-1" }],
    ["missing generation", { retryOf: { requestId: "op-1" } }],
    ["blank requestId", { retryOf: { requestId: "   ", generation: 1 } }],
    ["non-integer generation", { retryOf: { requestId: "op-1", generation: 1.5 } }],
    ["zero generation", { retryOf: { requestId: "op-1", generation: 0 } }],
    ["extra field", { retryOf: { requestId: "op-1", generation: 1, extra: true } }],
  ])("400 malformed retryOf (%s) writes nothing", async (_label, body) => {
    wire({ operation: operation(), targetCommands: [target()] });
    const app = await buildApp();
    try {
      const res = await app.inject({
        method: "POST",
        url: "/v1/controls/children/child-1/pause",
        headers: authHeader(app),
        payload: body,
      });
      expect(res.statusCode).toBe(400);
      expect(res.json()).toEqual({ error: "invalid_retry_of" });
      expect(prismaMock.$transaction).not.toHaveBeenCalled();
      expect(prismaMock.deviceCommand.createManyAndReturn).not.toHaveBeenCalled();
    } finally {
      await app.close();
    }
  });

  it("fresh action without retryOf keeps the unchanged response and still writes", async () => {
    wire({ operation: null });
    const app = await buildApp();
    try {
      const res = await app.inject({
        method: "POST",
        url: "/v1/controls/children/child-1/pause",
        headers: authHeader(app),
        payload: {},
      });
      expect(res.statusCode).toBe(200);
      expect(res.json()).toEqual({ childId: "child-1", paused: true });
      expect(prismaMock.deviceCommand.createManyAndReturn).toHaveBeenCalledTimes(1);
    } finally {
      await app.close();
    }
  });

  it("matching retry succeeds with retryChecked, new requestId and generation", async () => {
    wire({ operation: operation(), targetCommands: [target()] });
    const app = await buildApp();
    try {
      const res = await app.inject({
        method: "POST",
        url: "/v1/controls/children/child-1/pause",
        headers: authHeader(app),
        payload: RETRY_BODY,
      });
      expect(res.statusCode).toBe(200);
      expect(res.json()).toEqual({
        childId: "child-1",
        paused: true,
        retryChecked: true,
        requestId: expect.any(String),
        generation: 2,
      });
      const written = prismaMock.childInternetOperation.upsert.mock.calls.at(-1)![0].create as {
        id: string;
        generation: number;
      };
      expect(res.json().requestId).toBe(written.id);
      expect(res.json().requestId).not.toBe("op-1");
      const nextStatus = await app.inject({
        url: "/v1/controls/children/child-1/status",
        headers: authHeader(app),
      });
      expect(nextStatus.statusCode).toBe(200);
      expect(nextStatus.json().internetRequest.id).toBe(res.json().requestId);
      expect(nextStatus.json().internetRequest.generation).toBe(2);
      expect(prismaMock.deviceCommand.createManyAndReturn).toHaveBeenCalledTimes(1);
    } finally {
      await app.close();
    }
  });

  it("old client without retryOf never receives retryChecked", async () => {
    wire({ operation: operation() });
    const app = await buildApp();
    try {
      const res = await app.inject({
        method: "POST",
        url: "/v1/controls/children/child-1/resume",
        headers: authHeader(app),
        payload: {},
      });
      expect(res.statusCode).toBe(200);
      expect(res.json()).toEqual({ childId: "child-1", paused: false });
    } finally {
      await app.close();
    }
  });

  it.each(["/pause", "/pause-internet", "/resume", "/resume-internet"])(
    "%s: generation-only mismatch returns 409 retry_stale with zero writes and no wakeup",
    async (path) => {
      const paused = path.includes("pause");
      wire({
        operation: operation({ id: "op-1", generation: 2, desiredPaused: paused }),
        targetCommands: [target({ type: paused ? "pause_internet" : "resume_internet" })],
      });
      const app = await buildApp();
      try {
        const res = await app.inject({
          method: "POST",
          url: `/v1/controls/children/child-1${path}`,
          headers: authHeader(app),
          payload: RETRY_BODY,
        });
        expect(res.statusCode).toBe(409);
        expect(res.json()).toEqual({ error: "retry_stale" });
        expect(prismaMock.deviceCommand.createManyAndReturn).not.toHaveBeenCalled();
        expect(prismaMock.childInternetOperation.upsert).not.toHaveBeenCalled();
        expect(wakeDeviceDetached).not.toHaveBeenCalled();
      } finally {
        await app.close();
      }
    },
  );

  it.each([
    ["ID-only mismatch with matching action", { operation: operation({ id: "op-2", generation: 1, desiredPaused: true }), path: "/pause", body: { retryOf: { requestId: "op-1", generation: 1 } } }],
    ["generation-only mismatch", { operation: operation({ id: "op-1", generation: 2, desiredPaused: true }), path: "/pause", body: { retryOf: { requestId: "op-1", generation: 1 } } }],
    ["wrong action with matching ID and generation", { operation: operation({ id: "op-1", generation: 1, desiredPaused: true }), path: "/resume", body: { retryOf: { requestId: "op-1", generation: 1 } } }],
  ])("stale alias: %s returns 409 with zero writes and zero wake calls", async (_label, spec: any) => {
    wire({
      operation: spec.operation,
      targetCommands: [target({ type: spec.path.includes("resume") ? "resume_internet" : "pause_internet" })],
    });
    const app = await buildApp();
    try {
      const res = await app.inject({
        method: "POST",
        url: `/v1/controls/children/child-1${spec.path}`,
        headers: authHeader(app),
        payload: spec.body,
      });
      expect(res.statusCode).toBe(409);
      expect(res.json()).toEqual({ error: "retry_stale" });
      expect(prismaMock.deviceCommand.createManyAndReturn).not.toHaveBeenCalled();
      expect(prismaMock.childInternetOperation.upsert).not.toHaveBeenCalled();
      expect(wakeDeviceDetached).not.toHaveBeenCalled();
    } finally {
      await app.close();
    }
  });

  it.each([
    { stored: "delivered", expiredStatus: "unconfirmed" },
    { stored: "pending", expiredStatus: "expired" },
  ])(
    "retry eligibility transitions exactly at expiry for $stored -> $expiredStatus with new generation on success",
    async ({ stored }) => {
      const expiresAt = at(60_000);
      wire({
        operation: operation(),
        targetCommands: [target({ status: stored, expiresAt })],
      });
      const app = await buildApp();
      try {
        vi.setSystemTime(expiresAt.getTime() - 1);
        const before = await app.inject({
          method: "POST",
          url: "/v1/controls/children/child-1/pause",
          headers: authHeader(app),
          payload: RETRY_BODY,
        });
        expect(before.statusCode).toBe(409);
        expect(wakeDeviceDetached).not.toHaveBeenCalled();

        vi.setSystemTime(expiresAt.getTime());
        const atExpiry = await app.inject({
          method: "POST",
          url: "/v1/controls/children/child-1/pause",
          headers: authHeader(app),
          payload: RETRY_BODY,
        });
        expect(atExpiry.statusCode).toBe(200);
        expect(atExpiry.json()).toMatchObject({ retryChecked: true, generation: 2 });
        expect(prismaMock.deviceCommand.createManyAndReturn).toHaveBeenCalledTimes(1);
      } finally {
        await app.close();
      }
    },
  );

  it.each([
    ["wrong action", { operation: operation({ desiredPaused: true }), body: { retryOf: { requestId: "op-1", generation: 1 } }, path: "/resume" }],
    ["roster addition", { operation: operation(), paired: ["dev-1", "dev-2"] }],
    ["roster replacement", { operation: operation(), paired: ["dev-2"] }],
    ["fully acked", { operation: operation(), targetCommands: [target({ status: "acked" })] }],
    ["still pending", { operation: operation(), targetCommands: [target({ status: "pending" })] }],
    ["delivered before expiry", { operation: operation(), targetCommands: [target({ status: "delivered" })] }],
    ["newer per-device command", {
      operation: operation(),
      targetCommands: [target()],
      allInternetCommands: [target({ id: "cmd-new", type: "resume_internet", status: "pending", createdAt: at(-500) })],
    }],
  ])("eligibility: %s returns 409 with zero rows", async (_label, spec: any) => {
    wire(spec);
    const app = await buildApp();
    try {
      const res = await app.inject({
        method: "POST",
        url: `/v1/controls/children/child-1${spec.path ?? "/pause"}`,
        headers: authHeader(app),
        payload: spec.body ?? RETRY_BODY,
      });
      expect(res.statusCode).toBe(409);
      expect(res.json()).toEqual({ error: "retry_stale" });
      expect(prismaMock.deviceCommand.createManyAndReturn).not.toHaveBeenCalled();
    } finally {
      await app.close();
    }
  });

  it("eligibility: equal-timestamp newer command is not strictly newer and retry succeeds", async () => {
    const targetRow = target({ createdAt: at(100) });
    wire({
      operation: operation(),
      targetCommands: [targetRow],
      allInternetCommands: [targetRow, target({ id: "cmd-equal", createdAt: at(100), type: "resume_internet", status: "pending" })],
    });
    const app = await buildApp();
    try {
      const res = await app.inject({
        method: "POST",
        url: "/v1/controls/children/child-1/pause",
        headers: authHeader(app),
        payload: RETRY_BODY,
      });
      expect(res.statusCode).toBe(200);
      expect(res.json().retryChecked).toBe(true);
    } finally {
      await app.close();
    }
  });

  it("reject-all switch turns a well-formed current retry into 409 with zero writes, fresh action unaffected", async () => {
    vi.stubEnv("INTERNET_CONDITIONAL_RETRY_REJECT_ALL", "1");
    wire({ operation: operation(), targetCommands: [target()] });
    const app = await buildApp();
    try {
      const retry = await app.inject({
        method: "POST",
        url: "/v1/controls/children/child-1/pause",
        headers: authHeader(app),
        payload: RETRY_BODY,
      });
      expect(retry.statusCode).toBe(409);
      expect(retry.json()).toEqual({ error: "retry_stale" });
      expect(prismaMock.deviceCommand.createManyAndReturn).not.toHaveBeenCalled();

      const fresh = await app.inject({
        method: "POST",
        url: "/v1/controls/children/child-1/pause",
        headers: authHeader(app),
        payload: {},
      });
      expect(fresh.statusCode).toBe(200);
      expect(fresh.json()).toEqual({ childId: "child-1", paused: true });
    } finally {
      vi.unstubAllEnvs();
      await app.close();
    }
  });

  it("advertises conditionalRetry exactly 1 only when the flag is on; absent otherwise", async () => {
    const op = operation({ targets: [{ deviceId: "dev-1", commandId: "cmd-1" }] });
    wire({ operation: op, targetCommands: [target()] });
    const app = await buildApp();
    try {
      const status = () => app.inject({ url: "/v1/controls/children/child-1/status", headers: authHeader(app) });
      const absent = await status();
      expect(absent.statusCode).toBe(200);
      expect(absent.json().internetRequest).not.toHaveProperty("conditionalRetry");

      vi.stubEnv("INTERNET_CONDITIONAL_RETRY_ADVERTISE", "0");
      const zero = await status();
      expect(zero.json().internetRequest).not.toHaveProperty("conditionalRetry");

      vi.stubEnv("INTERNET_CONDITIONAL_RETRY_ADVERTISE", "1");
      const on = await status();
      expect(on.json().internetRequest.conditionalRetry).toBe(1);
    } finally {
      vi.unstubAllEnvs();
      await app.close();
    }
  });

  it("group timestamp is max(now, previous operation + 1 ms, latest internet command on every target + 1 ms)", async () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(at(1000));
    wire({
      operation: operation({ requestedAt: at(-1000) }),
      paired: ["dev-1", "dev-2"],
      allInternetCommands: [
        target({ id: "old-1", deviceId: "dev-1", createdAt: at(4000) }),
        target({ id: "old-2", deviceId: "dev-2", createdAt: at(9000) }),
      ],
    });
    const app = await buildApp();
    try {
      const res = await app.inject({
        method: "POST",
        url: "/v1/controls/children/child-1/pause",
        headers: authHeader(app),
        payload: {},
      });
      expect(res.statusCode).toBe(200);
      const data = prismaMock.deviceCommand.createManyAndReturn.mock.calls[0][0].data as Array<{ createdAt: Date }>;
      expect(data).toHaveLength(2);
      expect(data[0].createdAt.getTime()).toBe(at(9001).getTime());
    } finally {
      await app.close();
    }
  });

  it("backwards clock still orders after the previous group and latest command", async () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(at(-100000));
    wire({
      operation: operation({ requestedAt: at(20000) }),
      allInternetCommands: [target({ id: "old-1", createdAt: at(5000) })],
    });
    const app = await buildApp();
    try {
      const res = await app.inject({
        method: "POST",
        url: "/v1/controls/children/child-1/pause",
        headers: authHeader(app),
        payload: {},
      });
      expect(res.statusCode).toBe(200);
      const data = prismaMock.deviceCommand.createManyAndReturn.mock.calls[0][0].data as Array<{ createdAt: Date }>;
      expect(data[0].createdAt.getTime()).toBe(at(20001).getTime());
    } finally {
      await app.close();
    }
  });

  it("per-device internet enqueue locks the child row and uses max(now, latest device internet command + 1 ms)", async () => {
    prismaMock.device.findUnique.mockResolvedValue({ childId: "child-1", pairedAt: new Date(T0) });
    prismaMock.$transaction.mockImplementation((arg: any) =>
      typeof arg === "function" ? arg(prismaMock) : Promise.all(arg),
    );
    prismaMock.deviceCommand.findFirst.mockResolvedValue({ createdAt: at(8000) });
    prismaMock.$executeRaw.mockResolvedValue(0);
    const msg = await enqueueDeviceCommand("dev-1", "pause_internet", {}, { requestedBy: "parent-1", now: () => at(3000) });
    expect(msg).toBeTruthy();
    const createData = prismaMock.deviceCommand.create.mock.calls.at(-1)![0].data as { createdAt: Date };
    expect(createData.createdAt.getTime()).toBe(at(8001).getTime());
    expect(prismaMock.$queryRaw).toHaveBeenCalled();
  });
});
