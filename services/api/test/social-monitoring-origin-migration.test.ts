import { existsSync, readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

const schema = readFileSync(fileURLToPath(new URL("../prisma/schema.prisma", import.meta.url)), "utf8");
const migrationPath = fileURLToPath(new URL("../prisma/migrations/0070_social_monitoring_origin/migration.sql", import.meta.url));
const migration = existsSync(migrationPath) ? readFileSync(migrationPath, "utf8") : "";
const demoSeed = readFileSync(fileURLToPath(new URL("../scripts/seed.ts", import.meta.url)), "utf8");
const loadtestSeed = readFileSync(fileURLToPath(new URL("../scripts/loadtest-seed.ts", import.meta.url)), "utf8");

describe("social monitoring origin migration (#1899)", () => {
  it("adds only a nullable column and never backfills existing choices", () => {
    // Mutant: a default or UPDATE silently turns legacy unknown choices into seeded/submitted.
    expect(existsSync(migrationPath)).toBe(true);
    expect(schema).toMatch(/socialMonitoringOrigin\s+String\?/);
    expect(migration).toContain('ALTER TABLE "RuleSet" ADD COLUMN "socialMonitoringOrigin" TEXT;');
    expect(migration).not.toMatch(/\b(UPDATE|INSERT|DELETE)\b/i);
    expect(migration).not.toMatch(/socialMonitoringOrigin[^\n]+DEFAULT/i);
  });

  it("marks fresh demo and load-test rows seeded without a reseed update", () => {
    // Mutant: omitting create-only provenance makes fresh fixtures legacy unknown.
    expect(demoSeed).toContain("update: {}");
    expect(demoSeed).toContain('socialMonitoringOrigin: "seeded"');
    expect(loadtestSeed).toMatch(/rules\.push\(\{[\s\S]*?socialMonitoringOrigin: "seeded"/);
  });
});
