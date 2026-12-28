import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { getRedis } from "../src/redis.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { stagingRoutes } from "../src/routes/staging.js";
import { sanitizeDevice } from "../src/middleware/requireFamily.js";
import { authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

const putPath = "/v1/staging/devices/dev-1/update-channel";
const pollPath = "/v1/devices/dev-1/commands?ack=1";
const channelHeader = "x-osra-update-channel";
const environment = { OSRA_DEPLOYMENT_SCOPE: "staging", AWS_REGION: "eu-north-1" };
const syntheticDeviceSecret = "local test only: device proof";

beforeEach(() => {
  resetPrismaMock();
  for (const [key, value] of Object.entries(environment)) vi.stubEnv(key, value);
  prismaMock.device.findUnique.mockResolvedValue({
    id: "dev-1", childId: "child-1", child: { familyId: "fam-1" },
    pairedAt: new Date(), lastSeen: new Date(), updateChannel: "test",
    status: "online", internalSecret: syntheticDeviceSecret,
  });
  prismaMock.device.updateMany.mockResolvedValue({ count: 1 });
  prismaMock.$queryRaw.mockResolvedValue([]);
});
afterEach(() => vi.unstubAllEnvs());

it("writes only the paired device in the parent family and normalizes stable", async () => {
  // Mutants: remove the paired-device filter, or leave a stored test selection after resetting stable.
  const app = await buildApp(stagingRoutes, "/v1/staging");
  try {
    for (const channel of ["test", "stable"]) {
      const res = await app.inject({ method: "PUT", url: putPath, headers: authHeader(app), payload: { channel } });
      expect(res.statusCode).toBe(200);
      expect(res.json()).toEqual({ channel });
      expect(prismaMock.device.updateMany).toHaveBeenLastCalledWith({
        where: { id: "dev-1", pairedAt: { not: null }, child: { familyId: "fam-1" } },
        data: { updateChannel: channel === "test" ? "test" : null },
      });
    }
  } finally {
    await app.close();
  }
});

it("refuses a cross-family parent, device token and arbitrary body before a write", async () => {
  // Mutants: remove requireFamily, requireParent, or the channel schema.
  const app = await buildApp(stagingRoutes, "/v1/staging");
  try {
    prismaMock.parent.findUnique.mockResolvedValueOnce({ id: "outside", familyId: "fam-2", role: "owner", permissions: [] });
    for (const [headers, payload, status] of [
      [authHeader(app, "fam-2", "outside"), { channel: "test" }, 403],
      [deviceHeader(app), { channel: "test" }, 403],
      [authHeader(app), { channel: "unknown" }, 400],
      [authHeader(app), { channel: "test", url: "https://invalid.example" }, 400],
    ] as const) {
      expect((await app.inject({ method: "PUT", url: putPath, headers, payload })).statusCode).toBe(status);
    }
    expect(prismaMock.device.updateMany).not.toHaveBeenCalled();
  } finally {
    await app.close();
  }
});

it("answers a plain 404 before auth in production or when staging is disabled", async () => {
  // Mutants: ignore the scope/region fence, or run the parent authentication before the fence.
  const app = await buildApp(stagingRoutes, "/v1/staging");
  try {
    vi.stubEnv("AWS_REGION", "eu-central-1");
    const req = { method: "PUT" as const, url: putPath, payload: { channel: "test" } };
    const res = await app.inject(req);
    expect(res.statusCode).toBe(404);
    expect(res.json()).toEqual({ error: "not_found" });
    vi.stubEnv("AWS_REGION", "eu-north-1");
    vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "loadtest");
    expect((await app.inject(req)).statusCode).toBe(404);
    expect(prismaMock.device.updateMany).not.toHaveBeenCalled();
  } finally {
    await app.close();
  }
});

it("only a fresh, device-bound command poll can receive test and the body remains a command array", async () => {
  // Mutants: trust the JWT alone, accept a signature for another path, or re-accept the same proof.
  const app = await buildApp(deviceRoutes, "/v1/devices");
  const seen = new Set<string>();
  const nonceStore = vi.spyOn(getRedis(), "set").mockImplementation(async (key) => {
    const nonce = key.toString();
    if (seen.has(nonce)) return null;
    seen.add(nonce);
    return "OK";
  });
  try {
    const signed = signV2(syntheticDeviceSecret, "commands-update-channel:dev-1");
    const poll = async (proof: Record<string, string> = {}) => {
      const res = await app.inject({ url: pollPath, headers: { ...deviceHeader(app), ...proof } });
      expect(res.statusCode).toBe(200);
      expect(res.json()).toEqual([]);
      return res.headers[channelHeader];
    };
    expect(await poll()).toBeUndefined();
    expect(await poll(signV2(syntheticDeviceSecret, "commands-update-channel:dev-2"))).toBeUndefined();
    expect(await poll(signed)).toBe("test");
    expect(await poll(signed)).toBeUndefined();
    vi.stubEnv("AWS_REGION", "eu-central-1");
    expect(await poll(signV2(syntheticDeviceSecret, "commands-update-channel:dev-1"))).toBeUndefined();
  } finally {
    nonceStore.mockRestore();
    await app.close();
  }
});

it("does not add the staging selection to ordinary device payloads", () => {
  // Mutant: spread the new database column into the existing response for all builds.
  expect(sanitizeDevice({ id: "dev-1", updateChannel: "test" })).toEqual({ id: "dev-1" });
});
