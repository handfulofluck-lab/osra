import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  FAMILY_SCOPED_DELETES,
  PARENT_SCOPED_DELETES,
} from "../src/lib/accountDeletion.js";
import { MOCKED_MODELS } from "./helpers.js";

type TokenRow = {
  id: string;
  parentId: string;
  tokenHash: string;
  expiresAt: Date;
  usedAt: Date | null;
  createdAt: Date;
};

type ParentRow = {
  id: string;
  emailVerifiedAt: Date | null;
  emailVerificationRequiredAt: Date | null;
};

type TokenWhere = {
  parentId?: string;
  tokenHash?: string;
  usedAt?: null;
  expiresAt?: { gt: Date };
  createdAt?: { gte: Date };
};

const copyToken = (row: TokenRow): TokenRow => ({ ...row });

/** A transactional in-memory client; $queryRaw FOR UPDATE provides the same per-parent serialization. */
class FakeVerificationClient {
  readonly tokens: TokenRow[] = [];
  readonly parents = new Map<string, ParentRow>();
  readonly queries: string[] = [];
  private readonly locks = new Map<string, Promise<void>>();
  private nextId = 1;

  constructor(parentIds: string[] = ["parent-1"]) {
    for (const id of parentIds) {
      this.parents.set(id, { id, emailVerifiedAt: null, emailVerificationRequiredAt: null });
    }
  }

  readonly emailVerificationToken = {
    findMany: async ({ where }: { where: TokenWhere }) => {
      await Promise.resolve();
      return this.tokens
        .filter((row) => row.parentId === where.parentId)
        .filter((row) => !where.createdAt || row.createdAt >= where.createdAt.gte)
        .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime())
        .map(copyToken);
    },
    findUnique: async ({ where }: { where: { tokenHash: string } }) => {
      await Promise.resolve();
      const row = this.tokens.find((candidate) => candidate.tokenHash === where.tokenHash);
      return row ? copyToken(row) : null;
    },
    updateMany: async ({ where, data }: { where: TokenWhere; data: { usedAt: Date } }) => {
      // Deliberately synchronous check-and-write: this is the fake's atomic database update.
      const matching = this.tokens.filter((row) =>
        (!where.parentId || row.parentId === where.parentId)
        && (!where.tokenHash || row.tokenHash === where.tokenHash)
        && (where.usedAt !== null || row.usedAt === null)
        && (!where.expiresAt || row.expiresAt > where.expiresAt.gt));
      for (const row of matching) row.usedAt = data.usedAt;
      await Promise.resolve();
      return { count: matching.length };
    },
    create: async ({ data }: { data: Omit<TokenRow, "id" | "usedAt"> }) => {
      await Promise.resolve();
      const row: TokenRow = { id: `verification-${this.nextId++}`, usedAt: null, ...data };
      this.tokens.push(row);
      return copyToken(row);
    },
    deleteMany: async ({ where }: { where: TokenWhere }) => {
      await Promise.resolve();
      const matching = this.tokens.filter((row) =>
        row.parentId === where.parentId && (where.usedAt !== null || row.usedAt === null));
      for (const row of matching) this.tokens.splice(this.tokens.indexOf(row), 1);
      return { count: matching.length };
    },
  };

  readonly parent = {
    update: async ({ where, data }: { where: { id: string }; data: Partial<ParentRow> }) => {
      await Promise.resolve();
      const row = this.parents.get(where.id);
      if (!row) throw new Error("parent_not_found");
      Object.assign(row, data);
      return { ...row };
    },
  };

  async $transaction<T>(run: (tx: unknown) => Promise<T>): Promise<T> {
    let release: (() => void) | undefined;
    let tail: Promise<void> | undefined;
    let lockedParent: string | undefined;
    const tx = {
      emailVerificationToken: this.emailVerificationToken,
      parent: this.parent,
      $queryRaw: async (strings: TemplateStringsArray, ...values: unknown[]) => {
        const sql = strings.join("?");
        this.queries.push(sql);
        const parentId = String(values[0]);
        if (sql.includes("FOR UPDATE")) {
          const previous = this.locks.get(parentId) ?? Promise.resolve();
          let unlock!: () => void;
          const current = new Promise<void>((resolve) => { unlock = resolve; });
          tail = previous.then(() => current);
          this.locks.set(parentId, tail);
          await previous;
          release = unlock;
          lockedParent = parentId;
        }
        await Promise.resolve();
        return this.parents.has(parentId) ? [{ id: parentId }] : [];
      },
    };
    try {
      return await run(tx);
    } finally {
      release?.();
      if (lockedParent && this.locks.get(lockedParent) === tail) this.locks.delete(lockedParent);
    }
  }
}

