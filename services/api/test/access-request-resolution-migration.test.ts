import { existsSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const schema = readFileSync(new URL("../prisma/schema.prisma", import.meta.url), "utf8");
const migrationUrl = new URL("../prisma/migrations/0056_access_request_resolution/migration.sql", import.meta.url);
const migration = existsSync(migrationUrl) ? readFileSync(migrationUrl, "utf8") : "";

describe("0056 AccessRequestResolution schema and migration", () => {
  it("adds the alert relation and server-owned receipt fields to Prisma", () => {
    // Mutants: omit the Alert relation, make the receipt many-to-one, or drop the actor's server identity.
    expect(schema).toMatch(/model Alert \{[\s\S]*accessRequestResolution\s+AccessRequestResolution\?/);
    expect(schema).toMatch(/model AccessRequestResolution \{\s*alertId\s+String\s+@id\s*action\s+String\s*actorName\s+String\s*actorParentId\s+String\s*resolvedAt\s+DateTime\s+@default\(now\(\)\)\s+@db\.Timestamptz\(3\)\s*alert\s+Alert\s+@relation\(fields: \[alertId\], references: \[id\], onDelete: Cascade\)\s*\}/);
  });

  it("creates one cascade-keyed receipt with exactly the two allowed actions", () => {
    // Mutants: omit 0056, the primary key, cascade, or action CHECK; or add a destructive/backfill statement.
    expect(migration).toContain('CREATE TABLE "AccessRequestResolution"');
    expect(migration).toContain('"alertId" TEXT PRIMARY KEY REFERENCES "Alert" ("id") ON DELETE CASCADE ON UPDATE CASCADE');
    expect(migration).toContain('"action" TEXT NOT NULL');
    expect(migration).toContain('"actorName" TEXT NOT NULL');
    expect(migration).toContain('"actorParentId" TEXT NOT NULL');
    expect(migration).toContain('"resolvedAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP');
    expect(migration).toContain('CONSTRAINT "AccessRequestResolution_action"');
    expect(migration).toContain("CHECK (\"action\" IN ('allowed', 'kept_blocked'))");
    expect(migration).not.toMatch(/(?:^|\n)\s*(DROP|ALTER|UPDATE|DELETE|INSERT)\b/i);
  });
});
