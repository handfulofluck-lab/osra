import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

/**
 * #2484 part 9: a YouTuber's code on the family's own row, on a real Postgres. Runs on the loopback, trust-only
 * osra_test_* database CI provides, in its own schema. Made-up families only.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "creator_code_2484";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The creator code tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "creator_code_2484");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});

const { prisma } = await import("../src/db.js");
const { saveCreatorCode } = await import("../src/lib/creatorCode.js");
const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const newFamily = async (data: Record<string, unknown> = {}) => (await prisma.family.create({ data: { name: "Code Test", region: "EU", ...data } })).id;
const saved = (id: string) => prisma.family.findUniqueOrThrow({ where: { id }, select: { creatorCode: true, creatorCodeAt: true } });

describeDatabase("a YouTuber's code (real Postgres)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await promisify(execFile)(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: target!.toString() }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  // Mutants: let the last code win; leave the family out of the condition.
  it("the first of several at once counts, and only for that family", async () => {
    const [id, other] = [await newFamily(), await newFamily()];
    const codes = ["OSRA1", "SAMI20", "THIRD3", "FOURTH"];
    const answers = await Promise.all(codes.map((code) => saveCreatorCode(prisma, id, code)));
    expect(answers.filter(Boolean)).toHaveLength(1);
    const first = await saved(id);
    expect(first).toEqual({ creatorCode: codes[answers.indexOf(true)], creatorCodeAt: expect.any(Date) });
    expect(await saveCreatorCode(prisma, id, "LATER")).toBe(false);
    expect(await saved(id)).toEqual(first);
    expect(await saved(other)).toEqual({ creatorCode: null, creatorCodeAt: null });
  });

  // Mutant: drop the check from the migration.
  it("the database itself takes nothing but a short code with its date", async () => {
    const creatorCodeAt = new Date();
    for (const wrong of [{ creatorCode: "Fatima, 7", creatorCodeAt }, { creatorCode: "AB", creatorCodeAt }, { creatorCode: "OSRA1" }, { creatorCodeAt }]) {
      await expect(newFamily(wrong), JSON.stringify(wrong)).rejects.toThrow("Family_creator_code_check");
    }
    expect((await saved(await newFamily({ creatorCode: "OSRA1", creatorCodeAt }))).creatorCode).toBe("OSRA1");
  });
});
