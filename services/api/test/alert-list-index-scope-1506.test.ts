import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

// #1506: the parent alert list and its count must filter on the indexed `Alert.familyId` column,
// never on an OR that joins Child (that OR full-scanned "Alert" on every refresh in the 3 Dec soak).
const route = readFileSync(resolve(__dirname, "../src/routes/alerts.ts"), "utf8");
const listHandler = route
  .slice(route.indexOf('app.get("/"'), route.indexOf('app.post("/:id/ack"'))
  .replace(/\/\/.*$/gm, "");

describe("parent alert list stays index-backed (#1506)", () => {
  it("scopes by Alert.familyId and has no OR / child join in the list filter", () => {
    expect(listHandler).toMatch(/familyId: user\.familyId,/);
    expect(listHandler).not.toMatch(/OR:\s*\[/);
    expect(listHandler).not.toMatch(/child:\s*\{\s*familyId/);
  });

  it("ships an idempotent backfill so no older child-scoped alert is hidden", () => {
    const sql = readFileSync(resolve(__dirname, "../prisma/migrations/0058_alert_family_backfill/migration.sql"), "utf8");
    expect(sql).toMatch(/UPDATE "Alert"/);
    expect(sql).toMatch(/"familyId" IS NULL/);
  });

  it("keeps a (familyId, lastActivityAt, id) index that serves the ordered page and the count", () => {
    const schema = readFileSync(resolve(__dirname, "../prisma/schema.prisma"), "utf8");
    expect(schema).toMatch(/@@index\(\[familyId, lastActivityAt, id\]\)/);
  });
});
