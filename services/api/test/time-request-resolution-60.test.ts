import { readdirSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { timeDecisionSchema } from "../src/lib/timeRequests.js";

/**
 * #1577 follow-up (Karim's live test, 11 Dec): approving a 1-hour extra-time request failed with a 500
 * because `timeDecisionSchema` accepted 60 while the database CHECK from 0048 still allowed only 15 and 30.
 *
 * These rows read the migration text (no database). They pin the CHECK's allowed minutes to exactly the
 * minutes `timeDecisionSchema` accepts, so the two cannot drift apart again. The real-Postgres proof that
 * the constraint accepts 60 and refuses 45 is `time-request-resolution-60-db.test.ts`.
 *
 * Mutants: delete 0064 (the newest CHECK is 0048's 15/30) → row 1 fails; add 45 to the schema or to the
 * CHECK only → row 1 fails; widen the decline arm to allow minutes → row 2 fails.
 */
const migrationsDir = new URL("../prisma/migrations/", import.meta.url);

/** The newest migration that defines `TimeRequestResolution_decision`, as the database ends up with it. */
function latestDecisionCheck(): { name: string; sql: string } {
  const names = readdirSync(migrationsDir, { withFileTypes: true })
    .filter((e) => e.isDirectory())
    .map((e) => e.name)
    .sort();
  let found: { name: string; sql: string } | undefined;
  for (const name of names) {
    const sql = readFileSync(new URL(`${name}/migration.sql`, migrationsDir), "utf8");
    if (/CONSTRAINT "TimeRequestResolution_decision"\s+CHECK/.test(sql)) found = { name, sql };
  }
  if (!found) throw new Error("no migration defines TimeRequestResolution_decision");
  return found;
}

/** Every grant value `timeDecisionSchema` accepts, found by asking the schema itself. */
function schemaGrantMinutes(): number[] {
  const accepted: number[] = [];
  for (let minutes = 0; minutes <= 24 * 60; minutes++) {
    if (timeDecisionSchema.safeParse({ action: "grant", minutes }).success) accepted.push(minutes);
  }
  return accepted;
}

describe("TimeRequestResolution_decision matches timeDecisionSchema", () => {
  it("the newest CHECK allows exactly the grant minutes the route accepts (15, 30, 60)", () => {
    const { name, sql } = latestDecisionCheck();
    const list = /"action" = 'grant' AND "minutes" IS NOT NULL AND "minutes" IN \(([^)]*)\)/.exec(sql);
    expect(list, `grant arm not found in ${name}`).not.toBeNull();
    const allowed = list![1].split(",").map((v) => Number(v.trim())).sort((a, b) => a - b);
    expect(allowed).toEqual(schemaGrantMinutes());
    expect(allowed).toEqual([15, 30, 60]);
    expect(name).toBe("0064_time_request_resolution_60");
  });

  it("0064 replaces the constraint in place and leaves the decline arm and the data alone", () => {
    const { sql } = latestDecisionCheck();
    expect(sql).toContain('ALTER TABLE "TimeRequestResolution" DROP CONSTRAINT IF EXISTS "TimeRequestResolution_decision";');
    expect(sql).toContain(`OR ("action" = 'decline' AND "minutes" IS NULL))`);
    expect(sql).not.toMatch(/(?:^|\n)\s*(DROP TABLE|UPDATE|DELETE|INSERT|TRUNCATE)\b/i);
    expect(sql).not.toMatch(/NOT VALID/i);
  });

  it("the route schema still refuses 45 and a decline that carries minutes", () => {
    expect(timeDecisionSchema.safeParse({ action: "grant", minutes: 45 }).success).toBe(false);
    expect(timeDecisionSchema.safeParse({ action: "decline", minutes: 60 }).success).toBe(false);
    expect(timeDecisionSchema.safeParse({ action: "grant", minutes: 60 }).success).toBe(true);
  });
});
