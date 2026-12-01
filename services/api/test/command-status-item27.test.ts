import Fastify from "fastify";
import fastifyJwt from "@fastify/jwt";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * #1305 Item 27: command delivery visibility & status-only fetch/ack logging.
 */
describe("Item 27 — command fetch/ack logging and command_delivered realtime event", () => {
  const DEVICE = {
    id: "dev-1",
    childId: "child-1",
    platform: "android",
    pushToken: null,
    lastSeen: new Date(),
    child: { id: "child-1", familyId: "fam-1" },
  };

  let infoSpy: ReturnType<typeof vi.spyOn>;

  beforeEach(() => {
    resetPrismaMock();
    (getRedis() as unknown as MockRedis).publish.mockClear();
    infoSpy = vi.spyOn(console, "info").mockImplementation(() => {});
  });

  afterEach(() => {
    infoSpy.mockRestore();
  });

  it("publishes command_delivered and logs status-only fetch line (no payload/code) when commands are claimed", async () => {
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null, expiresAt: null });
    prismaMock.$executeRaw.mockResolvedValue(0);
    prismaMock.$queryRaw.mockResolvedValue([
      {
        id: "cmd-1",
        deviceId: "dev-1",
        type: "show_reset_code",
        payload: { code: "87654321" },
        status: "delivered",
        createdAt: new Date("2026-12-01T07:00:00Z"),
        expiresAt: new Date("2026-12-01T07:10:00Z"),
        attempts: 1,
      },
      {
        id: "cmd-2",
        deviceId: "dev-1",
        type: "bonus_time",
        payload: { minutes: 15 },
        status: "delivered",
        createdAt: new Date("2026-12-01T07:00:01Z"),
        expiresAt: new Date("2026-12-01T08:00:01Z"),
        attempts: 1,
      },
    ]);

    const redis = getRedis() as unknown as MockRedis;
    const published: Array<{ channel: string; payload: Record<string, unknown> }> = [];
    redis.publish.mockImplementation(async (channel: string, raw: string) => {
      published.push({ channel, payload: JSON.parse(raw) });
      return 1;
    });

    const app = await buildApp(deviceRoutes, "/v1/devices");
    const res = await app.inject({
      method: "GET",
      url: "/v1/devices/dev-1/commands?ack=1",
      headers: deviceHeader(app),
    });

    expect(res.statusCode).toBe(200);
    expect(res.json()).toHaveLength(2);

    const deliveredEvent = published.find((p) => p.channel === "family:fam-1:events" && p.payload.type === "command_delivered");
    expect(deliveredEvent).toBeDefined();
    expect(deliveredEvent?.payload.payload).toEqual({
      deviceId: "dev-1",
      count: 2,
      commandIds: ["cmd-1", "cmd-2"],
      childId: "child-1",
    });
    expect(JSON.stringify(deliveredEvent)).not.toContain("87654321");

    const fetchLog = infoSpy.mock.calls.map((c) => String(c[0])).find((s) => s.includes("[commands] fetch"));
    expect(fetchLog).toBe("[commands] fetch device=dev-1 count=2 ackCapable=true types=show_reset_code,bonus_time");
    expect(fetchLog).not.toContain("87654321");
    await app.close();
  });

  it("does not publish command_delivered or log noisy fetch lines when 0 commands are pending", async () => {
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null, expiresAt: null });
    prismaMock.$executeRaw.mockResolvedValue(0);
    prismaMock.$queryRaw.mockResolvedValue([]);

    const redis = getRedis() as unknown as MockRedis;
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const res = await app.inject({
      method: "GET",
      url: "/v1/devices/dev-1/commands?ack=1",
      headers: deviceHeader(app),
    });

    expect(res.statusCode).toBe(200);
    expect(redis.publish).not.toHaveBeenCalled();
    expect(infoSpy.mock.calls.some((c) => String(c[0]).includes("[commands] fetch"))).toBe(false);
    await app.close();
  });

  it("logs status-only ack lines on both 200 and 404 without leaking detail payloads", async () => {
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.deviceCommand.updateMany.mockResolvedValueOnce({ count: 1 }).mockResolvedValueOnce({ count: 0 });
    prismaMock.deviceCommand.findUnique.mockResolvedValue({
      id: "cmd-1",
      deviceId: "dev-1",
      type: "lock",
      status: "acked",
    });

    const app = await buildApp(deviceRoutes, "/v1/devices");
    const okRes = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/commands/cmd-1/ack",
      headers: deviceHeader(app),
      payload: { status: "ok", detail: { secretNote: "do-not-log-this" } },
    });
    expect(okRes.statusCode).toBe(200);

    prismaMock.deviceCommand.updateMany.mockResolvedValueOnce({ count: 0 });
    const missRes = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/commands/cmd-missing/ack",
      headers: deviceHeader(app),
      payload: { status: "failed" },
    });
    expect(missRes.statusCode).toBe(404);

    const logs = infoSpy.mock.calls.map((c) => String(c[0]));
    expect(logs).toContain("[commands] ack device=dev-1 commandId=cmd-1 type=lock status=acked");
    expect(logs).toContain("[commands] ack device=dev-1 commandId=cmd-missing outcome=not_delivered status=failed");
    expect(logs.join("\n")).not.toContain("do-not-log-this");
    await app.close();
  });

  it("logs closed status fields on Redis publish failure and never leaks synthetic exception messages", async () => {
    const secret = "SYNTHETIC_REDIS_SECRET_777";
    const warnLines: string[] = [];
    const app = Fastify({
      logger: {
        level: "warn",
        stream: {
          write(line: string) {
            warnLines.push(line);
          },
        },
      },
    });
    await app.register(fastifyJwt, { secret: "test-secret" });
    await app.register(deviceRoutes, { prefix: "/v1/devices" });
    await app.ready();

    const redis = getRedis() as unknown as MockRedis;
    redis.publish.mockRejectedValue(new Error(secret));

    // 1) command_delivered publish failure on GET /:id/commands
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null, expiresAt: null });
    prismaMock.$executeRaw.mockResolvedValue(0);
    prismaMock.$queryRaw.mockResolvedValue([
      {
        id: "cmd-deliv-1",
        deviceId: "dev-1",
        type: "lock",
        payload: {},
        status: "delivered",
        createdAt: new Date("2026-12-01T07:00:00Z"),
        expiresAt: new Date("2026-12-01T08:00:00Z"),
        attempts: 1,
      },
    ]);

    const fetchRes = await app.inject({
      method: "GET",
      url: "/v1/devices/dev-1/commands?ack=1",
      headers: deviceHeader(app),
    });
    expect(fetchRes.statusCode).toBe(200);

    // 2) command_acked publish failure on POST /:id/commands/:commandId/ack
    prismaMock.deviceCommand.updateMany.mockResolvedValueOnce({ count: 1 });
    prismaMock.deviceCommand.findUnique.mockResolvedValue({
      id: "cmd-deliv-1",
      deviceId: "dev-1",
      type: "lock",
      status: "acked",
    });

    const ackRes = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/commands/cmd-deliv-1/ack",
      headers: deviceHeader(app),
      payload: { status: "ok" },
    });
    expect(ackRes.statusCode).toBe(200);

    // Flush microtasks for fire-and-forget publish catch handlers
    await new Promise((r) => setTimeout(r, 20));

    const combined = warnLines.join("\n");
    expect(combined).toContain("command_delivered publish failed");
    expect(combined).toContain("command_acked publish failed");
    expect(combined).toContain('"errorKind":"Error"');
    expect(combined).toContain('"deviceId":"dev-1"');
    // Mutant: pass raw `{ err }` to req.log.warn and Pino serializes err.message containing `secret`.
    expect(combined).not.toContain(secret);
    expect(combined).not.toContain('"err":');
    await app.close();
  });
});
