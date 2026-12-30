import { readFileSync, readdirSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { Writable } from "node:stream";
import Fastify, { type FastifyPluginAsync } from "fastify";
import { beforeAll, describe, expect, it, vi } from "vitest";
import { LOGGER_SERIALIZERS, hasOneTimePath, redactUrl } from "../src/lib/logRedaction.js";
import { registerRequestLog } from "../src/lib/requestLog.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

/** The log names the route, not the address, where the path carries a one-time value. */

/** The word before each part of a path that changes, and why its value may stand in the log. */
const PLAIN_PARTS: Record<string, string> = {
  "children/:id": "the id of a child", "children/:childId": "the id of a child", "rules/:childId": "the id of a child",
  "location/:childId": "the id of a child", "geofences/:childId": "the id of a child", "wellbeing/:childId": "the id of a child",
  "devices/:id": "the id of a device", "commands/:commandId": "the id of a command", "alerts/:id": "the id of an alert",
  "events/:id": "the id of an event", "geofences/:id": "the id of a place", "help-requests/:id": "the id of a request",
  "claims/:claimId": "an id: polling also needs the phone's own secret, and allowing needs a parent of the family",
  "consents/:purpose": "one of a few fixed words",
};
/** Each needs its line in `ONE_TIME_PATHS`, and gets its own test below. */
const ONE_TIME_PARTS = ["pair/:code", "invites/:id"];

const folder = (path: string) => fileURLToPath(new URL(path, import.meta.url));
const routes: { method: string; url: string }[] = [];
const partsOf = (url: string) => [...url.matchAll(/([^/]+)\/([:*][^/]*)/g)].map(([, before, part]) => `${before}/${part}`);

/** The routes as `server.ts` registers them. It listens on import, so its list is read from the source. */
beforeAll(async () => {
  const modules: Record<string, unknown> = {};
  for (const file of readdirSync(folder("../src/routes")).filter((name) => name.endsWith(".ts"))) {
    Object.assign(modules, await import(`../src/routes/${file.slice(0, -3)}.ts`));
  }
  const server = readFileSync(folder("../src/server.ts"), "utf8");
  const app = Fastify();
  app.addHook("onRoute", ({ method, url }) => { for (const one of [method].flat()) routes.push({ method: one, url }); });
  for (const [, name, options] of server.matchAll(/app\.register\((\w+Routes)\b([^;]*)\);/g)) {
    expect(modules[name], name).toBeTypeOf("function");
    await app.register(modules[name] as FastifyPluginAsync, { prefix: /prefix: "([^"]+)"/.exec(options)?.[1] ?? "" });
  }
  await app.ready();
  await app.close();
}, 30_000);

describe("the request log and one-time values in a path", () => {
  it("every changing part of every route has been judged", () => {
    expect(routes.length).toBeGreaterThan(150);
    const judged = [...Object.keys(PLAIN_PARTS), ...ONE_TIME_PARTS].sort();
    // A new part: say in PLAIN_PARTS why it may be logged, or add it to ONE_TIME_PATHS in logRedaction.ts.
    expect([...new Set(routes.flatMap(({ url }) => partsOf(url)))].sort()).toEqual(judged);
  });

  it("each route with a one-time value is covered, and no other", () => {
    for (const { url } of routes) expect(hasOneTimePath(url), url).toBe(partsOf(url).some((part) => ONE_TIME_PARTS.includes(part)));
  });

  it("each of them writes its pattern and never the value, whatever the answer and the spelling", async () => {
    const oneTime = routes.filter(({ url }) => hasOneTimePath(url));
    expect(oneTime.map(({ method, url }) => `${method} ${url}`).sort()).toEqual([
      "DELETE /v1/family/invites/:id", "GET /v1/devices/pair/:code/claim", "HEAD /v1/devices/pair/:code/claim", "POST /v1/family/invites/:id/accept",
    ]);
    const lines: string[] = [];
    const app = Fastify({
      logger: { serializers: LOGGER_SERIALIZERS, stream: new Writable({ write(chunk, _enc, done) { lines.push(String(chunk)); done(); } }) },
      disableRequestLogging: true,
    });
    registerRequestLog(app, 1);
    for (const { method, url } of oneTime.filter((route) => route.method !== "HEAD")) {
      app.route({ method: method as "GET", url, handler: async (req) => {
        if ((req.query as { fail?: string }).fail) throw new Error("made up"); // the framework logs the request itself
        return {};
      } });
    }
    await app.ready();
    for (const { method, url } of oneTime) {
      const address = url.replace(/:\w+/, "SECRET-VALUE");
      const spelled = address.replace("/v1/", "/%761/");
      for (const [asked, status] of [[address, 200], [`${address}?fail=1`, 500], [spelled, 200]] as const) {
        lines.length = 0;
        expect((await app.inject({ method: method as "GET", url: asked })).statusCode).toBe(status);
        expect(JSON.parse(lines.at(-1)!)).toMatchObject({ msg: "request completed", route: url, url });
        expect(lines.join("")).not.toContain("SECRET-VALUE");
      }
      lines.length = 0;
      expect((await app.inject({ method: "PATCH", url: `${address}?token=SECRET-VALUE` })).statusCode).toBe(404);
      expect(JSON.parse(lines.at(-1)!)).toMatchObject({ route: null, url: `${url}?token=[redacted]` });
      expect(lines.join("")).not.toContain("SECRET-VALUE");
    }
    await app.close();
  });

  it("leaves every other address as it was", () => {
    for (const url of ["/v1/devices/pair", "/v1/devices/pair/claim", "/v1/devices/pair/claims/c1/poll", "/v1/devices/d1/commands?ack=1", "/v1/family/invites"]) {
      expect(redactUrl(url)).toBe(url);
    }
  });
});
