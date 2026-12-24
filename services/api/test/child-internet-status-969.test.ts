import { beforeEach, describe, expect, it, vi } from "vitest";
import { resetPrismaMock, prismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("../src/redis.js", () => ({
  publishJson: vi.fn(async () => undefined),
}));
vi.mock("../src/lib/push/notify.js", () => ({
  wakeDeviceDetached: vi.fn(),
}));

const { latestChildInternet } = await import("../src/lib/childInternet.js");
const { effectiveCommandStatus, listDeviceCommands } = await import("../src/lib/deviceCommands.js");

const T0 = new Date("2026-12-15T12:00:00.000Z").getTime();
const at = (offsetMs: number) => new Date(T0 + offsetMs);
const FUTURE = at(60 * 60 * 1000);
const PAST = at(-60 * 60 * 1000);

type Row = {
  id: string;
  deviceId: string;
  type: string;
  status: string;
  expiresAt: Date;
  createdAt: Date;
};

function row(id: string, deviceId: string, type: string, status: string, createdAt: Date, expiresAt = FUTURE): Row {
  return { id, deviceId, type, status, createdAt, expiresAt };
}

function wire(operation: {
  desiredPaused: boolean;
  targets: Array<{ deviceId: string; commandId: string }>;
}, pairedDeviceIds: string[], targetRows: Row[], newerRows: Row[]) {
  prismaMock.childInternetOperation.findUnique.mockResolvedValue({
    id: "op-1",
    childId: "child-1",
    generation: 1,
    requestedAt: at(-1000),
    ...operation,
  });
  prismaMock.device.findMany.mockResolvedValue(pairedDeviceIds.map((id) => ({ id })));
  prismaMock.deviceCommand.findMany.mockImplementation(async (args: any) => {
    if (args?.where?.id?.in) {
      const ids = new Set(args.where.id.in as string[]);
      return targetRows.filter((r) => ids.has(r.id));
    }
    const ors = (args?.where?.OR ?? []) as Array<{ deviceId: string; createdAt?: { gt?: Date } }>;
    return newerRows.filter((r) =>
      ors.some(
        (o) =>
          o.deviceId === r.deviceId &&
          (!o.createdAt?.gt || r.createdAt.getTime() > o.createdAt.gt.getTime()),
      ),
    );
  });
}

function deviceOf(result: Awaited<ReturnType<typeof latestChildInternet>>, deviceId: string) {
  return result!.internetRequest.devices.find((d) => d.deviceId === deviceId) as Record<string, unknown>;
}

describe("#969 A1/A2 status contract", () => {
  beforeEach(() => {
    resetPrismaMock();
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(T0);
  });

  it("A1: maps pending/delivered at the exact expiry boundary, and 1 ms before", () => {
    expect(effectiveCommandStatus("pending", at(0), T0)).toBe("expired");
    expect(effectiveCommandStatus("delivered", at(0), T0)).toBe("unconfirmed");
    expect(effectiveCommandStatus("pending", at(1), T0)).toBe("pending");
    expect(effectiveCommandStatus("delivered", at(1), T0)).toBe("delivered");
    expect(effectiveCommandStatus("acked", PAST, T0)).toBe("acked");
    expect(effectiveCommandStatus("failed", PAST, T0)).toBe("failed");
  });

  it.each([
    { stored: "delivered", expiredStatus: "unconfirmed" },
    { stored: "pending", expiredStatus: "expired" },
  ])("A4 case 1/2: sole device $stored expires to $expiredStatus", async ({ stored, expiredStatus }) => {
    wire(
      { desiredPaused: true, targets: [{ deviceId: "dev-1", commandId: "cmd-1" }] },
      ["dev-1"],
      [row("cmd-1", "dev-1", "pause_internet", stored, at(0), at(10))],
      [],
    );

    vi.setSystemTime(at(9));
    const before = await latestChildInternet("child-1");
    expect(deviceOf(before, "dev-1")).toEqual({ deviceId: "dev-1", commandId: "cmd-1", status: stored });

    vi.setSystemTime(at(10));
    const atExpiry = await latestChildInternet("child-1");
    expect(deviceOf(atExpiry, "dev-1")).toEqual({ deviceId: "dev-1", commandId: "cmd-1", status: expiredStatus });
  });

  it("A4 case 3: acked child-wide pause then per-device resume pending is supersededBy", async () => {
    wire(
      { desiredPaused: true, targets: [{ deviceId: "dev-1", commandId: "cmd-pause" }] },
      ["dev-1"],
      [row("cmd-pause", "dev-1", "pause_internet", "acked", at(-10))],
      [row("cmd-resume", "dev-1", "resume_internet", "pending", at(0))],
    );

    const result = await latestChildInternet("child-1");
    expect(deviceOf(result, "dev-1")).toEqual({
      deviceId: "dev-1",
      commandId: "cmd-pause",
      status: "acked",
      supersededBy: { commandId: "cmd-resume", type: "resume_internet", status: "pending" },
    });
  });

  it("A4 case 4: two devices acked, per-device resume on B marks only B superseded", async () => {
    wire(
      {
        desiredPaused: true,
        targets: [
          { deviceId: "dev-1", commandId: "cmd-1" },
          { deviceId: "dev-2", commandId: "cmd-2" },
        ],
      },
      ["dev-1", "dev-2"],
      [
        row("cmd-1", "dev-1", "pause_internet", "acked", at(-10)),
        row("cmd-2", "dev-2", "pause_internet", "acked", at(-10)),
      ],
      [row("cmd-3", "dev-2", "resume_internet", "pending", at(0))],
    );

    const result = await latestChildInternet("child-1");
    expect(deviceOf(result, "dev-1")).toEqual({ deviceId: "dev-1", commandId: "cmd-1", status: "acked" });
    expect(deviceOf(result, "dev-2")).toEqual({
      deviceId: "dev-2",
      commandId: "cmd-2",
      status: "acked",
      supersededBy: { commandId: "cmd-3", type: "resume_internet", status: "pending" },
    });
  });

  it("A4 case 5: delivered target with a resume before expiry keeps delivered and is supersededBy", async () => {
    wire(
      {
        desiredPaused: true,
        targets: [
          { deviceId: "dev-1", commandId: "cmd-1" },
          { deviceId: "dev-2", commandId: "cmd-2" },
        ],
      },
      ["dev-1", "dev-2"],
      [
        row("cmd-1", "dev-1", "pause_internet", "acked", at(-10)),
        row("cmd-2", "dev-2", "pause_internet", "delivered", at(-10), at(5000)),
      ],
      [row("cmd-3", "dev-2", "resume_internet", "pending", at(0))],
    );

    const result = await latestChildInternet("child-1");
    expect(deviceOf(result, "dev-1").supersededBy).toBeUndefined();
    expect(deviceOf(result, "dev-2")).toEqual({
      deviceId: "dev-2",
      commandId: "cmd-2",
      status: "delivered",
      supersededBy: { commandId: "cmd-3", type: "resume_internet", status: "pending" },
    });
  });

  it("A4 case 6: unconfirmed A stays, superseded B keeps its original mapped status", async () => {
    wire(
      {
        desiredPaused: true,
        targets: [
          { deviceId: "dev-1", commandId: "cmd-1" },
          { deviceId: "dev-2", commandId: "cmd-2" },
        ],
      },
      ["dev-1", "dev-2"],
      [
        row("cmd-1", "dev-1", "pause_internet", "delivered", at(-10), at(0)),
        row("cmd-2", "dev-2", "pause_internet", "acked", at(-10)),
      ],
      [row("cmd-3", "dev-2", "resume_internet", "pending", at(0))],
    );

    const result = await latestChildInternet("child-1");
    expect(deviceOf(result, "dev-1")).toEqual({ deviceId: "dev-1", commandId: "cmd-1", status: "unconfirmed" });
    expect(deviceOf(result, "dev-2")).toEqual({
      deviceId: "dev-2",
      commandId: "cmd-2",
      status: "acked",
      supersededBy: { commandId: "cmd-3", type: "resume_internet", status: "pending" },
    });
  });

  it("A4 case 7: a newer child-wide request has no supersededBy from earlier per-device commands", async () => {
    wire(
      { desiredPaused: false, targets: [{ deviceId: "dev-1", commandId: "cmd-new" }] },
      ["dev-1"],
      [row("cmd-new", "dev-1", "resume_internet", "pending", at(0))],
      [row("cmd-old", "dev-1", "pause_internet", "acked", at(-10))],
    );

    const result = await latestChildInternet("child-1");
    expect(deviceOf(result, "dev-1")).toEqual({ deviceId: "dev-1", commandId: "cmd-new", status: "pending" });
  });

  it("negative: an older per-device command never marks the child-wide request superseded", async () => {
    wire(
      { desiredPaused: true, targets: [{ deviceId: "dev-1", commandId: "cmd-1" }] },
      ["dev-1"],
      [row("cmd-1", "dev-1", "pause_internet", "acked", at(0))],
      [row("cmd-older", "dev-1", "resume_internet", "pending", at(-1))],
    );

    const result = await latestChildInternet("child-1");
    expect(deviceOf(result, "dev-1").supersededBy).toBeUndefined();
  });

  it("equal timestamps never mark a target superseded (no UUID/insertion ordering)", async () => {
    wire(
      { desiredPaused: true, targets: [{ deviceId: "dev-1", commandId: "cmd-a" }] },
      ["dev-1"],
      [row("cmd-a", "dev-1", "pause_internet", "acked", at(0))],
      [row("cmd-z", "dev-1", "resume_internet", "pending", at(0))],
    );

    const result = await latestChildInternet("child-1");
    expect(deviceOf(result, "dev-1").supersededBy).toBeUndefined();
  });

  it("newer same-direction command marks supersededBy and uses the A1 mapping for its status", async () => {
    wire(
      { desiredPaused: true, targets: [{ deviceId: "dev-1", commandId: "cmd-1" }] },
      ["dev-1"],
      [row("cmd-1", "dev-1", "pause_internet", "acked", at(-10))],
      [row("cmd-2", "dev-1", "pause_internet", "delivered", at(0), at(0))],
    );

    const result = await latestChildInternet("child-1");
    expect(deviceOf(result, "dev-1").supersededBy).toEqual({
      commandId: "cmd-2",
      type: "pause_internet",
      status: "unconfirmed",
    });
  });

  it("removed or replaced device stays unknown and is never superseded; extra read is limited to paired targets", async () => {
    wire(
      {
        desiredPaused: true,
        targets: [
          { deviceId: "dev-1", commandId: "cmd-1" },
          { deviceId: "dev-removed", commandId: "cmd-removed" },
        ],
      },
      ["dev-1", "dev-new"],
      [
        row("cmd-1", "dev-1", "pause_internet", "acked", at(-10)),
        row("cmd-removed", "dev-removed", "pause_internet", "acked", at(-10)),
      ],
      [
        row("cmd-resume-1", "dev-1", "resume_internet", "pending", at(0)),
        row("cmd-resume-removed", "dev-removed", "resume_internet", "pending", at(0)),
      ],
    );

    const result = await latestChildInternet("child-1");
    expect(deviceOf(result, "dev-removed")).toEqual({
      deviceId: "dev-removed",
      commandId: "cmd-removed",
      status: "unknown",
    });
    expect(deviceOf(result, "dev-new")).toEqual({ deviceId: "dev-new", commandId: null, status: "unknown" });

    const newerCall = prismaMock.deviceCommand.findMany.mock.calls.find(([args]: any[]) => args?.where?.OR);
    expect(newerCall).toBeTruthy();
    const ors = (newerCall![0] as any).where.OR as Array<{ deviceId: string; type: { in: string[] }; createdAt: { gt: Date } }>;
    expect([...new Set(ors.map((o) => o.deviceId))]).toEqual(["dev-1"]);
    expect(ors[0].type.in).toEqual(["pause_internet", "resume_internet"]);
    expect(prismaMock.deviceCommand.findMany).toHaveBeenCalledTimes(2);
  });

  it.each([
    { stored: "delivered", expiredStatus: "unconfirmed" },
    { stored: "pending", expiredStatus: "expired" },
  ])(
    "clock sampled after the last awaited read: $stored expiring during the newer-command query maps to $expiredStatus",
    async ({ stored, expiredStatus }) => {
      const target = row("cmd-1", "dev-1", "pause_internet", stored, at(-10), at(1));
      prismaMock.childInternetOperation.findUnique.mockResolvedValue({
        id: "op-1",
        childId: "child-1",
        generation: 1,
        desiredPaused: true,
        requestedAt: at(-1000),
        targets: [{ deviceId: "dev-1", commandId: "cmd-1" }],
      });
      prismaMock.device.findMany.mockResolvedValue([{ id: "dev-1" }]);
      prismaMock.deviceCommand.findMany.mockImplementation(async (args: any) => {
        if (args?.where?.id?.in) return [target];
        // The read starts at T0 (1 ms before expiry); the clock advances to the expiry during the
        // last awaited query, which returns no newer rows.
        vi.setSystemTime(at(1));
        return [];
      });

      const result = await latestChildInternet("child-1");
      expect(deviceOf(result, "dev-1")).toEqual({
        deviceId: "dev-1",
        commandId: "cmd-1",
        status: expiredStatus,
      });
    },
  );

  it("listDeviceCommands uses the same A1 mapping for expired pending and delivered rows", async () => {
    prismaMock.deviceCommand.findMany.mockResolvedValue([
      { id: "c-delivered", deviceId: "dev-1", type: "pause_internet", status: "delivered", expiresAt: at(0), payload: {} },
      { id: "c-pending", deviceId: "dev-1", type: "pause_internet", status: "pending", expiresAt: at(-1), payload: {} },
      { id: "c-acked", deviceId: "dev-1", type: "pause_internet", status: "acked", expiresAt: at(-1), payload: {} },
      { id: "c-live", deviceId: "dev-1", type: "pause_internet", status: "delivered", expiresAt: at(1), payload: {} },
    ]);
    const items = await listDeviceCommands("dev-1");
    expect(items.map((i) => [i.id, i.status])).toEqual([
      ["c-delivered", "unconfirmed"],
      ["c-pending", "expired"],
      ["c-acked", "acked"],
      ["c-live", "delivered"],
    ]);
  });
});
