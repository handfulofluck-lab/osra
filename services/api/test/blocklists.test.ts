import { beforeEach, describe, expect, it, vi } from "vitest";
import Fastify, { type FastifyInstance } from "fastify";
import fastifyJwt from "@fastify/jwt";
import { DEFAULT_BLOCKED_CATEGORIES, OPTIONAL_BLOCK_CATEGORIES } from "@familyshield/shared-types";
import { blocklistRoutes } from "../src/routes/blocklists.js";
import { rulesRoutes } from "../src/routes/rules.js";
import { familyRoutes } from "../src/routes/family.js";
import { MockRedis, authHeader, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";
import { getRedis } from "../src/redis.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const FAMILY = { id: "fam-1", region: "US" };
const CHILD_ID = "child-1";

/** Fastify instance with the blocklists, rules and family routes mounted at their /v1 prefixes. */
async function buildApp(): Promise<FastifyInstance> {
  const app = Fastify({ logger: false });
  await app.register(fastifyJwt, { secret: "test-secret" });
  await app.register(blocklistRoutes, { prefix: "/v1/blocklists" });
  await app.register(rulesRoutes, { prefix: "/v1/rules" });
  await app.register(familyRoutes, { prefix: "/v1/family" });
  await app.ready();
  return app;
}

describe("blocklist pack (Feature #1)", () => {
  beforeEach(() => {
    resetPrismaMock();
  });

  it("rejects GET /v1/blocklists without a token (401)", async () => {
    const app = await buildApp();
    const res = await app.inject({ method: "GET", url: "/v1/blocklists" });
    expect(res.statusCode).toBe(401);
    expect(res.json().error).toBe("unauthorized");
    await app.close();
  });

  it("serves the pack to a parent token with the 13 default and the optional categories and non-empty domains", async () => {
    const app = await buildApp();
    const res = await app.inject({ method: "GET", url: "/v1/blocklists", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.version).toBe(2);
    expect(typeof body.updatedAt).toBe("string");
    const expected = [...DEFAULT_BLOCKED_CATEGORIES, ...OPTIONAL_BLOCK_CATEGORIES];
    expect(body.categories).toHaveLength(expected.length);
    const names = body.categories.map((c: { category: string }) => c.category).sort();
    expect(names).toEqual([...expected].sort());
    // An optional category is never switched on for a new child.
    for (const c of OPTIONAL_BLOCK_CATEGORIES) expect(DEFAULT_BLOCKED_CATEGORIES as readonly string[]).not.toContain(c);
    for (const entry of body.categories) {
      expect(Array.isArray(entry.domains)).toBe(true);
      expect(entry.domains.length).toBeGreaterThan(0);
      expect(Array.isArray(entry.appsAndroid)).toBe(true);
      expect(Array.isArray(entry.appsWindows)).toBe(true);
      expect(entry.domains.every((d: string) => d === d.toLowerCase())).toBe(true);
      // Flip4, 11 Dec: a `paths` entry is a lower-case `host/path` with a real path; a bare host belongs in `domains`.
      for (const p of (entry.paths ?? []) as string[]) {
        expect(p).toBe(p.toLowerCase());
        expect(p).toMatch(/^[a-z0-9.-]+\.[a-z]{2,}\/[^\s?#]+$/);
      }
    }
    const lgbt = body.categories.find((c: { category: string }) => c.category === "lgbt");
    expect(lgbt.paths).toContain("reddit.com/r/lgbt");

    // Accessibility reads the browser's address for page rules, so a category that is ON for a new child must
    // have some: adult communities on sites a family may allow (private osra-security#201).
    // Mutant: drop `paths` from "pornography" and no default category has a page rule left.
    const adult = body.categories.find((c: { category: string }) => c.category === "pornography");
    expect(DEFAULT_BLOCKED_CATEGORIES as readonly string[]).toContain("pornography");
    expect(adult.paths).toEqual(expect.arrayContaining(["reddit.com/r/nsfw", "boards.4chan.org/hc", "imgur.com/r/nsfw"]));
    expect(new Set(adult.paths).size).toBe(adult.paths.length);
    // Sex education and advice are not adult content, and no page may sit in two categories.
    for (const open of ["reddit.com/r/sex", "reddit.com/r/sexeducation", "reddit.com/r/teenagers"]) {
      expect(adult.paths).not.toContain(open);
    }
    const allPaths = body.categories.flatMap((c: { paths?: string[] }) => c.paths ?? []);
    expect(new Set(allPaths).size).toBe(allPaths.length);

    // #1811: alert-only helplines are strictly disjoint from every blocked category (including lgbt)
    // and carry well-formed lowercase ids, domains, and host/path rules.
    // Mutant: copy a helpline domain into any blocked category (or copy an #1810 lgbt helpline into
    // `helplines`) and this assertion fails immediately.
    expect(Array.isArray(body.helplines)).toBe(true);
    // Pin the exact curated v2 helpline pack count (Kimi Code #1825 review 7664789168).
    expect(body.helplines).toHaveLength(17);
    const blockedDomains = new Set<string>();
    const blockedPaths = new Set<string>();
    for (const entry of body.categories) {
      for (const d of entry.domains as string[]) blockedDomains.add(d.toLowerCase());
      for (const p of (entry.paths ?? []) as string[]) blockedPaths.add(p.toLowerCase());
    }
    // Intentional path-level helpline exception: `reddit.com` is in `social_media_nsfw` as a host rule,
    // while `reddit.com/r/suicidewatch` stays open at Precedence 0 as a specific crisis-support path.
    const socialMediaNsfw = body.categories.find((c: { category: string }) => c.category === "social_media_nsfw");
    expect(socialMediaNsfw.domains).toContain("reddit.com");
    const redditHelpline = body.helplines.find((h: { id: string }) => h.id === "reddit_suicidewatch");
    expect(redditHelpline).toBeDefined();
    expect(redditHelpline.domains).toEqual([]);
    expect(redditHelpline.paths).toContain("reddit.com/r/suicidewatch");
    const lgbtHelplineDomains = new Set([
      "thetrevorproject.org",
      "trevorspace.org",
      "translifeline.org",
      "lgbthotline.org",
      "glbthotline.org",
      "switchboard.lgbt",
      "lgbt.foundation",
      "mindout.org.uk",
      "mermaidsuk.org.uk",
      "itgetsbetter.org",
      "qchatspace.org",
      "pflag.org",
    ]);
    const seenIds = new Set<string>();
    for (const h of body.helplines as Array<{
      id: string;
      name: string;
      topic: string;
      domains: string[];
      paths?: string[];
    }>) {
      expect(h.id).toMatch(/^[a-z0-9_-]{2,48}$/);
      expect(seenIds.has(h.id)).toBe(false);
      seenIds.add(h.id);
      expect(h.name.trim().length).toBeGreaterThan(0);
      expect(["crisis", "abuse", "disaster", "support"]).toContain(h.topic);
      expect(h.domains.length + (h.paths?.length ?? 0)).toBeGreaterThan(0);
      for (const d of h.domains) {
        expect(d).toBe(d.toLowerCase());
        expect(blockedDomains.has(d)).toBe(false);
        expect(lgbtHelplineDomains.has(d)).toBe(false);
      }
      for (const p of h.paths ?? []) {
        expect(p).toBe(p.toLowerCase());
        expect(p).toMatch(/^[a-z0-9.-]+\.[a-z]{2,}\/[^\s?#]+$/);
        expect(blockedPaths.has(p)).toBe(false);
      }
    }
    await app.close();
  });

  // Plan 2.7 F5 (Claude, #329): requireAuth checks the parent's sessions version itself, so a logged-out
  // session is refused even where the global server.ts hook does not run (this harness has no hook).
  // Before F5 the same request answered 200. Mutant: delete the isParentSessionLive line -> 200.
  it("refuses a parent token whose session was revoked (401 session_revoked), without the global hook", async () => {
    const app = await buildApp();
    const redis = getRedis() as unknown as MockRedis;
    redis.get.mockImplementation(async (k: string) => (k === "auth:session-version:parent-1" ? "2" : null));
    try {
      const stale = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent", jti: "a".repeat(32), sv: 1 });
      const refused = await app.inject({ method: "GET", url: "/v1/blocklists", headers: { authorization: `Bearer ${stale}` } });
      expect(refused.statusCode).toBe(401);
      expect(refused.json()).toEqual({ error: "session_revoked" });

      const current = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent", jti: "b".repeat(32), sv: 2 });
      const served = await app.inject({ method: "GET", url: "/v1/blocklists", headers: { authorization: `Bearer ${current}` } });
      expect(served.statusCode).toBe(200);
    } finally {
      redis.get.mockReset();
      await app.close();
    }
  });

  it("serves the pack to a device token (requireAuth is role-agnostic)", async () => {
    const app = await buildApp();
    const res = await app.inject({ method: "GET", url: "/v1/blocklists", headers: deviceHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().categories).toHaveLength(DEFAULT_BLOCKED_CATEGORIES.length + OPTIONAL_BLOCK_CATEGORIES.length);
    await app.close();
  });

  it("returns the 13 default blocked categories when a child has no ruleset row", async () => {
    const app = await buildApp();
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: FAMILY.id });
    prismaMock.ruleSet.findUnique.mockResolvedValue(null);
    const res = await app.inject({ method: "GET", url: `/v1/rules/${CHILD_ID}`, headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().webFilter.blockedCategories).toEqual([...DEFAULT_BLOCKED_CATEGORIES]);
    await app.close();
  });

  it("creates the default ruleset alongside an inline-consent child (201)", async () => {
    const app = await buildApp();
    prismaMock.family.findUnique.mockResolvedValue(FAMILY);
    prismaMock.child.create.mockResolvedValue({ id: "child-inline", familyId: FAMILY.id, displayName: "Sam" });
    prismaMock.consentRecord.create.mockResolvedValue({ id: "consent-inline", method: "sms_plus" });

    const res = await app.inject({
      method: "POST",
      url: "/v1/family/children",
      headers: authHeader(app),
      payload: { displayName: "Sam", birthDate: "2014-06-15", consent: { method: "sms_plus", jurisdiction: "US", childAgreed: true } },
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.ruleSet.upsert).toHaveBeenCalledWith(
      expect.objectContaining({
        where: { childId: "child-inline" },
        create: expect.objectContaining({ blockedCategories: [...DEFAULT_BLOCKED_CATEGORIES] }),
      }),
    );
    expect(res.json().child.id).toBe("child-inline");
    await app.close();
  });
});
