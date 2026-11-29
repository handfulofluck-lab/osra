import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { stagingRoutes } from "../src/routes/staging.js";
import {
  STAGING_EMAIL_VERIFICATION_FIXTURE_SWITCH,
  stagingEmailVerificationFixtureEnabled,
} from "../src/lib/stagingEmailVerification.js";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * #1319 Task 6: the staging email-verification fixture. It must fail closed everywhere but an armed staging
 * server, act only on the signed-in parent, and be a production task-definition finding.
 */

const URL_PATH = "/v1/staging/email-verification/verify";
const ARMED = {
  [STAGING_EMAIL_VERIFICATION_FIXTURE_SWITCH]: "true",
  OSRA_DEPLOYMENT_SCOPE: "staging",
  NODE_ENV: "production", // staging runs NODE_ENV=production; the scope variable is what tells them apart
  AWS_REGION: "eu-north-1",
};
const KEYS = [...Object.keys(ARMED), "AWS_DEFAULT_REGION"];

type Row = { id: string; emailVerifiedAt: Date | null };

function wire(parentIds = ["parent-1", "parent-2"]) {
  resetPrismaMock();
  const parents = new Map<string, Row>(parentIds.map((id) => [id, { id, emailVerifiedAt: null }]));
  const tokens = parentIds.map((parentId) => ({ parentId, usedAt: null as Date | null }));
  const locked: string[] = [];
  const tx = {
    $queryRaw: async (_strings: TemplateStringsArray, parentId: string) => {
      locked.push(parentId);
      return parents.has(parentId) ? [{ id: parentId }] : [];
    },
    emailVerificationToken: {
      updateMany: async ({ where, data }: { where: { parentId: string; usedAt: null }; data: { usedAt: Date } }) => {
        let count = 0;
        for (const t of tokens) {
          if (t.parentId === where.parentId && t.usedAt === null) {
            t.usedAt = data.usedAt;
            count += 1;
          }
        }
        return { count };
      },
    },
    parent: {
      update: async ({ where, data }: { where: { id: string }; data: { emailVerifiedAt: Date } }) => {
        const row = parents.get(where.id)!;
        row.emailVerifiedAt = data.emailVerifiedAt;
        return row;
      },
    },
  };
  prismaMock.$transaction.mockImplementation(async (fn: (t: unknown) => Promise<unknown>) => fn(tx));
  return { parents, tokens, locked };
}

const saved: Record<string, string | undefined> = {};
beforeEach(() => {
  for (const k of KEYS) saved[k] = process.env[k];
  for (const k of KEYS) delete process.env[k];
});
afterEach(() => {
  for (const k of KEYS) {
    if (saved[k] === undefined) delete process.env[k];
    else process.env[k] = saved[k];
  }
});
const arm = (overrides: Record<string, string | undefined> = {}) => {
  for (const [k, v] of Object.entries({ ...ARMED, ...overrides })) {
    if (v === undefined) delete process.env[k];
    else process.env[k] = v;
  }
};

describe("stagingEmailVerificationFixtureEnabled fails closed", () => {
  it("S1 is on only with the switch at exactly 'true', staging scope and a non-production region", () => {
    expect(stagingEmailVerificationFixtureEnabled({ ...ARMED })).toBe(true);
    // Mutant: accept "1", "TRUE" or any truthy value.
    for (const v of ["1", "TRUE", "yes", "", " true"]) {
      expect(stagingEmailVerificationFixtureEnabled({ ...ARMED, [STAGING_EMAIL_VERIFICATION_FIXTURE_SWITCH]: v })).toBe(false);
    }
    expect(stagingEmailVerificationFixtureEnabled({ ...ARMED, [STAGING_EMAIL_VERIFICATION_FIXTURE_SWITCH]: undefined })).toBe(false);
  });

  it("S2 (Ahmed) refuses under NODE_ENV=production without the staging scope, even with the switch set", () => {
    // Mutant: key the gate on NODE_ENV alone, or treat any scope as staging.
    expect(stagingEmailVerificationFixtureEnabled({ ...ARMED, OSRA_DEPLOYMENT_SCOPE: undefined })).toBe(false);
    for (const scope of ["production", "loadtest", "Staging", "staging "]) {
      expect(stagingEmailVerificationFixtureEnabled({ ...ARMED, OSRA_DEPLOYMENT_SCOPE: scope })).toBe(false);
    }
  });

  it("S3 refuses in the production region even when the switch and the scope are both set", () => {
    // Mutant: drop the region fence.
    expect(stagingEmailVerificationFixtureEnabled({ ...ARMED, AWS_REGION: "eu-central-1" })).toBe(false);
    expect(stagingEmailVerificationFixtureEnabled({ ...ARMED, AWS_REGION: undefined, AWS_DEFAULT_REGION: "eu-central-1" })).toBe(false);
  });
});

