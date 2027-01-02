import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { PrismaClient } from "@prisma/client";
import { describe, expect, it, vi } from "vitest";
import { createOwnedSchema, requireDataUrl, resolvePrismaCli } from "./prisma-test-urls.js";

const target = requireDataUrl(process.env.OSRA_TEST_DATABASE_URL);
if (!target && process.env.OSRA_REQUIRE_DATABASE_TESTS === "1") {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}

// Mutants: removing the prefetch still sends once but attempts duplicate INSERTs. Matching only
// the family, date or kind loses a due delivery. Test the real query with a local mail sink.
describe.runIf(target)("digest claims on PostgreSQL", () => {
  it("inserts only missing claims and makes no inserts on a repeat tick", async () => {
    const schema = "digest_" + randomUUID().replaceAll("-", "");
    const url = new URL(target!);
    url.searchParams.set("schema", schema);
    const prisma = new PrismaClient({
      datasources: { db: { url: url.href } },
      log: [{ emit: "event", level: "query" }],
    });
    let inserts = 0;
    prisma.$on("query", ({ query }) => {
      if (/INSERT INTO .*"DigestSend"/i.test(query)) inserts++;
    });
    let owned: Awaited<ReturnType<typeof createOwnedSchema>> | undefined;
    const { setEmailSender } = await import("../src/lib/email/index.js");
    try {
      owned = await createOwnedSchema(prisma, schema);
      await promisify(execFile)(process.execPath, [resolvePrismaCli(), "migrate", "deploy"], {
        cwd: fileURLToPath(new URL("..", import.meta.url)),
        env: { ...process.env, DATABASE_URL: url.href },
      });
      vi.doMock("../src/db.js", () => ({ prisma }));
      vi.stubEnv("DIGEST_HOUR", "18");
      const { runDigestsDue } = await import("../src/jobs/digestScheduler.js");
      const keys: string[] = [];
      setEmailSender({ name: "capture", async send(message) {
        keys.push(message.idempotencyKey!);
        return { ok: true };
      } });
      for (const id of ["first", "second"]) {
        await prisma.family.create({ data: { id, name: id, timezone: "UTC", region: "EU" } });
        await prisma.parent.create({ data: {
          familyId: id, displayName: id, email: id + "@example.test", passwordHash: "unused",
        } });
        await prisma.digestPrefs.create({ data: { familyId: id, dailyEmail: true, weeklyEmail: true } });
      }
      await prisma.digestSend.createMany({ data: [
        { familyId: "first", kind: "daily", period: "2027-01-03", failedReason: "permanent" },
        { familyId: "second", kind: "daily", period: "2027-01-02" },
        { familyId: "second", kind: "weekly", period: "2026-W53" },
      ] });
      inserts = 0;
      const sunday = new Date("2027-01-03T19:00:00Z");
      expect(await runDigestsDue(sunday)).toEqual({ attempted: 2, sent: 2 });
      expect(keys.sort()).toEqual(["digest:first:weekly:2026-W53", "digest:second:daily:2027-01-03"]);
      expect(inserts).toBe(2);
      inserts = 0;
      expect(await runDigestsDue(new Date(+sunday + 900_000))).toEqual({ attempted: 0, sent: 0 });
      expect(keys).toHaveLength(2);
      expect(inserts).toBe(0);
      expect(await prisma.digestSend.count()).toBe(5);
    } finally {
      setEmailSender(null);
      vi.unstubAllEnvs();
      vi.doUnmock("../src/db.js");
      try { await owned?.drop(); } finally { await prisma.$disconnect(); }
    }
  }, 120_000);
});
