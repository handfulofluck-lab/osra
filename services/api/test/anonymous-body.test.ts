import http from "node:http";
import type { AddressInfo } from "node:net";
import Fastify, { type FastifyInstance } from "fastify";
import fastifyJwt from "@fastify/jwt";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { ANONYMOUS_BODY, registerAnonymousBodyLimit } from "../src/middleware/anonymousBody.js";
import { registerErrorHandler } from "../src/lib/errorHandler.js";
import { registerRawBodyParser } from "../src/lib/internalAuth.js";
import { authHeader, deviceHeader } from "./helpers.js";

/** Over real connections: the declared length and what really arrives must be two different things here. */
describe("body limit for a request without a valid token", () => {
  let app: FastifyInstance;
  let port = 0;
  let ran = 0;
  const open: http.ClientRequest[] = [];

  beforeEach(async () => {
    ran = 0;
    app = Fastify({ logger: false });
    await app.register(fastifyJwt, { secret: "test-secret" });
    registerErrorHandler(app);
    registerAnonymousBodyLimit(app);
    app.post("/who", async (req) => ({ user: req.user ?? null }));
    app.post("/plain", async (req) => ({ size: JSON.stringify(req.body).length, ran: ++ran }));
    await app.register(async (signed) => {
      registerRawBodyParser(signed);
      signed.post("/signed", async (req) => ({ size: (req as { rawBody?: string }).rawBody?.length, ran: ++ran }));
    });
    await app.listen({ port: 0, host: "127.0.0.1" });
    port = (app.server.address() as AddressInfo).port;
  });
  afterEach(async () => {
    for (const r of open.splice(0)) r.destroy();
    await app.close();
  });

  function start(headers: Record<string, string>, path = "/plain") {
    const req = http.request({ port, host: "127.0.0.1", method: "POST", path, headers: { "content-type": "application/json", ...headers } });
    open.push(req);
    const answer = new Promise<{ status: number; body: string }>((resolve, reject) => {
      req.on("error", reject);
      req.on("response", (res) => {
        let body = "";
        res.on("data", (d) => (body += d));
        res.on("end", () => resolve({ status: res.statusCode ?? 0, body }));
      });
    });
    answer.catch(() => {});
    return { req, answer };
  }
  const json = (bytes: number) => `"${"x".repeat(bytes - 2)}"`;

  it("refuses more than the limit on the headers alone, before the body has arrived", async () => {
    for (const path of ["/plain", "/signed"]) {
      const { req, answer } = start({ "content-length": String(ANONYMOUS_BODY + 1) }, path);
      req.write('"');
      expect(await answer).toEqual({ status: 413, body: '{"error":"body_too_large"}' });
    }
    expect(ran).toBe(0);
  });

  it("answers 401 to a token that is not a session, so the app renews it", async () => {
    const reset = app.jwt.sign({ sub: "parent-1", purpose: "password_reset" });
    const expired = app.jwt.sign({ sub: "parent-1", role: "parent", iat: 1, exp: 2 });
    for (const token of ["made-up", reset, expired]) {
      const { req, answer } = start({ "content-length": String(ANONYMOUS_BODY + 1), authorization: `Bearer ${token}` });
      req.write('"');
      expect(await answer).toEqual({ status: 401, body: '{"error":"unauthorized"}' });
    }
  });

  it("takes a body of exactly the limit from anybody", async () => {
    const { req, answer } = start({ "content-length": String(ANONYMOUS_BODY) });
    req.end(json(ANONYMOUS_BODY));
    expect((await answer).status).toBe(200);
  });

  it("leaves a parent and a device their ordinary limit", async () => {
    for (const headers of [authHeader(app), deviceHeader(app)]) {
      for (const length of [{ "content-length": "900000" }, {}] as Record<string, string>[]) {
        const { req, answer } = start({ ...headers, ...length });
        req.end(json(900_000));
        expect((await answer).status).toBe(200);
      }
    }
  });

  it("never fills in who is asking: that stays the routes' own check", async () => {
    // Mutant: use `req.jwtVerify()`. A reset token would then stand in `req.user` before any route looked at it.
    const reset = app.jwt.sign({ sub: "parent-1", purpose: "password_reset" });
    for (const headers of [{ authorization: `Bearer ${reset}` }, authHeader(app)] as Record<string, string>[]) {
      const { req, answer } = start({ ...headers, "transfer-encoding": "chunked" }, "/who");
      req.end('"x"');
      expect(await answer).toEqual({ status: 200, body: '{"user":null}' });
    }
  });

  it("counts a body without a declared length while it arrives", async () => {
    // Mutant: drop the preParsing hook. The caller then sends up to 1 MB before anything answers.
    for (const path of ["/plain", "/signed"]) {
      const { req, answer } = start({ "transfer-encoding": "chunked" }, path);
      req.write('"' + "x".repeat(ANONYMOUS_BODY));
      expect((await answer).status).toBe(413);
    }
    expect(ran).toBe(0);
    const { req, answer } = start({ "transfer-encoding": "chunked" }, "/signed");
    req.write('"');
    req.end('x"');
    expect(await answer).toEqual({ status: 200, body: '{"size":3,"ran":1}' });
  });
});
