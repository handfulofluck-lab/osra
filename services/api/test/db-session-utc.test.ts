import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { assertDatabaseTls } from "../src/lib/databaseTls.js";

/**
 * Unit tests for `withUtcSessionTimeZone` and `createClient()` / `replacePrismaPool()` wiring (#2100, 8204376022).
 * Real-Postgres proof against an `Asia/Dubai` database lives in `db-session-utc-db.test.ts`.
 *
 * Mutants:
 * - Omit `withUtcSessionTimeZone` in `createClient()` -> initial and failover URL assertions fail.
 * - Drop existing `options` when adding `-c TimeZone=UTC` -> `lock_timeout=5s` preservation tests fail.
 * - Rewrite non-`options` params through `URLSearchParams` -> `sslcert` verbatim preservation test fails.
 */
const ctorOptions = vi.hoisted(() => [] as Array<Record<string, unknown>>);

vi.mock("@prisma/client", () => ({
  Prisma: {},
  PrismaClient: class {
    constructor(opts?: Record<string, unknown>) {
      ctorOptions.push(opts ?? {});
    }
    $on() {
      /* no query events here */
    }
    $queryRaw() {
      return Promise.resolve([{ ok: 1 }]);
    }
    $disconnect() {
      return Promise.resolve();
    }
  },
}));

describe("withUtcSessionTimeZone (#2100, 8204376022)", () => {
  let withUtcSessionTimeZone: typeof import("../src/db.js").withUtcSessionTimeZone;

  beforeEach(async () => {
    vi.resetModules();
    ctorOptions.length = 0;
    ({ withUtcSessionTimeZone } = await import("../src/db.js"));
  });

  it("appends -c TimeZone=UTC when DATABASE_URL has no query string", () => {
    expect(withUtcSessionTimeZone("postgresql://postgres@127.0.0.1:5432/osra")).toBe(
      "postgresql://postgres@127.0.0.1:5432/osra?options=-c%20TimeZone%3DUTC",
    );
    expect(withUtcSessionTimeZone("postgres://postgres@127.0.0.1:5432/osra")).toBe(
      "postgres://postgres@127.0.0.1:5432/osra?options=-c%20TimeZone%3DUTC",
    );
  });

  it("preserves existing options (such as lock_timeout=5s) ahead of -c TimeZone=UTC", () => {
    const migrationStyle =
      "postgresql://admin:enc@db.internal:5432/osra?schema=public&options=-c%20lock_timeout%3D5s";
    const out = withUtcSessionTimeZone(migrationStyle)!;
    expect(out).toBe(
      "postgresql://admin:enc@db.internal:5432/osra?schema=public&options=-c%20lock_timeout%3D5s%20-c%20TimeZone%3DUTC",
    );
    expect(new URL(out).searchParams.get("options")).toBe("-c lock_timeout=5s -c TimeZone=UTC");

    // Also preserves `+`-encoded and repeated `options` entries in order.
    const repeated =
      "postgresql://postgres@127.0.0.1:5432/osra?options=-c+lock_timeout%3D5s&options=-c%20statement_timeout%3D10s";
    expect(new URL(withUtcSessionTimeZone(repeated)!).searchParams.get("options")).toBe(
      "-c lock_timeout=5s -c statement_timeout=10s -c TimeZone=UTC",
    );
  });

  it("overrides an earlier non-UTC TimeZone option by placing -c TimeZone=UTC last", () => {
    const dubai = "postgresql://postgres@127.0.0.1:5432/osra?options=-c%20TimeZone%3DAsia/Dubai";
    const out = withUtcSessionTimeZone(dubai)!;
    expect(new URL(out).searchParams.get("options")).toBe("-c TimeZone=Asia/Dubai -c TimeZone=UTC");
  });

  it("is idempotent when applied more than once", () => {
    const once = withUtcSessionTimeZone(
      "postgresql://postgres@127.0.0.1:5432/osra?schema=public&options=-c%20lock_timeout%3D5s",
    );
    expect(withUtcSessionTimeZone(once)).toBe(once);
  });

  it("keeps other query parameters (including sslcert) untouched and passes DATABASE_TLS_VERIFY", () => {
    const prod =
      "postgresql://osra:p%40ss@rds.example.com:5432/osra?schema=public&sslmode=require&sslaccept=strict&sslcert=/etc/osra/rds-root.pem";
    const out = withUtcSessionTimeZone(prod)!;
    expect(out).toContain("sslcert=/etc/osra/rds-root.pem");
    expect(out).toBe(`${prod}&options=-c%20TimeZone%3DUTC`);

    const fakePem = "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n";
    expect(() =>
      assertDatabaseTls(
        { DATABASE_TLS_VERIFY: "required", DATABASE_URL: out },
        { exists: (p) => p === "/etc/osra/rds-root.pem", read: () => fakePem },
      ),
    ).not.toThrow();
  });

  it("returns undefined for empty input and leaves non-Postgres URLs untouched", () => {
    expect(withUtcSessionTimeZone(undefined)).toBeUndefined();
    expect(withUtcSessionTimeZone("   ")).toBeUndefined();
    expect(withUtcSessionTimeZone("not-a-url")).toBe("not-a-url");
    expect(withUtcSessionTimeZone("mysql://u:p@host/db")).toBe("mysql://u:p@host/db");
  });
});

describe("db.ts createClient() and replacePrismaPool() enforce UTC session zone", () => {
  const prevUrl = process.env.DATABASE_URL;

  beforeEach(() => {
    vi.useFakeTimers();
    vi.resetModules();
    ctorOptions.length = 0;
  });

  afterEach(() => {
    vi.useRealTimers();
    if (prevUrl === undefined) delete process.env.DATABASE_URL;
    else process.env.DATABASE_URL = prevUrl;
  });

  it("passes the UTC-enforced URL to both the initial client and failover replacements", async () => {
    process.env.DATABASE_URL =
      "postgresql://postgres@127.0.0.1:5432/osra?schema=public&options=-c%20lock_timeout%3D5s";
    const db = await import("../src/db.js");

    expect(ctorOptions).toHaveLength(1);
    const expectedUrl =
      "postgresql://postgres@127.0.0.1:5432/osra?schema=public&options=-c%20lock_timeout%3D5s%20-c%20TimeZone%3DUTC";
    expect(ctorOptions[0]).toMatchObject({ datasources: { db: { url: expectedUrl } } });

    const tries = await db.replacePrismaPool({ probeTimeoutMs: 50, probePauseMs: 10, retireAfterMs: 100 });
    expect(tries).toBe(1);
    expect(ctorOptions).toHaveLength(2);
    expect(ctorOptions[1]).toMatchObject({ datasources: { db: { url: expectedUrl } } });
  });

  it("omits datasources override when DATABASE_URL is unset", async () => {
    delete process.env.DATABASE_URL;
    await import("../src/db.js");
    expect(ctorOptions).toHaveLength(1);
    expect(ctorOptions[0]).not.toHaveProperty("datasources");
  });
});
