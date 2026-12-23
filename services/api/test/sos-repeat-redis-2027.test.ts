import { createServer, type AddressInfo, type Server, type Socket } from "node:net";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { prismaMock, resetPrismaMock } from "./helpers.js";

/**
 * #2027: SOS repeats with the real Redis client and no Redis behind it, once stopped and once accepting
 * connections without ever answering. Mutant: keep the 10 minutes in Redis, or wait for it without a limit.
 */
vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
const notify = vi.hoisted(() => vi.fn(async () => undefined));
vi.mock("../src/lib/push/notify.js", () => ({ notifyParentsOfAlert: notify }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

const START = Date.parse("2026-12-23T10:00:00.000Z");
const at = (minute: number) => new Date(START + minute * 60_000);

async function listen(): Promise<{ server: Server; sockets: Socket[]; port: number }> {
  const sockets: Socket[] = [];
  const server = createServer((socket) => {
    socket.on("error", () => undefined);
    sockets.push(socket);
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  return { server, sockets, port: (server.address() as AddressInfo).port };
}

describe("SOS repeats without a working Redis (#2027)", () => {
  const redisUrl = process.env.REDIS_URL;
  beforeEach(() => {
    resetPrismaMock();
    vi.resetModules();
    notify.mockClear();
  });
  afterEach(() => {
    vi.restoreAllMocks();
    if (redisUrl === undefined) delete process.env.REDIS_URL;
    else process.env.REDIS_URL = redisUrl;
  });

  it.each(["stopped", "never answers"])("Redis %s: nothing is sent, and one line per 10 minutes", async (how) => {
    const { server, sockets, port } = await listen();
    if (how === "stopped") await new Promise((resolve) => server.close(resolve));
    process.env.REDIS_URL = `redis://127.0.0.1:${port}`;
    const { getRedis } = await import("../src/redis.js");
    const { initialSosMetadata } = await import("../src/lib/sosDelivery.js");
    const { runSosReminderSweep } = await import("../src/jobs/sosReminder.js");
    const row = {
      id: "sos-1",
      childId: "child-1",
      category: "sos",
      acknowledged: false,
      heldDuringSetup: false,
      createdAt: at(0),
      metadata: initialSosMetadata({}, at(0).toISOString()),
      child: { familyId: "fam-1", displayName: "Lina" },
    };
    prismaMock.alert.findUnique.mockResolvedValue(row);
    const lines: string[] = [];
    vi.spyOn(console, "error").mockImplementation((line: unknown) => void lines.push(String(line)));
    try {
      prismaMock.alert.findMany.mockResolvedValue([]);
      await runSosReminderSweep(at(2));
      expect(lines).toEqual([]);
      prismaMock.alert.findMany.mockResolvedValue([row]);
      for (const minute of [2, 2.5, 12]) expect((await runSosReminderSweep(at(minute))).pushed).toEqual([]);
      expect(lines.map((line) => JSON.parse(line))).toEqual([
        { event: "sos_repeat_blocked", channel: "app", dueMinute: 2 },
        { event: "sos_repeat_blocked", channel: "app", dueMinute: 12 },
      ]);
      expect(notify).not.toHaveBeenCalled();
    } finally {
      getRedis().disconnect();
      for (const socket of sockets) socket.destroy();
      server.close();
    }
  }, 30_000);
});