async function loadLibrary() {
  return import("../src/lib/emailVerification.js");
}

const NOW = new Date("2026-11-29T12:00:00.000Z");
const asClient = (fake: FakeVerificationClient) => fake as never;

async function until(condition: () => boolean): Promise<boolean> {
  for (let attempt = 0; attempt < 100 && !condition(); attempt += 1) await Promise.resolve();
  return condition();
}

beforeEach(() => {
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime(NOW);
});

afterEach(() => {
  vi.useRealTimers();
});

describe("email verification schema and migration", () => {
  const schemaPath = fileURLToPath(new URL("../prisma/schema.prisma", import.meta.url));
  const migrationPath = fileURLToPath(new URL("../prisma/migrations/0051_email_verification/migration.sql", import.meta.url));

  it("S1 adds nullable parent proof/enforcement markers and a digest-only cascaded token model", () => {
    // Mutant: omit either Parent marker, use a raw token column, or remove the cascade/index.
    const schema = readFileSync(schemaPath, "utf8");
    const parent = schema.match(/model Parent \{([\s\S]*?)^\}/m)?.[1] ?? "";
    expect(parent).toMatch(/emailVerifiedAt\s+DateTime\?/);
    expect(parent).toMatch(/emailVerificationRequiredAt\s+DateTime\?/);
    expect(parent).toMatch(/emailVerificationTokens\s+EmailVerificationToken\[\]/);

    const model = schema.match(/model EmailVerificationToken \{([\s\S]*?)^\}/m)?.[1] ?? "";
    for (const field of [
      /id\s+String\s+@id\s+@default\(uuid\(\)\)/,
      /parentId\s+String/,
      /tokenHash\s+String\s+@unique/,
      /expiresAt\s+DateTime/,
      /usedAt\s+DateTime\?/,
      /createdAt\s+DateTime\s+@default\(now\(\)\)/,
      /parent\s+Parent\s+@relation\(fields: \[parentId\], references: \[id\], onDelete: Cascade\)/,
      /@@index\(\[parentId, createdAt\]\)/,
    ]) expect(model).toMatch(field);
    expect(model).not.toMatch(/^\s*(rawToken|token)\s+/m);
  });

  it("S2 migration 0051 is additive and creates the same columns, unique digest, index and cascade", () => {
    // Mutant: omit the migration or its unique/foreign-key constraints while changing only schema.prisma.
    const exists = existsSync(migrationPath);
    expect(exists).toBe(true);
    if (!exists) return;
    const migration = readFileSync(migrationPath, "utf8");
    expect(migration).toContain('ALTER TABLE "Parent"');
    expect(migration).toContain('"emailVerifiedAt" TIMESTAMP(3)');
    expect(migration).toContain('"emailVerificationRequiredAt" TIMESTAMP(3)');
    expect(migration).toContain('CREATE TABLE "EmailVerificationToken"');
    expect(migration).toContain('CREATE UNIQUE INDEX "EmailVerificationToken_tokenHash_key"');
    expect(migration).toContain('CREATE INDEX "EmailVerificationToken_parentId_createdAt_idx"');
    expect(migration).toMatch(/FOREIGN KEY \("parentId"\) REFERENCES "Parent"\("id"\) ON DELETE CASCADE/);
    expect(migration).not.toMatch(/DROP\s+(TABLE|COLUMN)/i);
  });
});

