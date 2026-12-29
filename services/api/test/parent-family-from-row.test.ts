import { beforeEach, describe, expect, it, vi } from "vitest";
import { alertsRoutes } from "../src/routes/alerts.js";
import { digestRoutes } from "../src/routes/digests.js";
import { familyRoutes } from "../src/routes/family.js";
import { meRoutes } from "../src/routes/me.js";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/** The family comes from the parent's row. A token from before a move, still alive for whatever reason, reads nothing. */
beforeEach(() => resetPrismaMock());

describe("routes that read the family of the session", () => {
  // Mutant: drop the comparison from `requireParent`.
  it.each([
    ["GET", "/v1/alerts"],
    ["GET", "/v1/digests/prefs"],
    ["POST", "/v1/digests/send-now"],
    ["GET", "/v1/family/me"],
    ["GET", "/v1/family/export"],
    ["GET", "/v1/me/notification-levels"],
  ] as const)("%s %s refuses a token that names another family than the row", async (method, url) => {
    const app = await buildApp(async (a) => {
      await a.register(alertsRoutes, { prefix: "/v1/alerts" });
      await a.register(digestRoutes, { prefix: "/v1/digests" });
      await a.register(familyRoutes, { prefix: "/v1/family" });
      await a.register(meRoutes, { prefix: "/v1/me" });
    }, "");
    const res = await app.inject({ method, url, headers: authHeader(app, "fam-old") });
    expect(res.statusCode).toBe(401); // the app goes to the sign-in, not into pages that all fail
    expect(res.json()).toEqual({ error: "session_revoked" });
    expect(prismaMock.family.findUnique).not.toHaveBeenCalled();
    expect(prismaMock.alert.findMany).not.toHaveBeenCalled();
    expect(prismaMock.digestPrefs.findUnique).not.toHaveBeenCalled();
    if (url === "/v1/digests/prefs") {
      // After signing in again the token names the row's family.
      expect((await app.inject({ method, url, headers: authHeader(app, "fam-1") })).statusCode).toBe(200);
    }
    await app.close();
  });
});
