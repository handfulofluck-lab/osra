import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import argon2 from "argon2";
import { authRoutes } from "../src/routes/auth.js";
import { encryptSecret } from "../src/lib/secretVault.js";
import { totpAtCounter } from "../src/lib/totp.js";
import { hashRecoveryCode, normaliseRecoveryCode } from "../src/lib/mfaRecovery.js";
import { setEmailSender, type EmailMessage, type EmailSender } from "../src/lib/email/index.js";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * #716: change the password while signed in. The route must ask for the current password (and the second
 * factor when MFA is on), end every other session, hand this device a fresh token pair, and email the parent.
 */

const PASSWORD = "CorrectHorseBatteryStaple!";
const NEW_PASSWORD = "AnotherLongPassphrase#2026";
const EMAIL = "change@example.com";
const SECRET = "JBSWY3DPEHPK3PXP";
const RECOVERY = "ABCD-EFGH-JKMN-PQRS";

class CaptureSender implements EmailSender {
  readonly name = "capture";
  sent: EmailMessage[] = [];
  fail = false;
  async send(message: EmailMessage) {
    if (this.fail) return { ok: false as const, reason: "provider_unavailable" };
    this.sent.push(message);
    return { ok: true as const };
  }
}

interface ParentRow {
  id: string; familyId: string; email: string; passwordHash: string; displayName: string; role: string;
  mfaEnabled: boolean; mfaSecret: string | null; sessionVersion: number; emailVerifiedAt: Date | null;
}
interface CodeRow { id: string; parentId: string; codeHash: string; createdAt: Date; usedAt: Date | null }

let parents: ParentRow[];
let codeRows: CodeRow[];
let store: Map<string, string>;
let capture: CaptureSender;
/** Every `Parent` write, with the transaction it ran in (null = outside any transaction). */
let writes: { fields: string[]; tx: number | null }[];
let currentTx: number | null;

async function setup(opts: { mfa?: boolean; smsOnly?: boolean; noCodes?: boolean } = {}) {
  const app = await buildApp(authRoutes, "/v1/auth");
  store = new Map();
  capture = new CaptureSender();
  setEmailSender(capture);
  parents = [{
    id: "parent-1", familyId: "fam-1", email: EMAIL, passwordHash: await argon2.hash(PASSWORD),
    displayName: "Change Parent", role: "owner",
    mfaEnabled: opts.mfa ?? false, mfaSecret: opts.mfa && !opts.smsOnly ? encryptSecret(SECRET) : null,
    sessionVersion: 0, emailVerifiedAt: new Date(),
  }];
  writes = [];
  currentTx = null;
  let txCount = 0;
  prismaMock.$transaction.mockImplementation(async (arg: unknown) => {
    if (typeof arg !== "function") return Promise.all(arg as Promise<unknown>[]);
    const outer = currentTx;
    currentTx = ++txCount;
    try { return await (arg as (tx: unknown) => unknown)(prismaMock); } finally { currentTx = outer; }
  });
  codeRows = opts.mfa && !opts.noCodes
    ? [{ id: "code-1", parentId: "parent-1", codeHash: hashRecoveryCode(normaliseRecoveryCode(RECOVERY)), createdAt: new Date(), usedAt: null }]
    : [];

  prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { id?: string; email?: string } }) => {
    const p = where.email ? parents.find((x) => x.email === where.email) : parents.find((x) => x.id === where.id);
    return p ? { ...p } : null;
  });
  prismaMock.parent.update.mockImplementation(async ({ where, data }: { where: { id: string }; data: Record<string, unknown> }) => {
    const p = parents.find((x) => x.id === where.id)!;
    writes.push({ fields: Object.keys(data), tx: currentTx });
    for (const [k, v] of Object.entries(data)) {
      if (k === "sessionVersion" && typeof v === "object" && v !== null && "increment" in v) {
        p.sessionVersion += (v as { increment: number }).increment;
        continue;
      }
      // The revocation writes `sessionVersion: { increment: 1 }`; keep only plain fields on the row.
      if (v === null || typeof v !== "object" || v instanceof Date) (p as unknown as Record<string, unknown>)[k] = v;
    }
    return { ...p };
  });
  prismaMock.parentMfaRecoveryCode.findFirst.mockImplementation(async ({ where }: { where: { parentId: string; codeHash: string; usedAt?: null } }) =>
    codeRows.find((r) => r.parentId === where.parentId && r.codeHash === where.codeHash && (where.usedAt !== null || r.usedAt === null)) ?? null,
  );
  prismaMock.parentMfaRecoveryCode.updateMany.mockImplementation(async ({ where, data }: { where: { id: string; usedAt: null }; data: { usedAt: Date } }) => {
    let count = 0;
    for (const row of codeRows) {
      if (row.id !== where.id || (where.usedAt === null && row.usedAt !== null)) continue;
      row.usedAt = data.usedAt;
      count += 1;
    }
    return { count };
  });

  const { getRedis } = await import("../src/redis.js");
  const redis = getRedis() as unknown as Record<string, ReturnType<typeof vi.fn>>;
  redis.get!.mockImplementation(async (k: string) => store.get(k) ?? null);
  redis.set!.mockImplementation(async (k: string, v: string) => { store.set(k, String(v)); return "OK"; });
  redis.del!.mockImplementation(async (...ks: string[]) => ks.reduce((n, k) => n + (store.delete(k) ? 1 : 0), 0));
  redis.incrby!.mockImplementation(async (k: string, n: number) => {
    const next = Number(store.get(k) ?? 0) + n;
    store.set(k, String(next));
    return next;
  });
  redis.smembers!.mockImplementation(async () => []);
  redis.sadd!.mockImplementation(async () => 1);
  redis.srem!.mockImplementation(async () => 1);
  return app;
}