describe("email verification token library", () => {
  it("L1 stores only a SHA-256 digest of a 32-byte token and expires it exactly 24 hours later", async () => {
    // Mutant: store rawToken/token instead of tokenHash, use fewer random bytes, or shorten the TTL.
    const { issueEmailVerificationLink } = await loadLibrary();
    const fake = new FakeVerificationClient();
    const issued = await issueEmailVerificationLink("parent-1", asClient(fake));

    expect(issued.rawToken).toMatch(/^[a-f0-9]{64}$/);
    expect(issued.expiresAt.toISOString()).toBe("2026-11-30T12:00:00.000Z");
    expect(fake.tokens).toHaveLength(1);
    expect(fake.tokens[0]).toMatchObject({
      parentId: "parent-1",
      tokenHash: createHash("sha256").update(issued.rawToken).digest("hex"),
      expiresAt: issued.expiresAt,
      usedAt: null,
      createdAt: NOW,
    });
    expect(JSON.stringify(fake.tokens)).not.toContain(issued.rawToken);
  });

  it("L2 a replacement retires the outstanding link and only the replacement verifies", async () => {
    // Mutant: remove the superseding updateMany, leaving both links spendable.
    const lib = await loadLibrary();
    const fake = new FakeVerificationClient();
    const first = await lib.issueEmailVerificationLink("parent-1", asClient(fake));
    vi.setSystemTime(new Date(NOW.getTime() + lib.EMAIL_VERIFICATION_RESEND_COOLDOWN_MS));
    const second = await lib.issueEmailVerificationLink("parent-1", asClient(fake));

    expect(second.rawToken).not.toBe(first.rawToken);
    expect(await lib.consumeEmailVerificationToken(first.rawToken, asClient(fake))).toBe("invalid");
    expect(await lib.consumeEmailVerificationToken(second.rawToken, asClient(fake))).toBe("verified");
    expect(fake.parents.get("parent-1")?.emailVerifiedAt).toEqual(new Date(NOW.getTime() + lib.EMAIL_VERIFICATION_RESEND_COOLDOWN_MS));
    expect(fake.tokens.filter((row) => row.usedAt === null)).toHaveLength(0);
  });

  it("L3 malformed, unknown, expired and replayed tokens all return the same invalid result", async () => {
    // Mutant: return a distinct expired/replayed result or query a malformed token instead of refusing it.
    const lib = await loadLibrary();
    const fake = new FakeVerificationClient();
    const expired = await lib.issueEmailVerificationLink("parent-1", asClient(fake));
    vi.setSystemTime(new Date(NOW.getTime() + 24 * 60 * 60 * 1000 + 1));
    expect(await lib.consumeEmailVerificationToken(expired.rawToken, asClient(fake))).toBe("invalid");

    const fresh = new FakeVerificationClient();
    const live = await lib.issueEmailVerificationLink("parent-1", asClient(fresh));
    const malformed = ["", "not-a-token", "A".repeat(64), "0".repeat(63), "0".repeat(65)];
    for (const token of malformed) {
      expect(await lib.consumeEmailVerificationToken(token, asClient(fresh))).toBe("invalid");
    }
    expect(await lib.consumeEmailVerificationToken("0".repeat(64), asClient(fresh))).toBe("invalid");
    expect(await lib.consumeEmailVerificationToken(live.rawToken, asClient(fresh))).toBe("verified");
    expect(await lib.consumeEmailVerificationToken(live.rawToken, asClient(fresh))).toBe("invalid");
  });

  it("L4 two concurrent confirmations have exactly one winner and one parent verification", async () => {
    // Mutant: replace conditional updateMany with an unconditional update, allowing two verified results.
    const lib = await loadLibrary();
    const fake = new FakeVerificationClient();
    const issued = await lib.issueEmailVerificationLink("parent-1", asClient(fake));
    const results = await Promise.all([
      lib.consumeEmailVerificationToken(issued.rawToken, asClient(fake)),
      lib.consumeEmailVerificationToken(issued.rawToken, asClient(fake)),
    ]);

    expect(results.sort()).toEqual(["invalid", "verified"]);
    expect(fake.tokens[0].usedAt).toEqual(NOW);
    expect(fake.parents.get("parent-1")?.emailVerifiedAt).toEqual(NOW);
  });

  it("L5 resend enforces its cooldown and rolling 24-hour cap without retiring the current link on refusal", async () => {
    // Mutant: omit either bound, or supersede the live row before rejecting a limited resend.
    const lib = await loadLibrary();
    const fake = new FakeVerificationClient();
    await lib.issueEmailVerificationLink("parent-1", asClient(fake));
    await expect(lib.issueEmailVerificationLink("parent-1", asClient(fake))).rejects.toMatchObject({
      code: "email_verification_cooldown",
    });

    let latest = "";
    for (let count = 1; count < lib.EMAIL_VERIFICATION_DAILY_CAP; count += 1) {
      vi.setSystemTime(new Date(NOW.getTime() + count * lib.EMAIL_VERIFICATION_RESEND_COOLDOWN_MS));
      latest = (await lib.issueEmailVerificationLink("parent-1", asClient(fake))).rawToken;
    }
    vi.setSystemTime(new Date(NOW.getTime() + lib.EMAIL_VERIFICATION_DAILY_CAP * lib.EMAIL_VERIFICATION_RESEND_COOLDOWN_MS));
    await expect(lib.issueEmailVerificationLink("parent-1", asClient(fake))).rejects.toMatchObject({
      code: "email_verification_daily_cap",
    });
    expect(fake.tokens).toHaveLength(lib.EMAIL_VERIFICATION_DAILY_CAP);
    expect(await lib.consumeEmailVerificationToken(latest, asClient(fake))).toBe("verified");
  });

  it("L6 concurrent resends serialize on the parent lock and leave one live link", async () => {
    // Mutant: remove SELECT ... FOR UPDATE; both transactions pass the cooldown check and create a link.
    const lib = await loadLibrary();
    const fake = new FakeVerificationClient();
    await lib.issueEmailVerificationLink("parent-1", asClient(fake));
    vi.setSystemTime(new Date(NOW.getTime() + lib.EMAIL_VERIFICATION_RESEND_COOLDOWN_MS));
    const results = await Promise.allSettled([
      lib.issueEmailVerificationLink("parent-1", asClient(fake)),
      lib.issueEmailVerificationLink("parent-1", asClient(fake)),
    ]);

    expect(results.filter((result) => result.status === "fulfilled")).toHaveLength(1);
    const refused = results.find((result) => result.status === "rejected") as PromiseRejectedResult;
    expect(refused.reason).toMatchObject({ code: "email_verification_cooldown" });
    expect(fake.tokens.filter((row) => row.usedAt === null)).toHaveLength(1);
    expect(fake.queries.some((sql) => sql.includes('FROM "Parent"') && sql.includes("FOR UPDATE"))).toBe(true);
  });

  it("L7 address-change reset clears proof, requires verification and retires only that parent's links", async () => {
    // Mutant: omit either parent field, fail to retire tokens, or use an unscoped token update.
    const lib = await loadLibrary();
    const fake = new FakeVerificationClient(["parent-1", "parent-2"]);
    const changed = await lib.issueEmailVerificationLink("parent-1", asClient(fake));
    const other = await lib.issueEmailVerificationLink("parent-2", asClient(fake));
    fake.parents.get("parent-1")!.emailVerifiedAt = NOW;

    await lib.resetEmailVerificationForAddressChange("parent-1", asClient(fake));
    expect(fake.parents.get("parent-1")).toMatchObject({
      emailVerifiedAt: null,
      emailVerificationRequiredAt: NOW,
    });
    expect(await lib.consumeEmailVerificationToken(changed.rawToken, asClient(fake))).toBe("invalid");
    expect(await lib.consumeEmailVerificationToken(other.rawToken, asClient(fake))).toBe("verified");
  });

  it("L8 dropping an unsent link deletes only live rows and permits an immediate retry", async () => {
    // Mutant: retain the failed-send row, which both leaves a live link and trips the retry cooldown.
    const lib = await loadLibrary();
    const fake = new FakeVerificationClient();
    const unsent = await lib.issueEmailVerificationLink("parent-1", asClient(fake));
    await lib.dropEmailVerificationLink("parent-1", asClient(fake));
    expect(fake.tokens).toEqual([]);

    const retry = await lib.issueEmailVerificationLink("parent-1", asClient(fake));
    expect(await lib.consumeEmailVerificationToken(unsent.rawToken, asClient(fake))).toBe("invalid");
    expect(await lib.consumeEmailVerificationToken(retry.rawToken, asClient(fake))).toBe("verified");
  });

  it("L9 confirmation and address-change reset serialize so an old link cannot restore proof", async () => {
    // Mutant: remove lockParent from consume; it spends and verifies while reset holds the parent lock.
    const lib = await loadLibrary();
    const fake = new FakeVerificationClient();
    const issued = await lib.issueEmailVerificationLink("parent-1", asClient(fake));
    fake.parents.get("parent-1")!.emailVerifiedAt = new Date(NOW.getTime() - 1000);
    const originalUpdateMany = fake.emailVerificationToken.updateMany;
    let resetReachedTokens!: () => void;
    const tokensReached = new Promise<void>((resolve) => { resetReachedTokens = resolve; });
    let finishReset!: () => void;
    const resetGate = new Promise<void>((resolve) => { finishReset = resolve; });
    vi.spyOn(fake.emailVerificationToken, "updateMany").mockImplementation(async (args) => {
      if (args.where.parentId === "parent-1") {
        resetReachedTokens();
        await resetGate;
      }
      return originalUpdateMany(args);
    });

    const reset = lib.resetEmailVerificationForAddressChange("parent-1", asClient(fake));
    await tokensReached;
    expect(fake.parents.get("parent-1")?.emailVerifiedAt).toBeNull();
    const queriesBeforeConsume = fake.queries.length;
    const confirmation = lib.consumeEmailVerificationToken(issued.rawToken, asClient(fake));
    // Without the parent lock confirmation finishes here; with it, the lock query queues behind reset.
    await Promise.race([
      confirmation,
      until(() => fake.queries.length > queriesBeforeConsume),
    ]);
    finishReset();
    await reset;

    expect(await confirmation).toBe("invalid");
    expect(fake.parents.get("parent-1")).toMatchObject({
      emailVerifiedAt: null,
      emailVerificationRequiredAt: NOW,
    });
  });

  it("L10 failed-send cleanup and resend serialize without deleting the replacement", async () => {
    // Mutant: drop without lockParent; the paused cleanup deletes the concurrently created replacement.
    const lib = await loadLibrary();
    const fake = new FakeVerificationClient();
    await lib.issueEmailVerificationLink("parent-1", asClient(fake));
    vi.setSystemTime(new Date(NOW.getTime() + lib.EMAIL_VERIFICATION_RESEND_COOLDOWN_MS));
    const originalDeleteMany = fake.emailVerificationToken.deleteMany;
    let dropReachedDelete!: () => void;
    const deleteReached = new Promise<void>((resolve) => { dropReachedDelete = resolve; });
    let finishDrop!: () => void;
    const dropGate = new Promise<void>((resolve) => { finishDrop = resolve; });
    vi.spyOn(fake.emailVerificationToken, "deleteMany").mockImplementation(async (args) => {
      dropReachedDelete();
      await dropGate;
      return originalDeleteMany(args);
    });

    const queriesBeforeDrop = fake.queries.length;
    const drop = lib.dropEmailVerificationLink("parent-1", asClient(fake));
    await deleteReached;
    const replacement = lib.issueEmailVerificationLink("parent-1", asClient(fake));
    // Without drop's parent lock resend creates the replacement; with it, resend queues behind cleanup.
    await until(() => fake.tokens.length === 2 || fake.queries.length >= queriesBeforeDrop + 2);
    finishDrop();
    await drop;
    const issued = await replacement;

    expect(fake.tokens.filter((row) => row.usedAt === null)).toHaveLength(1);
    expect(await lib.consumeEmailVerificationToken(issued.rawToken, asClient(fake))).toBe("verified");
  });
});

describe("email verification deletion ownership", () => {
  it("D1 parent and family deletion explicitly target the token rows and the shared mock exposes the model", () => {
    // Mutant: omit emailVerificationToken from either deletion map or MOCKED_MODELS; G1/G2 also catch schema drift.
    expect(FAMILY_SCOPED_DELETES.emailVerificationToken?.({ familyId: "fam-1", parentIds: ["parent-1", "parent-2"] }))
      .toEqual({ parentId: { in: ["parent-1", "parent-2"] } });
    expect(PARENT_SCOPED_DELETES.emailVerificationToken?.({ parentId: "parent-1", familyId: "fam-1", email: "p@example.com" }))
      .toEqual({ parentId: "parent-1" });
    expect(MOCKED_MODELS).toContain("emailVerificationToken");
  });
});
