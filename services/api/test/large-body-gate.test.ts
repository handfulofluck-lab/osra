import http from "node:http";
import { readFileSync, readdirSync } from "node:fs";
import type { AddressInfo } from "node:net";
import type { FastifyInstance } from "fastify";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { LARGE_BODY_BUDGET, ORDINARY_BODY, bytesToReserve, largeBodyBytesReserved } from "../src/middleware/largeBody.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const MB = 1024 * 1024;
let app: FastifyInstance;
let port = 0;
const open: http.ClientRequest[] = [];

/** Sends the headers and one byte of the body, never the rest: only a decision made on the headers can answer. */
function startUpload(headers: Record<string, string>, path = "/v1/devices/dev-1/apps") {
  const req = http.request({ port, host: "127.0.0.1", method: "POST", path, headers: { "content-type": "application/json", ...headers } });
  open.push(req);
  const answer = new Promise<{ status: number; body: string; retryAfter?: string }>((resolve, reject) => {
    req.on("error", reject);
    req.on("response", (res) => {
      let body = "";
      res.on("data", (d) => (body += d));
      res.on("end", () => resolve({ status: res.statusCode ?? 0, body, retryAfter: res.headers["retry-after"] }));
    });
  });
  answer.catch(() => {});
  req.write("{");
  return { req, answer };
}
const until = (ok: () => boolean) => vi.waitFor(() => expect(ok()).toBe(true), { timeout: 3000 });

