import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

/**
 * osra-security#180: offline guard for the model drift that `prisma migrate diff` reports against
 * the applied migrations (0001_init + 0002_location_ping_device_cascade). The model is corrected to
 * match the applied migrations: the database remains the intended behaviour. The authoritative
 * no-allow-list guard is prisma-drift-guard-db.test.ts (real migrate diff against a fresh schema);
 * this fast offline guard fails on reverting any of the 19 corrected declarations without a database.
 *
 * Mutants: reverting one `@default(dbgenerated("gen_random_uuid()"))` to `@default(uuid())`, one
 * `onDelete: Cascade`, or one `onDelete: NoAction` must fail its named assertion below.
 */
const schemaPath = fileURLToPath(new URL("../prisma/schema.prisma", import.meta.url));
const schema = readFileSync(schemaPath, "utf8");

const DB_DEFAULT_MODELS = [
  "Alert",
  "Child",
  "ConsentRecord",
  "Device",
  "Family",
  "Geofence",
  "LocationPing",
  "Parent",
  "RuleSet",
] as string[];

const CASCADE_RELATIONS: Array<[string, string]> = [
  ["Alert", "child"],
  ["ConsentRecord", "child"],
  ["Device", "child"],
  ["Geofence", "child"],
  ["LocationPing", "child"],
  ["LocationPing", "device"],
  ["RuleSet", "child"],
];

const NO_ACTION_RELATIONS: Array<[string, string]> = [
  ["Child", "family"],
  ["Parent", "family"],
  ["ConsentRecord", "parent"],
];

function modelBlock(name: string): string {
  const match = schema.match(new RegExp(`model ${name} \\{\\n([\\s\\S]*?)\\n\\}`));
  if (!match) throw new Error(`model ${name} not found in schema.prisma`);
  return match[1];
}

function relationOnDelete(model: string, field: string): string | undefined {
  const block = modelBlock(model);
  const line = block.split("\n").find((l) => new RegExp(`^\\s+${field}\\s+\\S+\\??\\s+@relation\\(`).test(l));
  if (!line) throw new Error(`relation ${model}.${field} not found`);
  return line.match(/onDelete:\s*(\w+)/)?.[1];
}

function idDefault(model: string): string | undefined {
  const block = modelBlock(model);
  const line = block.split("\n").find((l) => /^\s+id\s+String\b/.test(l));
  if (!line) throw new Error(`id field of ${model} not found`);
  return line.match(/@default\(([^)]*(?:\([^)]*\))?[^)]*)\)/)?.[0];
}

describe("Prisma model matches applied migrations (osra-security#180)", () => {
  it.each(DB_DEFAULT_MODELS)("%s.id uses the database gen_random_uuid() default", (model) => {
    expect(idDefault(model)).toBe('@default(dbgenerated("gen_random_uuid()"))');
    expect(modelBlock(model)).not.toMatch(/^\s+id\s+String\b.*@default\(uuid\(\)\)/m);
  });

  it.each(CASCADE_RELATIONS)("%s.%s relation declares onDelete: Cascade", (model, field) => {
    expect(relationOnDelete(model, field)).toBe("Cascade");
  });

  it.each(NO_ACTION_RELATIONS)("%s.%s relation declares onDelete: NoAction", (model, field) => {
    expect(relationOnDelete(model, field)).toBe("NoAction");
  });
});
