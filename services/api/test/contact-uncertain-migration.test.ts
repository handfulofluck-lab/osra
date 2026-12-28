import { readFileSync } from "node:fs";
import { expect, it } from "vitest";

it("adds SocialEvent.contactUncertain after the context migration without dropping history", () => {
  const schema = readFileSync(new URL("../prisma/schema.prisma", import.meta.url), "utf8");
  const migration = readFileSync(
    new URL("../prisma/migrations/0052_contact_uncertain/migration.sql", import.meta.url),
    "utf8",
  );

  expect(schema).toContain("contactUncertain Boolean @default(false)");
  expect(migration).toContain('ALTER TABLE "SocialEvent"');
  expect(migration).toContain('"contactUncertain" BOOLEAN NOT NULL DEFAULT false');
  expect(migration).not.toMatch(/DROP TABLE/i);
});