describe("large-body gate on POST /v1/devices/:id/apps", () => {
  beforeEach(async () => {
    resetPrismaMock();
    prismaMock.device.findUnique.mockResolvedValue({ id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } });
    app = await buildApp(deviceRoutes, "/v1/devices");
    await app.listen({ port: 0, host: "127.0.0.1" });
    port = (app.server.address() as AddressInfo).port;
  });
  afterEach(async () => {
    for (const r of open.splice(0)) r.destroy();
    await until(() => largeBodyBytesReserved() === 0);
    await app.close();
  });

  it("answers a caller without a valid device token before the body has arrived", async () => {
    const length = { "content-length": String(8 * MB) };
    expect(await startUpload(length).answer).toMatchObject({ status: 401, body: '{"error":"unauthorized"}' });
    expect(await startUpload({ ...length, authorization: "Bearer made-up" }).answer).toMatchObject({ status: 401 });
    const reset = app.jwt.sign({ sub: "parent-1", purpose: "password-reset" });
    expect(await startUpload({ ...length, authorization: `Bearer ${reset}` }).answer).toMatchObject({ status: 401 });
    expect(await startUpload({ ...length, ...authHeader(app) }).answer).toMatchObject({ status: 403 });
    expect(await startUpload({ ...length, ...deviceHeader(app) }, "/v1/devices/dev-2/apps").answer).toMatchObject({ status: 403 });
    expect(largeBodyBytesReserved()).toBe(0);
  });

  it("answers a removed device before the body has arrived", async () => {
    prismaMock.device.findUnique.mockResolvedValue(null);
    expect(await startUpload({ "content-length": String(8 * MB), ...deviceHeader(app) }).answer).toMatchObject({
      status: 401,
      body: '{"error":"device_revoked"}',
    });
  });

  it("holds large bodies to the budget, and gives the room back when a caller hangs up", async () => {
    const upload = (id: string) =>
      startUpload({ "content-length": String(8 * MB), ...deviceHeader(app, { deviceId: id, childId: "child-1", familyId: "fam-1" }) }, `/v1/devices/${id}/apps`);
    const fits = LARGE_BODY_BUDGET / (8 * MB);
    const held = Array.from({ length: fits }, (_, i) => upload(`dev-held-${i}`));
    await until(() => largeBodyBytesReserved() === LARGE_BODY_BUDGET);

    expect(await upload("dev-late").answer).toMatchObject({ status: 503, body: '{"error":"overloaded"}', retryAfter: "2" });
    // An ordinary report still gets through while the budget is full.
    const small = await app.inject({ method: "POST", url: "/v1/devices/dev-1/apps", headers: deviceHeader(app), payload: { version: 1, apps: [] } });
    expect(small.statusCode).toBe(202);

    held[0].req.destroy();
    await until(() => largeBodyBytesReserved() === LARGE_BODY_BUDGET - 8 * MB);
  });

  it("lets a phone's repeated report take the place of its own unfinished one", async () => {
    // Mutant: drop `earlier.end()`. The phone that lost its connection is then refused until the old one times out.
    const headers = { "content-length": String(8 * MB), ...deviceHeader(app) };
    const first = startUpload(headers);
    await until(() => largeBodyBytesReserved() === 8 * MB);
    const second = startUpload({ ...headers, "content-length": String(6 * MB) });
    await expect(first.answer).rejects.toThrow();
    await until(() => largeBodyBytesReserved() === 6 * MB);
    second.req.destroy();
    await until(() => largeBodyBytesReserved() === 0);
  });

  it("does not end a report that has arrived and is being stored", async () => {
    let store: () => void = () => {};
    prismaMock.$transaction.mockImplementation((() => new Promise((_, no) => (store = () => no(new Error("stop"))))) as never);
    const payload = JSON.stringify({ version: 1, apps: [{ packageId: "com.example.a", label: "a", isSystem: false }], pad: "x".repeat(ORDINARY_BODY) });
    const headers = { "content-length": String(payload.length), ...deviceHeader(app) };
    const first = startUpload(headers);
    first.req.end(payload.slice(1));
    await until(() => prismaMock.$transaction.mock.calls.length > 0);
    // The refused one never sends its body, and its connection is ended after the test like all others.
    expect((await startUpload(headers).answer).status).toBe(503);
    expect(largeBodyBytesReserved()).toBe(payload.length);
    store();
    expect((await first.answer).status).toBe(500);
    await until(() => largeBodyBytesReserved() === 0);
  });

  it("reserves nothing for a caller that hung up while its token was checked", async () => {
    let answerDb: (row: unknown) => void = () => {};
    prismaMock.device.findUnique.mockImplementation((() => new Promise((r) => (answerDb = r))) as never);
    const { req } = startUpload({ "content-length": String(8 * MB), ...deviceHeader(app) });
    await until(() => prismaMock.device.findUnique.mock.calls.length > 0);
    req.destroy();
    await new Promise((r) => setTimeout(r, 50));
    answerDb({ id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } });
    await new Promise((r) => setTimeout(r, 50));
    expect(largeBodyBytesReserved()).toBe(0);
  });

  it("gives the room back after an answered report", async () => {
    const icon = "A".repeat(12_000);
    const apps = Array.from({ length: 200 }, (_, i) => ({ packageId: `com.example.a${i}`, label: "a", isSystem: false, icon }));
    const payload = JSON.stringify({ version: 1, apps });
    expect(payload.length).toBeGreaterThan(ORDINARY_BODY);
    const res = await fetch(`http://127.0.0.1:${port}/v1/devices/dev-1/apps`, {
      method: "POST",
      headers: { "content-type": "application/json", ...deviceHeader(app) },
      body: payload,
    });
    expect(res.status).toBe(202);
    await until(() => largeBodyBytesReserved() === 0);
  });

  it("counts a body without a declared length as the route's whole limit", () => {
    expect(bytesToReserve(undefined, 8 * MB)).toBe(8 * MB);
    expect(bytesToReserve("nonsense", 8 * MB)).toBe(8 * MB);
    expect(bytesToReserve(String(ORDINARY_BODY), 8 * MB)).toBe(0);
    expect(bytesToReserve(String(ORDINARY_BODY + 1), 8 * MB)).toBe(ORDINARY_BODY + 1);
  });

  // The next route that raises its limit must decide on this too.
  it("is on every route whose body limit is above the default", () => {
    const dir = new URL("../src/routes/", import.meta.url);
    const raised = readdirSync(dir).flatMap((f) =>
      [...readFileSync(new URL(f, dir), "utf8").matchAll(/bodyLimit: (\w+)[^\n]*/g)]
        .filter((m) => !/^\d+$/.test(m[1]) || Number(m[1]) > ORDINARY_BODY)
        .map((m) => ({ f, limit: m[1], gated: m[0].includes("deviceLargeBodyGate(") })),
    );
    expect(raised).toEqual([
      { f: "devices.ts", limit: "INSTALLED_APPS_BODY_LIMIT", gated: true },
      { f: "helpRequests.ts", limit: "SEND_BODY_LIMIT", gated: false }, // 16 KB
    ]);
  });
});