const counter = () => Math.floor(Date.now() / 1000 / 30);
const change = (app: Awaited<ReturnType<typeof setup>>, body: Record<string, unknown>) =>
  app.inject({ method: "POST", url: "/v1/auth/password", headers: authHeader(app), payload: body });
const svKey = "auth:session-version:parent-1";

describe("POST /v1/auth/password (#716)", () => {
  beforeEach(() => resetPrismaMock());
  afterEach(() => setEmailSender(null));

  it("changes the password, ends other sessions, returns a fresh token pair and emails the parent", async () => {
    const app = await setup();
    const svBefore = Number(store.get(svKey) ?? "0");
    const res = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.ok).toBe(true);
    expect(typeof body.token).toBe("string");
    expect(typeof body.refreshToken).toBe("string");
    expect(await argon2.verify(parents[0].passwordHash, NEW_PASSWORD)).toBe(true);
    expect(await argon2.verify(parents[0].passwordHash, PASSWORD)).toBe(false);
    // Every earlier session is now stale; the new token carries the bumped version.
    const sv = Number(store.get(svKey));
    expect(sv).toBe(svBefore + 1);
    const claims = app.jwt.verify(body.token) as { sub: string; sv: number; role: string };
    expect(claims.sub).toBe("parent-1");
    expect(claims.role).toBe("parent");
    expect(claims.sv).toBe(sv);
    expect(capture.sent).toHaveLength(1);
    expect(capture.sent[0].to).toBe(EMAIL);
    // The email carries no link: a phished copy cannot lead anywhere.
    expect(capture.sent[0].html).not.toMatch(/href=/i);
    await app.close();
  });

  it("refuses a wrong current password and changes nothing", async () => {
    const app = await setup();
    const hash = parents[0].passwordHash;
    const res = await change(app, { currentPassword: "not-the-password", newPassword: NEW_PASSWORD });
    expect(res.statusCode).toBe(401);
    expect(res.json().error).toBe("invalid_credentials");
    expect(parents[0].passwordHash).toBe(hash);
    expect(store.get(svKey)).toBeUndefined();
    expect(capture.sent).toHaveLength(0);
    await app.close();
  });

  it("refuses a new password shorter than 12 characters", async () => {
    const app = await setup();
    const res = await change(app, { currentPassword: PASSWORD, newPassword: "short1!" });
    expect(res.statusCode).toBe(400);
    expect(await argon2.verify(parents[0].passwordHash, PASSWORD)).toBe(true);
    await app.close();
  });

  it("refuses a new password equal to the current one", async () => {
    const app = await setup();
    const res = await change(app, { currentPassword: PASSWORD, newPassword: PASSWORD });
    expect(res.statusCode).toBe(400);
    expect(res.json().error).toBe("password_unchanged");
    await app.close();
  });

  it("the session that asked is revoked too: only the returned token works afterwards", async () => {
    const app = await setup();
    const old = authHeader(app);
    const res = await app.inject({ method: "POST", url: "/v1/auth/password", headers: old, payload: { currentPassword: PASSWORD, newPassword: NEW_PASSWORD } });
    expect(res.statusCode).toBe(200);
    const stale = await app.inject({ method: "POST", url: "/v1/auth/password", headers: old, payload: { currentPassword: NEW_PASSWORD, newPassword: "YetAnotherPassphrase!99" } });
    expect(stale.statusCode).toBe(401);
    expect(stale.json().error).toBe("session_revoked");
    await app.close();
  });

  it("needs a session", async () => {
    const app = await setup();
    const res = await app.inject({ method: "POST", url: "/v1/auth/password", payload: { currentPassword: PASSWORD, newPassword: NEW_PASSWORD } });
    expect(res.statusCode).toBe(401);
    await app.close();
  });

  it("with MFA on, refuses without a code or with a wrong code", async () => {
    const app = await setup({ mfa: true });
    const none = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD });
    expect(none.statusCode).toBe(401);
    expect(none.json().error).toBe("mfa_required");
    const wrong = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD, code: "000000" === totpAtCounter(SECRET, counter()) ? "111111" : "000000" });
    expect(wrong.statusCode).toBe(401);
    expect(await argon2.verify(parents[0].passwordHash, PASSWORD)).toBe(true);
    await app.close();
  });

  it("with MFA on, accepts a current authenticator code", async () => {
    const app = await setup({ mfa: true });
    const res = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD, code: totpAtCounter(SECRET, counter()) });
    expect(res.statusCode).toBe(200);
    expect(await argon2.verify(parents[0].passwordHash, NEW_PASSWORD)).toBe(true);
    await app.close();
  });

  // Mutant: test the raw input against /^\d{6}$/ (no normalisation) and this code falls to the recovery-code
  // branch and is refused.
  it("with MFA on, accepts an authenticator code typed in Arabic-Indic digits", async () => {
    const app = await setup({ mfa: true });
    const arabic = [...totpAtCounter(SECRET, counter())].map((d) => String.fromCharCode(0x660 + Number(d))).join("");
    const res = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD, code: arabic });
    expect(res.statusCode).toBe(200);
    expect(await argon2.verify(parents[0].passwordHash, NEW_PASSWORD)).toBe(true);
    await app.close();
  });

  it("with MFA on, accepts an unused recovery code once and spends it", async () => {
    const app = await setup({ mfa: true });
    const first = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD, code: RECOVERY.toLowerCase() });
    expect(first.statusCode).toBe(200);
    expect(codeRows[0].usedAt).toBeInstanceOf(Date);
    // The old session ended with the change; the replay comes from the fresh token the change handed back.
    const again = await app.inject({
      method: "POST", url: "/v1/auth/password", headers: { authorization: `Bearer ${first.json().token}` },
      payload: { currentPassword: NEW_PASSWORD, newPassword: "YetAnotherPassphrase!99", code: RECOVERY },
    });
    expect(again.statusCode).toBe(401);
    expect(again.json().error).toBe("mfa_required");
    expect(await argon2.verify(parents[0].passwordHash, NEW_PASSWORD)).toBe(true);
    await app.close();
  });

  // ADR-0052 parents whose second step is a text message have no authenticator bound. No text is sent for a
  // password change, so the second factor here is a recovery code and nothing else.
  it("second step by text message only: a six-digit code is refused with its own reason, and nothing changes", async () => {
    const app = await setup({ mfa: true, smsOnly: true });
    for (const code of [undefined, "123456", totpAtCounter(SECRET, counter())]) {
      const res = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD, ...(code ? { code } : {}) });
      expect(res.statusCode).toBe(401);
      expect(res.json().error).toBe("mfa_recovery_code_required");
    }
    expect(await argon2.verify(parents[0].passwordHash, PASSWORD)).toBe(true);
    expect(store.get(svKey)).toBeUndefined();
    expect(capture.sent).toHaveLength(0);
    await app.close();
  });

  it("second step by text message only: an unused recovery code changes the password and is spent", async () => {
    const app = await setup({ mfa: true, smsOnly: true });
    const res = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD, code: RECOVERY });
    expect(res.statusCode).toBe(200);
    expect(codeRows[0].usedAt).toBeInstanceOf(Date);
    expect(await argon2.verify(parents[0].passwordHash, NEW_PASSWORD)).toBe(true);
    await app.close();
  });

  it("second step by text message only, no recovery codes left: refused with the recovery-code reason", async () => {
    const app = await setup({ mfa: true, smsOnly: true, noCodes: true });
    const res = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD, code: RECOVERY });
    expect(res.statusCode).toBe(401);
    expect(res.json().error).toBe("mfa_recovery_code_required");
    expect(await argon2.verify(parents[0].passwordHash, PASSWORD)).toBe(true);
    await app.close();
  });

  it("the second-step reason is only given after the current password is right", async () => {
    const app = await setup({ mfa: true, smsOnly: true });
    const res = await change(app, { currentPassword: "not-the-password", newPassword: NEW_PASSWORD });
    expect(res.statusCode).toBe(401);
    expect(res.json().error).toBe("invalid_credentials");
    await app.close();
  });

  it("a mail outage does not turn a finished change into an error", async () => {
    const app = await setup();
    capture.fail = true;
    const res = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD });
    expect(res.statusCode).toBe(200);
    expect(await argon2.verify(parents[0].passwordHash, NEW_PASSWORD)).toBe(true);
    await app.close();
  });
});

