import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

/**
 * osra-security#180: offline guard for the model drift that `prisma migrate diff` reports against
 * the applied migrations (0001_init + 0002_location_ping_device_cascade). The model is corrected to
 * match the applied migrations: the database remains the intended behaviour. The authoritative
 * no-allow-list guard is prisma-drift-guard-db.test.ts (shadow-database migrate diff); this fast
 * offline guard fails on reverting any of the 19 corrected declarations without a database.
 *
 * Mutants: reverting one `@default(dbgenerated("gen_random_uuid()"))` to `@default(uuid())`, one
 * `onDelete: Cascade`, or one `onDelete: NoAction` must fail its named assertion below.
 */
const schemaPath = fileURLToPath(new URL("../prisma/schema.prisma", import.meta.url));
const schema = readFileSync(schemaPath, "utf8").replace(/\r\n/g, "\n");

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

const DB_DEFAULT_LITERAL = /@default\(dbgenerated\("gen_random_uuid\(\)"\)\)(?=\s|$)/;

function modelLines(name: string): string[] {
  const lines = schema.split("\n");
  const start = lines.findIndex((l) => l.trim() === `model ${name} {`);
  if (start < 0) throw new Error(`model ${name} not found in schema.prisma`);
  const out: string[] = [];
  for (let i = start + 1; i < lines.length; i++) {
    if (lines[i].trim() === "}") return out;
    out.push(lines[i]);
  }
  throw new Error(`model ${name} is not closed`);
}

function stripTrailingComment(line: string): string {
  return line.replace(/\s*\/\/.*$/, "");
}

function relationOnDelete(model: string, field: string): string | undefined {
  const line = modelLines(model).find((l) =>
    new RegExp(`^\\s+${field}\\s+\\S+\\??\\s+@relation\\(`).test(stripTrailingComment(l)),
  );
  if (!line) throw new Error(`relation ${model}.${field} not found`);
  return stripTrailingComment(line).match(/onDelete:\s*(\w+)/)?.[1];
}

function idLine(model: string): string {
  const line = modelLines(model).find((l) => /^\s+id\s+String\b/.test(stripTrailingComment(l)));
  if (!line) throw new Error(`id field of ${model} not found`);
  return stripTrailingComment(line);
}

describe("Prisma model matches applied migrations (osra-security#180)", () => {
  it.each(DB_DEFAULT_MODELS)("%s.id uses the database gen_random_uuid() default", (model) => {
    const line = idLine(model);
    expect(line).toMatch(DB_DEFAULT_LITERAL);
    expect(line).not.toMatch(/@default\(uuid\(\)\)(?=\s|$)/);
  });

  it.each(CASCADE_RELATIONS)("%s.%s relation declares onDelete: Cascade", (model, field) => {
    expect(relationOnDelete(model, field)).toBe("Cascade");
  });

  it.each(NO_ACTION_RELATIONS)("%s.%s relation declares onDelete: NoAction", (model, field) => {
    expect(relationOnDelete(model, field)).toBe("NoAction");
  });
});
