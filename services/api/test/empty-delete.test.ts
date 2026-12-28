import http from "node:http";
import type { AddressInfo } from "node:net";
import Fastify from "fastify";
import { afterEach, describe, expect, it } from "vitest";
import { registerEmptyDelete } from "../src/middleware/emptyDelete.js";

/** Over a real socket: `inject` adds a content-length of its own, which hides the case. */
describe("a DELETE with a content type and no body", () => {
  let app: ReturnType<typeof Fastify>;
  afterEach(() => app.close());

  async function send(headers: Record<string, string>, body?: string, method = "DELETE") {
    app = Fastify({ logger: false });
    registerEmptyDelete(app);
    app.route({ method: ["DELETE", "POST"], url: "/x", handler: async (req) => ({ ran: true, body: req.body ?? null }) });
    await app.listen({ port: 0, host: "127.0.0.1" });
    const port = (app.server.address() as AddressInfo).port;
    return new Promise<{ status: number; json: unknown }>((resolve, reject) => {
      const req = http.request({ host: "127.0.0.1", port, method, path: "/x", headers }, (res) => {
        let text = "";
        res.on("data", (c) => (text += c));
        res.on("end", () => resolve({ status: res.statusCode ?? 0, json: JSON.parse(text) }));
      });
      req.on("error", reject);
      req.end(body);
    });
  }

  it("reaches the route", async () => {
    // Mutant: drop the hook. Fastify 5 then answers 400 before the route runs.
    expect(await send({ "content-type": "application/json" })).toEqual({ status: 200, json: { ran: true, body: null } });
  });

  it("still has its body parsed when it carries one", async () => {
    expect((await send({ "content-type": "application/json", "content-length": "7" }, '{"a":1}')).json).toEqual({ ran: true, body: { a: 1 } });
    expect((await send({ "content-type": "application/json", "content-length": "4" }, '{"a"')).status).toBe(400);
  });

  it("leaves a POST alone", async () => {
    expect((await send({ "content-type": "application/json", "content-length": "0" }, undefined, "POST")).status).toBe(400);
  });
});
