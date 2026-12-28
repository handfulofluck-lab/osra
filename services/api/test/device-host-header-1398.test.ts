import Fastify from "fastify";
import { describe, expect, it } from "vitest";
import { DEVICE_HOST_HEADER, deviceHostFromEnv, registerDeviceHostHeader } from "../src/lib/deviceHost.js";

describe("device host header (#1398)", () => {
  it("accepts only devices.<host>", () => {
    expect(deviceHostFromEnv({})).toBeNull();
    expect(deviceHostFromEnv({ DEVICE_API_HOST: "devices.api.staging.osratech.com" })).toBe("devices.api.staging.osratech.com");
    expect(deviceHostFromEnv({ DEVICE_API_HOST: " Devices.API.example.test " })).toBe("devices.api.example.test");
    expect(deviceHostFromEnv({ DEVICE_API_HOST: "evil.example.com" })).toBeNull();
    expect(deviceHostFromEnv({ DEVICE_API_HOST: "https://devices.example.com" })).toBeNull();
  });

  it("adds the header to every response when set, and nothing when unset", async () => {
    const on = Fastify({ logger: false });
    registerDeviceHostHeader(on, "devices.api.example.test");
    on.get("/x", async () => ({ ok: true }));
    on.get("/err", async (_r, reply) => reply.code(401).send({ error: "unauthorized" }));
    expect((await on.inject({ url: "/x" })).headers[DEVICE_HOST_HEADER.toLowerCase()]).toBe("devices.api.example.test");
    expect((await on.inject({ url: "/err" })).headers[DEVICE_HOST_HEADER.toLowerCase()]).toBe("devices.api.example.test");

    const off = Fastify({ logger: false });
    registerDeviceHostHeader(off, null);
    off.get("/x", async () => ({ ok: true }));
    expect((await off.inject({ url: "/x" })).headers[DEVICE_HOST_HEADER.toLowerCase()]).toBeUndefined();
  });
});
