import { readFileSync } from "node:fs";
import Fastify from "fastify";
import { afterEach, describe, expect, it, vi } from "vitest";
import { z } from "zod";
import { MAX_BODY_VALUES, MAX_LIST_ENTRIES, bodyShapeAllowed, registerBodyShapeCheck } from "../src/middleware/bodyShape.js";

const list = (n: number) => Array.from({ length: n }, () => ({}));

describe("bodyShapeAllowed", () => {
  it("lets a list at the limit through and refuses one entry more, at any depth", () => {
    expect(bodyShapeAllowed(list(MAX_LIST_ENTRIES))).toBe(true);
    expect(bodyShapeAllowed(list(MAX_LIST_ENTRIES + 1))).toBe(false);
    expect(bodyShapeAllowed({ a: { b: [{ c: list(MAX_LIST_ENTRIES + 1) }] } })).toBe(false);
  });

  it("counts all entries together, so many allowed lists do not add up to a refused amount", () => {
    const lists = (n: number) => Array.from({ length: n }, () => new Array(1_000).fill(0));
    expect(bodyShapeAllowed(lists(99))).toBe(true);
    expect(bodyShapeAllowed(lists(100))).toBe(false); // 100,000 values plus the 100 lists that hold them
    const wide = Object.fromEntries(Array.from({ length: MAX_BODY_VALUES + 1 }, (_, i) => [`k${i}`, 0]));
    expect(bodyShapeAllowed(wide)).toBe(false);
  });

  it("leaves everything that is not a JSON object or list alone", () => {
    for (const body of [undefined, null, "text", 5, true, Buffer.alloc(200_000)]) expect(bodyShapeAllowed(body)).toBe(true);
  });

  it("reads a very deep body without exhausting the call stack", () => {
    const depth = 90_000;
    expect(bodyShapeAllowed(JSON.parse("[".repeat(depth) + "]".repeat(depth)))).toBe(true);
  });

  it("allows the largest batches our own routes accept", () => {
    const apps = Array.from({ length: 500 }, (_, i) => ({ packageId: `a.b${i}`, label: "x", isSystem: false, essential: true, icon: "AAAA" }));
    const domains = Array.from({ length: 1_000 }, (_, i) => `d${i}.example`);
    expect(bodyShapeAllowed({ version: 1, apps })).toBe(true);
    expect(bodyShapeAllowed({ webFilter: { allowedDomains: domains, blockedDomains: domains }, blockedApps: domains })).toBe(true);
  });
});

describe("registerBodyShapeCheck", () => {
  const parse = vi.fn();
  const app = Fastify({ logger: false });
  registerBodyShapeCheck(app);
  const Schema = z.object({ items: z.array(z.object({ a: z.string() })) });
  app.post("/t", async (req, reply) => {
    parse();
    const parsed = Schema.safeParse(req.body);
    return parsed.success ? { ok: true } : reply.code(400).send({ error: "invalid" });
  });
  afterEach(() => parse.mockClear());

  it("answers 413 before the route reads the body", async () => {
    const res = await app.inject({ method: "POST", url: "/t", payload: { items: list(MAX_LIST_ENTRIES + 1) } });
    expect(res.statusCode).toBe(413);
    expect(res.json()).toEqual({ error: "too_many_items" });
    expect(parse).not.toHaveBeenCalled();
  });

  it("keeps the route's own answers for ordinary bodies", async () => {
    expect((await app.inject({ method: "POST", url: "/t", payload: { items: [{ a: "x" }] } })).statusCode).toBe(200);
    expect((await app.inject({ method: "POST", url: "/t", payload: { items: list(3) } })).statusCode).toBe(400);
  });

  it("is registered by the server", () => {
    const server = readFileSync(new URL("../src/server.ts", import.meta.url), "utf8");
    expect(server).toMatch(/^registerBodyShapeCheck\(app\);$/m);
  });
});
