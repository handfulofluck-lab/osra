import { createHash } from "node:crypto";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authRoutes } from "../src/routes/auth.js";
import { SIGNUP_ALLOWED, signupAllowed } from "../src/lib/signupList.js";
import { SIGNUP_CONSENTS, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const sha = (text: string) => createHash("sha256").update(text).digest("hex");
const LISTED = "team+one@example.test";
const list = `${sha("team+two@example.test")},${sha(LISTED)}`;

describe("signupAllowed", () => {
  const allowed = (email: string, value?: string) => signupAllowed(email, value === undefined ? {} : { [SIGNUP_ALLOWED]: value });

  it("lets everyone in when nothing is set, or when it says open", () => {
    expect(allowed("anyone@example.test")).toBe(true);
    expect(allowed("anyone@example.test", "open")).toBe(true);
  });

  it("lets only a listed address in, whatever its spelling", () => {
    expect(allowed(LISTED, list)).toBe(true);
    expect(allowed(`  ${LISTED.toUpperCase()} `, list)).toBe(true);
    expect(allowed("team@example.test", list)).toBe(false);
    expect(allowed("team+one@example.test.example.com", list)).toBe(false);
  });

  it("lets nobody in when the value matches nobody", () => {
    for (const value of ["", ",", " ", "Open", "true", "*", LISTED]) expect(allowed(LISTED, value)).toBe(false);
  });
});

describe("POST /v1/auth/register with a sign-up list (#637)", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;
  const register = (email: string) =>
    app.inject({
      method: "POST",
      url: "/v1/auth/register",
      payload: {
        email,
        password: "CorrectHorseBatteryStaple!",
        displayName: "New Parent",
        familyName: "New Family",
        region: "US",
        consents: { ...SIGNUP_CONSENTS },
      },
    });

  beforeEach(async () => {
    resetPrismaMock();
    prismaMock.parent.findUnique.mockResolvedValue(null);
    prismaMock.family.create.mockResolvedValue({ id: "fam-1" });
    prismaMock.parent.create.mockResolvedValue({ id: "parent-1" });
    prismaMock.parentConsentEvent.create.mockResolvedValue({ id: "pce-1" });
    vi.stubEnv(SIGNUP_ALLOWED, list);
    app = await buildApp(authRoutes, "/v1/auth");
  });
  afterEach(async () => {
    vi.unstubAllEnvs();
    await app.close();
  });

  it("creates the account of a listed address", async () => {
    const res = await register(LISTED);
    expect(res.statusCode).toBe(202);
    expect(prismaMock.parent.create).toHaveBeenCalledTimes(1);
  });

  it("refuses any other address before it looks anything up", async () => {
    const res = await register("stranger@example.test");
    expect(res.statusCode).toBe(403);
    expect(res.json()).toEqual({ error: "signup_closed" });
    expect(prismaMock.parent.findUnique).not.toHaveBeenCalled();
    expect(prismaMock.family.create).not.toHaveBeenCalled();
    expect(prismaMock.parent.create).not.toHaveBeenCalled();
  });

  it("answers the same for an unlisted address that already has an account", async () => {
    const unknown = await register("stranger@example.test");
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-9", email: "old@example.test" });
    const known = await register("old@example.test");
    expect([known.statusCode, known.body]).toEqual([unknown.statusCode, unknown.body]);
  });
});