/**
 * osra-security#151 (the session fence point from private review): a credential change and the sessions-version
 * bump must be one fact, and a sign-in may only issue a session against the account state it actually checked.
 */
describe("password change and sign-in share one session fence", () => {
  beforeEach(() => resetPrismaMock());
  afterEach(() => setEmailSender(null));

  const login = (app: Awaited<ReturnType<typeof setup>>, password: string) =>
    app.inject({ method: "POST", url: "/v1/auth/login", payload: { email: EMAIL, password } });

  // Mutant: write the hash outside `revokeAllRefreshTokens(..., inTransaction)` (the old two-step order) and the
  // hash write lands in no transaction, or in a different one from the bump.
  it("the new hash and the sessions-version bump commit in the same transaction", async () => {
    const app = await setup();
    const res = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD });
    expect(res.statusCode).toBe(200);
    const hashWrite = writes.find((w) => w.fields.includes("passwordHash"));
    const bump = writes.find((w) => w.fields.includes("sessionVersion"));
    expect(hashWrite?.tx).not.toBeNull();
    expect(hashWrite?.tx).toBe(bump?.tx);
    expect(parents[0].sessionVersion).toBe(1);
    await app.close();
  });

  // Mutant: change `if (claimed.count !== 1) throw codeSpent` to a plain return, or move the claim out of the
  // transaction: a spent code then leaves the password changed or the version bumped.
  it("a recovery code spent in a race rolls the whole change back: old password, version unchanged", async () => {
    const app = await setup({ mfa: true });
    // Another request claims the same code between this request's lookup and its claim.
    prismaMock.parentMfaRecoveryCode.updateMany.mockResolvedValueOnce({ count: 0 });
    const res = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD, code: RECOVERY });
    expect(res.statusCode).toBe(401);
    expect(await argon2.verify(parents[0].passwordHash, PASSWORD)).toBe(true);
    // The mock has no rollback, so the order is the proof: the throw comes before the hash write and the bump.
    expect(writes.filter((w) => w.fields.includes("passwordHash") || w.fields.includes("sessionVersion"))).toEqual([]);
    await app.close();
  });

  it("the change also ends every open text-message sign-in", async () => {
    const app = await setup();
    await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD });
    expect(prismaMock.phoneVerificationChallenge.updateMany).toHaveBeenCalledWith({
      where: { parentId: "parent-1", purpose: "login", usedAt: null, invalidatedAt: null },
      data: { invalidatedAt: expect.any(Date) },
    });
    await app.close();
  });

  it("control: a sign-in with no change in between gets a session", async () => {
    const app = await setup();
    const res = await login(app, PASSWORD);
    expect(res.statusCode).toBe(200);
    expect(res.json().token).toEqual(expect.any(String));
    await app.close();
  });

  // Mutant: mint with `signParentToken` + `issueRefreshToken` directly (no re-read of the version) and this
  // answers 200 with a token stamped with the version the change just committed, which nothing revokes.
  it("a sign-in that checked the old password just before a change commits gets no session", async () => {
    const app = await setup();
    const oldSnapshot = { ...parents[0] };
    let raced = false;
    prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { id?: string; email?: string } }) => {
      if (where.email) {
        // The sign-in has read (and will check against) the old row; the change commits right after.
        if (!raced) {
          raced = true;
          parents[0].passwordHash = await argon2.hash(NEW_PASSWORD);
          parents[0].sessionVersion += 1;
          store.set(svKey, String(parents[0].sessionVersion));
        }
        return { ...oldSnapshot };
      }
      const p = parents.find((x) => x.id === where.id);
      return p ? { ...p } : null;
    });
    const res = await login(app, PASSWORD);
    expect(res.statusCode).toBe(401);
    expect(res.json()).toEqual({ error: "invalid_credentials" });
    expect(res.body).not.toContain("refreshToken");
    await app.close();
  });

  // Codex 7648110141: the write itself requires the version that was checked. Mutant: drop the locked-version
  // comparison inside the change transaction and this answers 200 with the new password written.
  it("a change whose checked account state moved before the write is refused and writes nothing", async () => {
    const app = await setup();
    let reads = 0;
    prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { id?: string; email?: string } }) => {
      const p = parents.find((x) => x.id === where.id)!;
      const copy = { ...p };
      if (++reads === 1) p.sessionVersion += 1; // another change commits right after this request's check read
      return copy;
    });
    const res = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD });
    expect(res.statusCode).toBe(401);
    expect(res.json()).toEqual({ error: "invalid_credentials" });
    expect(await argon2.verify(parents[0].passwordHash, PASSWORD)).toBe(true);
    expect(writes.filter((w) => w.fields.includes("passwordHash") || w.fields.includes("sessionVersion"))).toEqual([]);
    await app.close();
  });

  it("the caller's replacement session carries the version the change committed and stays valid", async () => {
    const app = await setup();
    const res = await change(app, { currentPassword: PASSWORD, newPassword: NEW_PASSWORD });
    expect(res.statusCode).toBe(200);
    const claims = app.jwt.decode<{ sv: number }>(res.json().token)!;
    expect(claims.sv).toBe(parents[0].sessionVersion);
    const me = await app.inject({ method: "POST", url: "/v1/auth/logout-all", headers: { authorization: `Bearer ${res.json().token}` } });
    expect(me.statusCode).toBe(200);
    await app.close();
  });
});
