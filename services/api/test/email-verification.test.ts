import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  FAMILY_SCOPED_DELETES,
  PARENT_SCOPED_DELETES,
} from "../src/lib/accountDeletion.js";
import { meRoutes } from "../src/routes/me.js";
import {
  ConsoleEmailSender,
  setEmailSender,
  type EmailMessage,
  type EmailSender,
} from "../src/lib/email/index.js";
import { MOCKED_MODELS, authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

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
  email: string;
  emailVerifiedAt: Date | null;
  emailVerificationRequiredAt: Date | null;
};

type TokenWhere = {
  id?: string;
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
  beforeParentLock?: (parentId: string) => Promise<void>;

  constructor(parentIds: string[] = ["parent-1"]) {
    for (const id of parentIds) {
      this.parents.set(id, { id, email: `${id}@example.invalid`, emailVerifiedAt: null, emailVerificationRequiredAt: null });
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
        row.parentId === where.parentId
        && (!where.id || row.id === where.id)
        && (where.usedAt !== null || row.usedAt === null));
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
    updateMany: async ({ where, data }: { where: { id: string; emailVerifiedAt?: null }; data: Partial<ParentRow> }) => {
      await Promise.resolve();
      const row = this.parents.get(where.id);
      if (!row || (where.emailVerifiedAt === null && row.emailVerifiedAt !== null)) return { count: 0 };
      Object.assign(row, data);
      return { count: 1 };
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
          await this.beforeParentLock?.(parentId);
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
        const parent = this.parents.get(parentId);
        return parent ? [{ ...parent }] : [];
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
  setEmailSender(null);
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
    await lib.dropEmailVerificationLink("parent-1", unsent.id, asClient(fake));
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

  it("P1 mailbox recovery records proof under the parent lock and retires only that parent's links", async () => {
    // Mutant: omit the recovery proof helper, its parent lock, or its scoped retirement update.
    const lib = await loadLibrary();
    const fake = new FakeVerificationClient(["parent-1", "parent-2"]);
    await lib.issueEmailVerificationLink("parent-1", asClient(fake));
    await lib.issueEmailVerificationLink("parent-2", asClient(fake));
    fake.queries.length = 0;

    expect(lib.verifyEmailFromRecovery).toBeTypeOf("function");
    await lib.verifyEmailFromRecovery("parent-1", asClient(fake));

    expect(fake.parents.get("parent-1")?.emailVerifiedAt).toEqual(NOW);
    expect(fake.parents.get("parent-2")?.emailVerifiedAt).toBeNull();
    expect(fake.tokens.filter((row) => row.parentId === "parent-1").every((row) => row.usedAt?.getTime() === NOW.getTime())).toBe(true);
    expect(fake.tokens.filter((row) => row.parentId === "parent-2").every((row) => row.usedAt === null)).toBe(true);
    expect(fake.queries.some((sql) => sql.includes('FROM "Parent"') && sql.includes("FOR UPDATE"))).toBe(true);
  });

  it("P2 recovery keeps an already-verified parent's original proof time and still retires its links", async () => {
    // Mutant: write emailVerifiedAt unconditionally (Codex on #1337, 83904e9c).
    const lib = await loadLibrary();
    const fake = new FakeVerificationClient(["parent-1"]);
    await lib.issueEmailVerificationLink("parent-1", asClient(fake));
    const original = new Date(NOW.getTime() - 86_400_000);
    fake.parents.get("parent-1")!.emailVerifiedAt = original;

    await lib.verifyEmailFromRecovery("parent-1", asClient(fake));

    expect(fake.parents.get("parent-1")?.emailVerifiedAt).toEqual(original);
    expect(fake.tokens.every((row) => row.usedAt?.getTime() === NOW.getTime())).toBe(true);
  });

  it("L10 failed-send cleanup and resend serialize without deleting the replacement", async () => {
    // Mutant: drop without lockParent; the paused cleanup deletes the concurrently created replacement.
    const lib = await loadLibrary();
    const fake = new FakeVerificationClient();
    const unsent = await lib.issueEmailVerificationLink("parent-1", asClient(fake));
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
    const drop = lib.dropEmailVerificationLink("parent-1", unsent.id, asClient(fake));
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

class RouteCaptureSender implements EmailSender {
  readonly name = "capture";
  readonly sent: EmailMessage[] = [];
  failNext = false;

  async send(message: EmailMessage) {
    await Promise.resolve();
    if (this.failNext) {
      this.failNext = false;
      return { ok: false as const, reason: "synthetic provider refusal", retryable: true };
    }
    this.sent.push(message);
    return { ok: true as const };
  }
}

const RESEND_BODY = '{"accepted":true,"verificationRequired":true}';

function wireResendRoute(parentIds: string[] = ["parent-1", "parent-2", "parent-verified"]) {
  resetPrismaMock();
  const fake = new FakeVerificationClient(parentIds);
  const capture = new RouteCaptureSender();
  setEmailSender(capture);
  prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => {
    const row = fake.parents.get(where.id);
    return row ? { ...row, familyId: "fam-1" } : null;
  });
  prismaMock.$transaction.mockImplementation(async (fn: (tx: unknown) => Promise<unknown>) => fake.$transaction(fn));
  return { fake, capture };
}

const resend = (app: Awaited<ReturnType<typeof buildApp>>, sub = "parent-1") =>
  app.inject({
    method: "POST",
    url: "/v1/me/email-verification/resend",
    headers: authHeader(app, "fam-1", sub),
    payload: {},
  });

describe("authenticated email verification resend", () => {
  it("R1 requires a live parent session", async () => {
    // Mutant: omit requireParent; an anonymous request reaches account/token state instead of 401.
    const { fake, capture } = wireResendRoute();
    const app = await buildApp(meRoutes, "/v1/me");
    const res = await app.inject({ method: "POST", url: "/v1/me/email-verification/resend", payload: {} });
    expect(res.statusCode).toBe(401);
    expect(fake.tokens).toEqual([]);
    expect(capture.sent).toEqual([]);
    await app.close();
  });

  it("R2 sends a 24-hour opaque link for the authenticated account and stores only its digest", async () => {
    // Mutant: accept an address/account selector, return the token publicly, or persist it instead of its digest.
    const { fake, capture } = wireResendRoute();
    const app = await buildApp(meRoutes, "/v1/me");
    const res = await resend(app);
    expect(res.statusCode).toBe(202);
    expect(res.body).toBe(RESEND_BODY);
    expect(fake.tokens).toHaveLength(1);
    expect(capture.sent).toHaveLength(1);
    expect(capture.sent[0].to).toBe("parent-1@example.invalid");
    const rawToken = capture.sent[0].text.match(/verify-email\?token=([a-f0-9]{64})/)?.[1];
    expect(rawToken).toBeTruthy();
    expect(fake.tokens[0].tokenHash).toBe(createHash("sha256").update(rawToken!).digest("hex"));
    expect(fake.tokens[0].expiresAt.toISOString()).toBe("2026-11-30T12:00:00.000Z");
    expect(JSON.stringify(res.json())).not.toContain(rawToken!);
    await app.close();
  });

  it("R3 cooldown, missing, verified and another account have one response while limits stay account-scoped", async () => {
    // Mutants: expose EmailVerificationResendError, issue for a verified/missing parent, or key cooldown globally.
    const { fake, capture } = wireResendRoute();
    fake.parents.get("parent-verified")!.emailVerifiedAt = NOW;
    const app = await buildApp(meRoutes, "/v1/me");
    const first = await resend(app);
    const limited = await resend(app);
    const other = await resend(app, "parent-2");
    const missing = await resend(app, "parent-missing");
    const verified = await resend(app, "parent-verified");
    for (const response of [first, limited, other, missing, verified]) {
      expect(response.statusCode).toBe(202);
      expect(response.body).toBe(RESEND_BODY);
    }
    expect(fake.tokens.filter((row) => row.parentId === "parent-1")).toHaveLength(1);
    expect(fake.tokens.filter((row) => row.parentId === "parent-2")).toHaveLength(1);
    expect(fake.tokens.filter((row) => row.parentId === "parent-verified")).toHaveLength(0);
    expect(capture.sent.map((message) => message.to)).toEqual([
      "parent-1@example.invalid",
      "parent-2@example.invalid",
    ]);
    await app.close();
  });

  it("R4 the rolling daily cap is caught at the route and does not consume another account's allowance", async () => {
    // Mutant: return 429/an error code at the cap, or count all parents in one global daily bucket.
    const lib = await loadLibrary();
    const { fake, capture } = wireResendRoute(["parent-1", "parent-2"]);
    const app = await buildApp(meRoutes, "/v1/me");
    for (let issued = 0; issued < lib.EMAIL_VERIFICATION_DAILY_CAP; issued += 1) {
      vi.setSystemTime(new Date(NOW.getTime() + issued * lib.EMAIL_VERIFICATION_RESEND_COOLDOWN_MS));
      expect((await resend(app)).statusCode).toBe(202);
    }
    vi.setSystemTime(new Date(NOW.getTime() + lib.EMAIL_VERIFICATION_DAILY_CAP * lib.EMAIL_VERIFICATION_RESEND_COOLDOWN_MS));
    const limited = await resend(app);
    const other = await resend(app, "parent-2");
    expect(limited.body).toBe(RESEND_BODY);
    expect(other.body).toBe(RESEND_BODY);
    expect(fake.tokens.filter((row) => row.parentId === "parent-1")).toHaveLength(lib.EMAIL_VERIFICATION_DAILY_CAP);
    expect(fake.tokens.filter((row) => row.parentId === "parent-2")).toHaveLength(1);
    expect(capture.sent).toHaveLength(lib.EMAIL_VERIFICATION_DAILY_CAP + 1);
    await app.close();
  });

  it("R5 two concurrent resends have identical responses, one send and one current link", async () => {
    // Mutant: bypass the Task 1 serialized issuance helper; both requests create/send a current link.
    const lib = await loadLibrary();
    const { fake, capture } = wireResendRoute();
    const app = await buildApp(meRoutes, "/v1/me");
    await resend(app);
    vi.setSystemTime(new Date(NOW.getTime() + lib.EMAIL_VERIFICATION_RESEND_COOLDOWN_MS));
    const responses = await Promise.all([resend(app), resend(app)]);
    for (const response of responses) {
      expect(response.statusCode).toBe(202);
      expect(response.body).toBe(RESEND_BODY);
    }
    expect(fake.tokens.filter((row) => row.usedAt === null)).toHaveLength(1);
    expect(capture.sent).toHaveLength(2);
    await app.close();
  });

  it("R6 a failed resend send drops its unsent link and permits an immediate retry", async () => {
    // Mutant: keep the failed-send row; the retry hits cooldown and the unsent raw token remains live.
    const { fake, capture } = wireResendRoute();
    const app = await buildApp(meRoutes, "/v1/me");
    capture.failNext = true;
    const failed = await resend(app);
    // #2251, mutant: answer 202; the app then says that a link is on its way.
    expect(failed.statusCode).toBe(503);
    expect(failed.json()).toEqual({ error: "verification_unavailable" });
    expect(fake.tokens).toEqual([]);
    const retry = await resend(app);
    expect(retry.statusCode).toBe(202);
    expect(retry.body).toBe(RESEND_BODY);
    expect(fake.tokens).toHaveLength(1);
    expect(capture.sent).toHaveLength(1);
    await app.close();
  });

  it("R6b a link that could not be made, or a sender that throws, is not reported as sent (#2251)", async () => {
    // Mutant: answer 202 for every caught error, not only for the cooldown and the cap.
    const { fake, capture } = wireResendRoute();
    const app = await buildApp(meRoutes, "/v1/me");
    const send = vi.spyOn(capture, "send").mockRejectedValueOnce(new Error("synthetic"));
    expect((await resend(app)).statusCode).toBe(503);
    expect(fake.tokens).toEqual([]);
    send.mockRestore();
    prismaMock.$transaction.mockRejectedValueOnce(new Error("synthetic"));
    expect((await resend(app)).statusCode).toBe(503);
    expect(capture.sent).toEqual([]);
    expect((await resend(app)).statusCode).toBe(202);
    await app.close();
  });

  it("R7 confirmation winning before the issuance lock leaves no resend link or send", async () => {
    // Mutant: retain the route's pre-lock eligibility read; confirmation commits while resend is paused,
    // then the stale snapshot issues and sends a replacement for an already-verified parent.
    const lib = await loadLibrary();
    const { fake, capture } = wireResendRoute();
    const initial = await lib.issueEmailVerificationLink("parent-1", asClient(fake));
    vi.setSystemTime(new Date(NOW.getTime() + lib.EMAIL_VERIFICATION_RESEND_COOLDOWN_MS));
    const app = await buildApp(meRoutes, "/v1/me");
    let lockEntered!: () => void;
    const entered = new Promise<void>((resolve) => { lockEntered = resolve; });
    let releaseLock!: () => void;
    const gate = new Promise<void>((resolve) => { releaseLock = resolve; });
    fake.beforeParentLock = async (parentId) => {
      if (parentId !== "parent-1") return;
      fake.beforeParentLock = undefined;
      lockEntered();
      await gate;
    };

    const pending = resend(app);
    await entered;
    expect(await lib.consumeEmailVerificationToken(initial.rawToken, asClient(fake))).toBe("verified");
    releaseLock();
    const res = await pending;
    expect(res.statusCode).toBe(202);
    expect(res.body).toBe(RESEND_BODY);
    expect(fake.parents.get("parent-1")?.emailVerifiedAt).toEqual(new Date(NOW.getTime() + lib.EMAIL_VERIFICATION_RESEND_COOLDOWN_MS));
    expect(fake.tokens.filter((row) => row.usedAt === null)).toHaveLength(0);
    expect(capture.sent).toHaveLength(0);
    await app.close();
  });

  it("R8 address reset winning before the issuance lock sends only to the locked new address", async () => {
    // Mutant: use the route's pre-lock recipient; reset/address change commits during the pause and the
    // replacement link is sent to the previous address.
    const lib = await loadLibrary();
    const { fake, capture } = wireResendRoute();
    const app = await buildApp(meRoutes, "/v1/me");
    let lockEntered!: () => void;
    const entered = new Promise<void>((resolve) => { lockEntered = resolve; });
    let releaseLock!: () => void;
    const gate = new Promise<void>((resolve) => { releaseLock = resolve; });
    fake.beforeParentLock = async (parentId) => {
      if (parentId !== "parent-1") return;
      fake.beforeParentLock = undefined;
      lockEntered();
      await gate;
    };

    const pending = resend(app);
    await entered;
    fake.parents.get("parent-1")!.email = "new-address@example.invalid";
    await lib.resetEmailVerificationForAddressChange("parent-1", asClient(fake));
    releaseLock();
    const res = await pending;
    expect(res.statusCode).toBe(202);
    expect(res.body).toBe(RESEND_BODY);
    expect(capture.sent.map((message) => message.to)).toEqual(["new-address@example.invalid"]);
    expect(fake.tokens.filter((row) => row.usedAt === null)).toHaveLength(1);
    await app.close();
  });

  it("R9 deferred first-send failure cannot delete a successfully delivered replacement", async () => {
    // Mutant: parent-wide failed-send cleanup deletes the replacement issued while the first provider call
    // was pending; exact issued-id cleanup leaves that replacement live and verifiable.
    const lib = await loadLibrary();
    const { fake, capture } = wireResendRoute();
    const app = await buildApp(meRoutes, "/v1/me");
    let firstSendStarted!: () => void;
    const started = new Promise<void>((resolve) => { firstSendStarted = resolve; });
    let finishFirstSend!: () => void;
    const firstGate = new Promise<void>((resolve) => { finishFirstSend = resolve; });
    const send = vi.spyOn(capture, "send").mockImplementationOnce(async () => {
      firstSendStarted();
      await firstGate;
      return { ok: false as const, reason: "synthetic delayed refusal", retryable: true };
    });

    const first = resend(app);
    await started;
    vi.setSystemTime(new Date(NOW.getTime() + lib.EMAIL_VERIFICATION_RESEND_COOLDOWN_MS));
    const replacementResponse = await resend(app);
    expect(replacementResponse.statusCode).toBe(202);
    expect(capture.sent).toHaveLength(1);
    const replacementToken = capture.sent[0].text.match(/verify-email\?token=([a-f0-9]{64})/)?.[1];
    expect(replacementToken).toBeTruthy();
    finishFirstSend();
    expect((await first).statusCode).toBe(503);
    send.mockRestore();

    const live = fake.tokens.filter((row) => row.usedAt === null);
    expect(live).toHaveLength(1);
    expect(live[0].tokenHash).toBe(createHash("sha256").update(replacementToken!).digest("hex"));
    expect(await lib.consumeEmailVerificationToken(replacementToken!, asClient(fake))).toBe("verified");
    await app.close();
  });
});

describe("registration verification email templates and log hygiene", () => {
  it("T1 verification mail is bilingual and carries the single-use 24-hour link", async () => {
    // Mutant: omit either language, expiry/single-use guidance, or the actual capture-sender link.
    const templates = await import("../src/lib/email/templates.js");
    expect(templates.emailVerificationEmail).toBeTypeOf("function");
    if (typeof templates.emailVerificationEmail !== "function") return;
    const link = "https://app.example.invalid/verify-email?token=synthetic";
    const message = templates.emailVerificationEmail("new@example.invalid", { link });
    expect(message.text).toContain("Verify your OSRA email");
    expect(message.text).toContain("تأكيد عنوان بريدك الإلكتروني");
    expect(message.text).toContain("24 hours");
    expect(message.text).toContain("24 ساعة");
    expect(message.text).toContain(link);
    expect(message.html).toContain('dir="rtl"');
  });

  it("T2 the existing-owner notice is bilingual and contains no verification link or attacker-supplied text", async () => {
    // Mutant: send a fresh verification link to a duplicate registration instead of the security notice.
    const templates = await import("../src/lib/email/templates.js");
    expect(templates.existingOwnerNoticeEmail).toBeTypeOf("function");
    if (typeof templates.existingOwnerNoticeEmail !== "function") return;
    const message = templates.existingOwnerNoticeEmail("owner@example.invalid");
    expect(message.text).toContain("already has an OSRA account");
    expect(message.text).toContain("Someone tried to register");
    expect(message.text).toContain("محاولة تسجيل");
    expect(message.text).not.toContain("http");
    expect(message.html).toContain('dir="rtl"');
  });

  it("T3 the development console redacts every verification link and raw token", async () => {
    // Mutant: log message.text unchanged; both bilingual copies expose the live link and its raw token.
    const templates = await import("../src/lib/email/templates.js");
    expect(templates.emailVerificationEmail).toBeTypeOf("function");
    if (typeof templates.emailVerificationEmail !== "function") return;
    const rawToken = "a".repeat(64);
    const link = `https://app.example.invalid/verify-email?token=${rawToken}`;
    const message = templates.emailVerificationEmail("new@example.invalid", { link });
    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    try {
      await new ConsoleEmailSender(false).send(message);
      const output = log.mock.calls.flat().join(" ");
      expect(output).not.toContain(rawToken);
      expect(output).not.toContain(link);
      expect(output).toContain("[verification link redacted]");
    } finally {
      log.mockRestore();
    }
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
