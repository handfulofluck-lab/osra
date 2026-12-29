import { createRequire } from "node:module";
import path from "node:path";
import { fileURLToPath } from "node:url";

/** Shared helpers for the opt-in osra-security#180 Prisma tests. No connection is opened here. */

const LOOPBACK_NAMES = new Set(["localhost", "127.0.0.1", "::1", "[::1]"]);

export function parseLoopbackTrustUrl(raw: string | undefined, label: string): URL | undefined {
  if (!raw) return undefined;
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    throw new Error(`${label} is not a valid URL`);
  }
  if (url.protocol !== "postgres:" && url.protocol !== "postgresql:") {
    throw new Error(`${label} must use the postgres:// or postgresql:// scheme`);
  }
  if (!LOOPBACK_NAMES.has(url.hostname.toLowerCase())) {
    throw new Error(`${label} must point at loopback`);
  }
  if (url.password) throw new Error(`${label} must be trust-only without a password`);
  if (url.search || raw.includes("?")) {
    throw new Error(`${label} must not carry connection options`);
  }
  return url;
}

export function requireDataUrl(raw: string | undefined, label = "OSRA_TEST_DATABASE_URL"): URL | undefined {
  const url = parseLoopbackTrustUrl(raw, label);
  if (url && !/^\/osra_test_[a-z0-9_]+$/.test(url.pathname)) {
    throw new Error(`${label} must name a dedicated osra_test_* database`);
  }
  return url;
}

export function requireShadowUrl(raw: string | undefined, label = "OSRA_SHADOW_DATABASE_URL"): URL | undefined {
  const url = parseLoopbackTrustUrl(raw, label);
  if (url && !/^\/osra_shadow_[a-z0-9_]+$/.test(url.pathname)) {
    throw new Error(`${label} must name a dedicated disposable osra_shadow_* database`);
  }
  return url;
}

export function dbKey(url: URL): string {
  const host = LOOPBACK_NAMES.has(url.hostname.toLowerCase()) ? "loopback" : url.hostname.toLowerCase();
  const port = url.port || "5432";
  return `${host}:${port}/${url.pathname.replace(/^\//, "").toLowerCase()}`;
}

export function assertDistinctDatabases(a: URL | undefined, b: URL | undefined, message: string): void {
  if (a && b && dbKey(a) === dbKey(b)) throw new Error(message);
}

export function redactUrls(text: string): string {
  return text.replace(/postgres(?:ql)?:\/\/[^\s"'`]+/gi, "[redacted-url]");
}

export function formatPrismaFailure(kind: "deploy" | "diff-failed" | "diff-drift", error: unknown): Error {
  const e = error as { code?: number | string; stdout?: string; stderr?: string; message?: string };
  const stage =
    kind === "deploy"
      ? "prisma migrate deploy failed"
      : kind === "diff-failed"
        ? "prisma migrate diff failed"
        : "prisma migrate diff reported drift";
  const detail = redactUrls(`${e.stdout ?? ""}${e.stderr ?? ""}${e.message ?? ""}`);
  return new Error(`${stage} (exit ${String(e.code)}):\n${detail}`);
}

export function assertShadowRequirement(shadowTarget: URL | undefined, requireDatabaseTests: boolean): void {
  if (requireDatabaseTests && !shadowTarget) {
    throw new Error("OSRA_SHADOW_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
  }
}

export interface RawExecutor {
  $executeRawUnsafe(sql: string): Promise<unknown>;
}

/**
 * Creates the test's unique schema and returns its drop handle only after CREATE succeeds. When
 * CREATE fails nothing is returned, so cleanup never issues DROP for a schema this run does not own.
 */
export async function createOwnedSchema(
  db: RawExecutor,
  schema: string,
): Promise<{ drop(): Promise<unknown> }> {
  await db.$executeRawUnsafe(`CREATE SCHEMA "${schema}"`);
  let dropped = false;
  return {
    async drop() {
      if (dropped) return;
      await db.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${schema}" CASCADE`);
      dropped = true;
    },
  };
}

export function resolvePrismaCli(): string {
  const requireFromApi = createRequire(fileURLToPath(new URL("../package.json", import.meta.url)));
  let pkgPath: string;
  try {
    pkgPath = requireFromApi.resolve("prisma/package.json");
  } catch {
    pkgPath = path.resolve(fileURLToPath(new URL("../node_modules/prisma/package.json", import.meta.url)));
  }
  return path.join(path.dirname(pkgPath), "build", "index.js");
}
