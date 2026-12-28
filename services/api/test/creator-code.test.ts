import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authRoutes } from "../src/routes/auth.js";
import { consentCopyRoutes } from "../src/routes/consentCopy.js";
import { familyRoutes } from "../src/routes/family.js";
import { SIGNUP_CONSENTS, authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/** #2484 part 9: a YouTuber's code. The row itself, on a real Postgres, is in `creator-code-db.test.ts`. */
const signUp = (over: Record<string, unknown> = {}) => ({
  email: "new@osratech.com", password: "CorrectHorseBatteryStaple!", displayName: "New Parent", familyName: "New Family", region: "US",
  consents: { ...SIGNUP_CONSENTS }, ...over,
});

describe("a YouTuber's code", () => {
  beforeEach(() => {
    resetPrismaMock();
    vi.stubEnv("CREATOR_CODES", "OSRA1, sami-20,x,no spaces allowed here at all");
    prismaMock.parent.findUnique.mockResolvedValue(null);
    prismaMock.family.create.mockResolvedValue({ id: "fam-1" });
    prismaMock.parent.create.mockResolvedValue({ id: "parent-1" });
    prismaMock.parentConsentEvent.create.mockResolvedValue({ id: "pce-1" });
  });
  afterEach(() => vi.unstubAllEnvs());

  const register = async (over: Record<string, unknown>) => {
    const app = await buildApp(authRoutes, "/v1/auth");
    const res = await app.inject({ method: "POST", url: "/v1/auth/register", payload: signUp(over) });
    await app.close();
    return res;
  };
  const owner = () => prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [], email: "o@example.com" });
  const family = async (method: "GET" | "POST", url: string, payload?: Record<string, unknown>) => {
    const app = await buildApp(familyRoutes, "/v1/family");
    const res = await app.inject({ method, url: `/v1/family${url}`, headers: authHeader(app), payload });
    await app.close();
    return res;
  };

  // Mutants: store what the parent typed; save without the date.
  it("is stored at sign-up as we gave it out, with the date, however it was typed", async () => {
    expect((await register({ creatorCode: " Sami 20 " })).statusCode).toBeLessThan(300);
    expect(prismaMock.family.create.mock.calls[0][0].data).toMatchObject({ creatorCode: "SAMI20", creatorCodeAt: expect.any(Date) });
  });

  // Mutants: take any text; ask about the address first, so the two answers differ.
  it("that we never gave out stops the sign-up with the same answer for every address", async () => {
    for (const known of [null, { id: "p", email: "new@osratech.com", passwordHash: "x" }]) {
      prismaMock.parent.findUnique.mockResolvedValue(known);
      const res = await register({ creatorCode: "Fatima, 7 years" });
      expect([res.statusCode, res.json()]).toEqual([400, { error: "unknown_code" }]);
    }
    expect(prismaMock.parent.findUnique).not.toHaveBeenCalled();
    expect(prismaMock.family.create).not.toHaveBeenCalled();
  });

  it("is not needed: without one, or with an empty field, nothing is stored", async () => {
    for (const over of [{}, { creatorCode: "  " }]) expect((await register(over)).statusCode).toBeLessThan(300);
    for (const [{ data }] of prismaMock.family.create.mock.calls) expect(data).not.toHaveProperty("creatorCode");
  });

  // Mutants: ignore the switch in one of the four places.
  it("is closed while we have given out none: no field in the app, and no code is taken", async () => {
    vi.stubEnv("CREATOR_CODES", "");
    expect((await register({ creatorCode: "OSRA1" })).json()).toEqual({ error: "unknown_code" });
    owner();
    prismaMock.familyPurchase.findMany.mockResolvedValue([]);
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", storeAccountId: "b".repeat(32), creatorCode: null });
    expect((await family("POST", "/creator-code", { code: "OSRA1" })).json()).toEqual({ error: "unknown_code" });
    expect((await family("GET", "/entitlement")).json()).not.toHaveProperty("creator_code_open");
    const app = await buildApp(consentCopyRoutes, "/v1");
    expect((await app.inject({ url: "/v1/consent-copy?locale=en" })).json()).not.toHaveProperty("creatorCodeOpen");
    vi.stubEnv("CREATOR_CODES", "OSRA1");
    expect((await app.inject({ url: "/v1/consent-copy?locale=en" })).json()).toMatchObject({ creatorCodeOpen: true });
    await app.close();
  });

  it("can be entered later by the owner, and a second one is refused", async () => {
    owner();
    prismaMock.family.updateMany.mockResolvedValueOnce({ count: 1 }).mockResolvedValueOnce({ count: 0 });
    expect((await family("POST", "/creator-code", { code: "osra1" })).statusCode).toBe(204);
    expect(prismaMock.family.updateMany.mock.calls[0][0]).toMatchObject({ where: { id: "fam-1", creatorCode: null }, data: { creatorCode: "OSRA1" } });
    const second = await family("POST", "/creator-code", { code: "SAMI20" });
    expect([second.statusCode, second.json()]).toEqual([409, { error: "code_already_used" }]);
    expect((await family("POST", "/creator-code", { code: "X" })).json()).toEqual({ error: "unknown_code" });
  });

  // Mutants: let any parent enter one; tell a co-parent whether one was used.
  it("is the owner's: a co-parent can neither enter one nor see whether there is one", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "guardian", permissions: [], email: "g@example.com" });
    prismaMock.familyPurchase.findMany.mockResolvedValue([]);
    expect((await family("POST", "/creator-code", { code: "OSRA1" })).statusCode).toBe(403);
    expect(prismaMock.family.updateMany).not.toHaveBeenCalled();
    expect((await family("GET", "/entitlement")).json()).not.toHaveProperty("creator_code_open");
    prismaMock.family.findUnique.mockResolvedValue({
      id: "fam-1", name: "Demo", region: "US", timezone: "UTC", timezoneSource: "default", creatorCode: "OSRA1", creatorCodeAt: new Date(), parents: [], children: [],
    });
    expect((await family("GET", "/me")).body).not.toMatch(/creatorCode|OSRA1/);
  });

  it("tells the owner's app whether the field is still open", async () => {
    owner();
    prismaMock.familyPurchase.findMany.mockResolvedValue([]);
    for (const creatorCode of [null, "OSRA1"]) {
      prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", storeAccountId: "b".repeat(32), creatorCode });
      expect((await family("GET", "/entitlement")).json()).toMatchObject({ creator_code_open: creatorCode === null });
    }
  });
});