describe("POST /v1/staging/email-verification/verify", () => {
  it("S4 a disarmed server answers a plain 404 before authentication and touches nothing", async () => {
    // Mutant: authenticate first (a 401 tells a stranger the route exists) or verify while disarmed.
    const { parents } = wire();
    const app = await buildApp(stagingRoutes, "/v1/staging");
    for (const env of [{}, { OSRA_DEPLOYMENT_SCOPE: undefined }, { AWS_REGION: "eu-central-1" }, { [STAGING_EMAIL_VERIFICATION_FIXTURE_SWITCH]: "false" }]) {
      for (const k of KEYS) delete process.env[k];
      if (Object.keys(env).length > 0) arm(env);
      const anon = await app.inject({ method: "POST", url: URL_PATH, payload: {} });
      const authed = await app.inject({ method: "POST", url: URL_PATH, headers: authHeader(app, "fam-1", "parent-1"), payload: {} });
      expect(anon.statusCode).toBe(404);
      expect(authed.statusCode).toBe(404);
      expect(anon.body).toBe(authed.body);
    }
    expect(parents.get("parent-1")!.emailVerifiedAt).toBeNull();
    expect(prismaMock.$transaction).not.toHaveBeenCalled();
    await app.close();
  });

  it("S5 armed, it still needs a live parent session", async () => {
    const { parents } = wire();
    arm();
    const app = await buildApp(stagingRoutes, "/v1/staging");
    const res = await app.inject({ method: "POST", url: URL_PATH, payload: {} });
    expect(res.statusCode).toBe(401);
    expect(parents.get("parent-1")!.emailVerifiedAt).toBeNull();
    await app.close();
  });

  it("S6 armed, it verifies only the caller's own account and retires the caller's live links", async () => {
    // Mutant: honour a parentId/email in the body, or leave the emailed link live after verifying.
    const { parents, tokens, locked } = wire();
    arm();
    const app = await buildApp(stagingRoutes, "/v1/staging");
    const res = await app.inject({
      method: "POST",
      url: URL_PATH,
      headers: authHeader(app, "fam-1", "parent-1"),
      payload: { parentId: "parent-2", email: "parent-2@example.invalid" },
    });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ emailVerified: true });
    expect(parents.get("parent-1")!.emailVerifiedAt).toBeInstanceOf(Date);
    expect(parents.get("parent-2")!.emailVerifiedAt).toBeNull();
    expect(tokens.find((t) => t.parentId === "parent-1")!.usedAt).toBeInstanceOf(Date);
    expect(tokens.find((t) => t.parentId === "parent-2")!.usedAt).toBeNull();
    expect(locked).toEqual(["parent-1"]);
    await app.close();
  });

  it("S7 armed, a session whose parent row is gone is refused without writing", async () => {
    const { parents } = wire(["parent-1"]);
    arm();
    const app = await buildApp(stagingRoutes, "/v1/staging");
    const res = await app.inject({ method: "POST", url: URL_PATH, headers: authHeader(app, "fam-1", "parent-gone"), payload: {} });
    expect(res.statusCode).toBe(401);
    expect(parents.get("parent-1")!.emailVerifiedAt).toBeNull();
    await app.close();
  });
});

describe("production guards", () => {
  const repo = (p: string) => readFileSync(fileURLToPath(new URL(`../../../${p}`, import.meta.url)), "utf8");

  it("S8 the switch and the scope are FORBIDDEN in a production task definition", () => {
    // Mutant: drop either FORBIDDEN entry; a production task definition could then carry the fixture.
    const check = repo("scripts/check-production-taskdef.mjs");
    const forbidden = check.slice(check.indexOf("const FORBIDDEN = {"), check.indexOf("const OPTIONAL = {"));
    expect(forbidden).toContain(`${STAGING_EMAIL_VERIFICATION_FIXTURE_SWITCH}:`);
    expect(forbidden).toContain("OSRA_DEPLOYMENT_SCOPE:");
  });

  it("S9 server.ts mounts the staging routes only behind the same gate", () => {
    const server = readFileSync(fileURLToPath(new URL("../src/server.ts", import.meta.url)), "utf8");
    const mount = server.indexOf('await app.register(stagingRoutes, { prefix: "/v1/staging" })');
    const gate = server.lastIndexOf("if (stagingEmailVerificationFixtureEnabled())", mount);
    expect(mount).toBeGreaterThan(0);
    expect(gate).toBeGreaterThan(0);
    expect(server.slice(gate, mount)).not.toContain("}");
  });
});
