import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import argon2 from "argon2";
import { createHash } from "node:crypto";
import { authRoutes } from "../src/routes/auth.js";
import { linkPageRoutes } from "../src/routes/linkPages.js";
import { cancelTokenSigner, sendDueResetNotices, settleResetNotices } from "../src/lib/mfaResetNotices.js";
import { setEmailSender, type EmailMessage, type EmailResult } from "../src/lib/email/index.js";
import { setPushProviders } from "../src/lib/push/notify.js";
import { FcmProvider } from "../src/lib/push/fcm.js";
import type { PushMessage, PushResult } from "../src/lib/push/types.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { encryptSecret } from "../src/lib/secretVault.js";
import { totpAtCounter } from "../src/lib/totp.js";
import { hashRecoveryCode } from "../src/lib/mfaRecovery.js";
import { MOCKED_MODELS, authHeader, buildApp, deviceHeader, evalSessionVersionScript, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * ADR-0031 — MFA reset with a family witness and a 72-hour window.
 *
 * The tests own in-memory tables for `MfaResetRequest`, `DeviceCommand` and the parent rows, so the
 * state machine, the one-time confirm link, the 5-attempt counter and the plaintext-code rule are
 * exercised against state rather than against call counts. Redis is a Map, as in `auth.test.ts`.
 *
 * Numbers are written out (72 h, 24 h, 30 min, 10 min, five attempts) instead of imported from the
 * implementation: the ADR is the authority, and a test that reads its constants from the code under
 * test can pass while both are wrong.
 */

const PASSWORD = "CorrectHorseBatteryStaple!";
const SUBJECT_EMAIL = "subject@example.com";
const CO_PARENT_EMAIL = "coparent@example.com";
const GUARDIAN_EMAIL = "guardian@example.com";
const FOREIGN_EMAIL = "foreign@example.com";
const OLD_SECRET = "JBSWY3DPEHPK3PXP";
const WINDOW_MS = 72 * 60 * 60 * 1000;
const CODE_TTL_MS = 10 * 60 * 1000;

interface ParentRow {
  id: string;
  familyId: string;
  email: string;
  passwordHash: string;
  displayName: string;
  role: string;
  permissions: string[];
  mfaEnabled: boolean;
  mfaSecret: string | null;
  emailVerifiedAt?: Date | null;
}
interface ResetRow {
  id: string;
  parentId: string;
  familyId: string;
  state: string;
  createdAt: Date;
  emailConfirmedAt: Date | null;
  witnessKind: string | null;
  witnessRef: string | null;
  witnessAt: Date | null;
  windowEndsAt: Date | null;
  failedCodeAttempts: number;
  codeHash: string | null;
  codeExpiresAt: Date | null;
  completedAt: Date | null;
  cancelledReason: string | null;
  outcomeAt: Date | null;
}
interface DeviceRow {
  id: string;
  childId: string;
  familyId: string;
  model: string;
  /** #790: null while the device is pending (an approved claim that never made an accepted request). */
  pairedAt?: Date | null;
}
interface CommandRow {
  id: string;
  deviceId: string;
  type: string;
  payload: Record<string, unknown>;
  status: string;
  requestedBy: string | null;
  createdAt: Date;
  expiresAt: Date;
  attempts: number;
  ackedAt: Date | null;
  result: unknown;
}
interface CodeRow {
  id: string;
  parentId: string;
  codeHash: string;
  createdAt: Date;
  usedAt: Date | null;
}

let parents: ParentRow[];
let resets: ResetRow[];
let devices: DeviceRow[];
let commands: CommandRow[];
let codeRows: CodeRow[];
let store: Map<string, string>;
let seq: number;

const subject = () => parents.find((p) => p.email === SUBJECT_EMAIL)!;

/** Install the stateful mocks. `familyDevices` is how many paired devices fam-1 has. */
async function setup(opts: { familyDevices?: number; mfaEnabled?: boolean } = {}) {
  const app = await buildApp(async (root) => {
    await root.register(authRoutes, { prefix: "/v1/auth" });
    await root.register(linkPageRoutes);
  }, "");
  seq = 0;
  parents = [];
  resets = [];
  commands = [];
  codeRows = [];
  store = new Map();
  const passwordHash = await argon2.hash(PASSWORD);
  parents.push({
    id: "parent-1", familyId: "fam-1", email: SUBJECT_EMAIL, passwordHash,
    displayName: "Subject Parent", role: "owner", permissions: [],
    mfaEnabled: opts.mfaEnabled ?? true, mfaSecret: encryptSecret(OLD_SECRET),
  });
  parents.push({
    id: "parent-2", familyId: "fam-1", email: CO_PARENT_EMAIL, passwordHash,
    displayName: "Co Parent", role: "co-parent", permissions: [], mfaEnabled: false, mfaSecret: null,
  });
  parents.push({
    id: "parent-3", familyId: "fam-1", email: GUARDIAN_EMAIL, passwordHash,
    displayName: "Guardian", role: "guardian", permissions: ["devices"], mfaEnabled: false, mfaSecret: null,
  });
  parents.push({
    id: "parent-4", familyId: "fam-2", email: FOREIGN_EMAIL, passwordHash,
    displayName: "Foreign Owner", role: "owner", permissions: [], mfaEnabled: false, mfaSecret: null,
  });
  devices = [];
  for (let i = 1; i <= (opts.familyDevices ?? 2); i++) {
    // Paired: a device that has answered a request for that child (#790).
    devices.push({ id: `dev-${i}`, childId: `child-${i}`, familyId: "fam-1", model: `Pixel ${i}`, pairedAt: new Date("2026-10-01T00:00:00.000Z") });
  }

  prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { id?: string; email?: string } }) => {
    const p = where.email ? parents.find((x) => x.email === where.email) : parents.find((x) => x.id === where.id);
    return p ? { ...p } : null;
  });
  prismaMock.parent.update.mockImplementation(async ({ where, data }: { where: { id: string }; data: Record<string, unknown> }) => {
    const p = parents.find((x) => x.id === where.id)!;
    Object.assign(p, data);
    return { ...p };
  });
  prismaMock.parent.updateMany.mockImplementation(async ({ where, data }: { where: { id: string; emailVerifiedAt?: null }; data: Record<string, unknown> }) => {
    const p = parents.find((x) => x.id === where.id) as Record<string, unknown> | undefined;
    if (!p || (where.emailVerifiedAt === null && p.emailVerifiedAt)) return { count: 0 };
    Object.assign(p, data);
    return { count: 1 };
  });
  prismaMock.parent.count.mockImplementation(async ({ where }: { where: { familyId: string; id?: { not: string }; role?: { in: string[] } } }) =>
    parents.filter((p) =>
      p.familyId === where.familyId &&
      (!where.id?.not || p.id !== where.id.not) &&
      (!where.role?.in || where.role.in.includes(p.role)),
    ).length,
  );
  // `pending` names the requester from one `findMany` over the parents it found, never one lookup per
  // request. The default `parent.findMany` (helpers.ts) answers `[]`, which would make every display name
  // an empty string — so the filter and `select` are modelled here as Prisma applies them.
  type ParentWhere = { id?: string | { in: string[] }; familyId?: string; role?: { in: string[] }; OR?: ParentWhere[] };
  const parentMatches = (p: ParentRow, where: ParentWhere = {}): boolean =>
    (!where.OR || where.OR.some((one) => parentMatches(p, one))) &&
    (where.id === undefined || (typeof where.id === "string" ? p.id === where.id : where.id.in.includes(p.id))) &&
    (!where.familyId || p.familyId === where.familyId) &&
    (!where.role || where.role.in.includes(p.role));
  prismaMock.parent.findMany.mockImplementation(async ({ where, select }: { where?: ParentWhere; select?: Record<string, boolean> } = {}) =>
    parents
      .filter((p) => parentMatches(p, where))
      .map((p) =>
        select
          ? Object.fromEntries(Object.keys(select).filter((key) => select[key]).map((key) => [key, (p as unknown as Record<string, unknown>)[key]]))
          : { ...p },
      ),
  );
  // Both halves of the witness rule (#790): the family's device count and the fan-out of the
  // `show_reset_code` command read only PAIRED devices. A pending row is one an approved claim created
  // whose phone has not answered — it is not a witness and must not be sent the reset code.
  const deviceMatches = (d: DeviceRow, where: { child?: { familyId: string }; pairedAt?: { not: null } }) =>
    (!where.child || d.familyId === where.child.familyId) &&
    (!where.pairedAt || d.pairedAt !== null && d.pairedAt !== undefined);
  prismaMock.device.count.mockImplementation(async ({ where }: { where: { child: { familyId: string }; pairedAt?: { not: null } } }) =>
    devices.filter((d) => deviceMatches(d, where)).length,
  );
  prismaMock.device.findMany.mockImplementation(async ({ where }: { where: { child?: { familyId: string }; pairedAt?: { not: null } } }) =>
    devices.filter((d) => deviceMatches(d, where)),
  );
  prismaMock.device.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => {
    const d = devices.find((x) => x.id === where.id);
    return d ? { ...d, child: { familyId: d.familyId } } : null;
  });

  prismaMock.mfaResetRequest.create.mockImplementation(async ({ data }: { data: Partial<ResetRow> }) => {
    const row: ResetRow = {
      id: `req-${++seq}`, state: "requested", createdAt: new Date(),
      emailConfirmedAt: null, witnessKind: null, witnessRef: null, witnessAt: null,
      windowEndsAt: null, failedCodeAttempts: 0, codeHash: null, codeExpiresAt: null,
      completedAt: null, cancelledReason: null, outcomeAt: null, ...data,
    } as ResetRow;
    resets.push(row);
    return { ...row };
  });
  prismaMock.mfaResetRequest.findFirst.mockImplementation(async ({ where }: { where: { parentId: string; state: string } }) =>
    resets
      .filter((r) => r.parentId === where.parentId && r.state === where.state && r.completedAt)
      .sort((a, b) => b.completedAt!.getTime() - a.completedAt!.getTime())[0] ?? null,
  );
  prismaMock.mfaResetRequest.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) =>
    resets.find((r) => r.id === where.id) ?? null,
  );
  // #305 review item 4: `/login` reads the open ids before cancelling, so the code payloads can be
  // cleared; `request` reads the open states before superseding. The mock filters the same way
  // `updateMany` does and honours `select`, as Prisma does — a caller that asks only for `id` must not
  // be handed a `state` the real query would not return.
  prismaMock.mfaResetRequest.findMany.mockImplementation(async ({ where, select }: { where: Record<string, any>; select?: Record<string, boolean> }) =>
    resets
      .filter((r) => matches(r, where ?? {}))
      .map((r) =>
        select
          ? Object.fromEntries(Object.keys(select).filter((key) => select[key]).map((key) => [key, (r as unknown as Record<string, unknown>)[key]]))
          : { ...r },
      ),
  );
  const matches = (r: ResetRow, where: Record<string, any>): boolean => {
    if (typeof where.id === "string" && r.id !== where.id) return false;
    if (where.id?.in && !where.id.in.includes(r.id)) return false;
    if (where.windowEndsAt?.gt && !(r.windowEndsAt && r.windowEndsAt > where.windowEndsAt.gt)) return false;
    if (where.windowEndsAt?.lte && !(r.windowEndsAt && r.windowEndsAt <= where.windowEndsAt.lte)) return false;
    if (where.completedAt?.gt && !(r.completedAt && r.completedAt > where.completedAt.gt)) return false;
    if (where.parentId) {
      if (typeof where.parentId === "string") {
        if (r.parentId !== where.parentId) return false;
      } else if (where.parentId.not && r.parentId === where.parentId.not) return false;
    }
    if (where.familyId && r.familyId !== where.familyId) return false;
    if (where.state === undefined) return true;
    if (typeof where.state === "string") return r.state === where.state;
    return Array.isArray(where.state.in) && where.state.in.includes(r.state);
  };
  prismaMock.mfaResetRequest.updateMany.mockImplementation(async ({ where, data }: { where: Record<string, any>; data: Record<string, unknown> }) => {
    let count = 0;
    for (const row of resets) {
      if (!matches(row, where)) continue;
      if (where.emailConfirmedAt?.lte && !(row.emailConfirmedAt && row.emailConfirmedAt <= where.emailConfirmedAt.lte)) continue;
      if (where.createdAt?.lte && !(row.createdAt <= where.createdAt.lte)) continue;
      Object.assign(row, data);
      count += 1;
    }
    return { count };
  });
  prismaMock.mfaResetRequest.count.mockImplementation(async ({ where }: { where: Record<string, any> }) => {
    if (where.state?.in) return resets.filter((r) => r.parentId === where.parentId && where.state.in.includes(r.state)).length;
    if (where.createdAt?.gt) return resets.filter((r) => r.parentId === where.parentId && r.createdAt > where.createdAt.gt).length;
    return resets.filter((r) => r.parentId === where.parentId).length;
  });
  prismaMock.mfaResetRequest.deleteMany.mockImplementation(async ({ where }: { where: Record<string, any> }) => {
    const before = resets.length;
    resets = resets.filter((r) => !(where.id ? matches(r, where) : where.outcomeAt?.lt && r.outcomeAt && r.outcomeAt < where.outcomeAt.lt));
    return { count: before - resets.length };
  });
  // The witness counter is a single atomic increment + RETURNING, as in lib/deviceCommands.ts.
  prismaMock.$queryRaw.mockImplementation(async (strings: TemplateStringsArray, ...values: unknown[]) => {
    if (String(strings).includes("failedCodeAttempts")) {
      const row = resets.find((r) => r.id === values[0] && r.state === "mailbox_confirmed");
      if (!row) return [];
      row.failedCodeAttempts += 1;
      return [{ failedCodeAttempts: row.failedCodeAttempts }];
    }
    return [{}];
  });

  prismaMock.parentMfaRecoveryCode.findFirst.mockImplementation(async ({ where }: { where: { parentId: string; codeHash: string } }) =>
    codeRows.find((r) => r.parentId === where.parentId && r.codeHash === where.codeHash) ?? null,
  );
  prismaMock.parentMfaRecoveryCode.count.mockImplementation(async ({ where }: { where: { parentId: string; usedAt?: null } }) =>
    codeRows.filter((r) => r.parentId === where.parentId && (where.usedAt === undefined || r.usedAt === null)).length,
  );
  prismaMock.parentMfaRecoveryCode.createMany.mockImplementation(async ({ data }: { data: Array<Omit<CodeRow, "id" | "usedAt">> }) => {
    for (const row of data) codeRows.push({ id: `code-${++seq}`, usedAt: null, ...row });
    return { count: data.length };
  });
  prismaMock.parentMfaRecoveryCode.deleteMany.mockImplementation(async ({ where }: { where: { parentId: string } }) => {
    const before = codeRows.length;
    codeRows = codeRows.filter((r) => r.parentId !== where.parentId);
    return { count: before - codeRows.length };
  });

  prismaMock.deviceCommand.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
    const row: CommandRow = {
      id: `cmd-${++seq}`, status: "pending", attempts: 0, createdAt: new Date(),
      ackedAt: null, result: null, requestedBy: "system", ...data,
    } as CommandRow;
    commands.push(row);
    return { ...row };
  });
  prismaMock.deviceCommand.updateMany.mockImplementation(async ({ where, data }: { where: Record<string, any>; data: Record<string, unknown> }) => {
    let count = 0;
    for (const row of commands) {
      if (where.id && row.id !== where.id) continue;
      if (where.deviceId && row.deviceId !== where.deviceId) continue;
      if (where.type && !(where.type.in ? where.type.in.includes(row.type) : row.type === where.type)) continue;
      Object.assign(row, data);
      count += 1;
    }
    return { count };
  });
  prismaMock.deviceCommand.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) =>
    commands.find((c) => c.id === where.id) ?? null,
  );
  // The two raw sweeps: cancel/witness clear by requestId, the expiry job clears by command expiry.
  prismaMock.$executeRaw.mockImplementation(async (strings: TemplateStringsArray, ...values: unknown[]) => {
    const sql = String(strings);
    let count = 0;
    if (sql.includes("show_reset_code") && sql.includes("requestId")) {
      const requestId = String(values[0]);
      for (const row of commands) {
        if (row.type !== "show_reset_code" || row.payload?.requestId !== requestId) continue;
        if (typeof row.payload.code === "string") { row.payload = {}; count += 1; }
      }
    } else if (sql.includes("show_reset_code") && sql.includes("expiresAt")) {
      const now = values[0] as Date;
      for (const row of commands) {
        if (row.type !== "show_reset_code" || row.expiresAt > now) continue;
        if (typeof row.payload.code === "string") { row.payload = {}; count += 1; }
      }
    }
    return count;
  });

  const { getRedis } = await import("../src/redis.js");
  const redis = getRedis() as unknown as Record<string, ReturnType<typeof vi.fn>>;
  redis.get!.mockImplementation(async (k: string) => store.get(k) ?? null);
  redis.set!.mockImplementation(async (k: string, v: string, ...args: unknown[]) => {
    if (args.includes("NX") && store.has(k)) return null;
    store.set(k, String(v));
    return "OK";
  });
  redis.del!.mockImplementation(async (...ks: string[]) => ks.reduce((n, k) => n + (store.delete(k) ? 1 : 0), 0));
  redis.eval!.mockImplementation(async (s: string, _n: number, key: string, floorArg?: string, allowCreateArg?: string) => {
    const sv = evalSessionVersionScript(
      redis as unknown as Pick<import("./helpers.js").MockRedis, "get" | "set" | "incrby" | "del">,
      s,
      key,
      floorArg,
      allowCreateArg,
    );
    if (sv !== undefined) return sv;
    const v = store.get(key) ?? null;
    if (v !== null) store.delete(key);
    return v;
  });
  redis.incrby!.mockImplementation(async (k: string, n: number) => {
    const next = Number(store.get(k) ?? 0) + n;
    store.set(k, String(next));
    return next;
  });
  redis.smembers!.mockImplementation(async () => []);
  redis.sadd!.mockImplementation(async () => 1);
  redis.srem!.mockImplementation(async () => 1);
  redis.expire!.mockImplementation(async () => 1);

  return { app, parent: subject() };
}

const currentCounter = () => Math.floor(Date.now() / 1000 / 30);
const sessionVersion = () => Number(store.get("auth:session-version:parent-1") ?? 0);

const request = (app: Awaited<ReturnType<typeof setup>>["app"], body: Record<string, unknown> = {}) =>
  app.inject({
    method: "POST",
    url: "/v1/auth/mfa/reset/request",
    payload: { email: SUBJECT_EMAIL, password: PASSWORD, ...body },
  });

/** The confirm link is emailed (stub) and echoed in dev; take whichever the run produced. */
function confirmTokenFor(app: Awaited<ReturnType<typeof setup>>["app"], response: { json(): any }): string {
  const body = response.json();
  if (body.confirmToken) return body.confirmToken as string;
  const key = [...store.keys()].find((k) => k.startsWith("mfa:reset:confirm:"));
  if (!key) throw new Error("no mfa reset confirm record in the store");
  return app.jwt.sign(
    { sub: "parent-1", purpose: "mfa_reset_confirm", jti: key.slice("mfa:reset:confirm:".length) },
    { expiresIn: "30m" },
  );
}

const confirm = (app: Awaited<ReturnType<typeof setup>>["app"], token: string) =>
  app.inject({ method: "POST", url: "/v1/auth/mfa/reset/confirm", payload: { token } });

const witness = (app: Awaited<ReturnType<typeof setup>>["app"], requestId: string, code: string) =>
  app.inject({ method: "POST", url: "/v1/auth/mfa/reset/witness", payload: { requestId, code } });

const complete = (app: Awaited<ReturnType<typeof setup>>["app"], requestId: string, body: Record<string, unknown> = {}) =>
  app.inject({
    method: "POST",
    url: "/v1/auth/mfa/reset/complete",
    payload: { email: SUBJECT_EMAIL, password: PASSWORD, requestId, ...body },
  });

const status = (app: Awaited<ReturnType<typeof setup>>["app"], requestId: string, body: Record<string, unknown> = {}) =>
  app.inject({
    method: "POST",
    url: "/v1/auth/mfa/reset/status",
    payload: { email: SUBJECT_EMAIL, password: PASSWORD, requestId, ...body },
  });

const pending = (app: Awaited<ReturnType<typeof setup>>["app"], headers: Record<string, string> = {}) =>
  app.inject({ method: "GET", url: "/v1/auth/mfa/reset/pending", headers });

/**
 * The exact body of `POST /mfa/reset/status` (ADR-0031 amendment 2026-10-23, item 1), sorted. A field
 * outside this list is a contract break — that is how `codeHash`, `witnessRef` or a device id would
 * arrive — so the list is written out here rather than read from the implementation.
 */
const STATUS_FIELDS = [
  "attemptsRemaining", "codeExpiresAt", "createdAt", "emailConfirmedAt", "mailboxLinkExpiresAt",
  "outcomeAt", "requestId", "state", "windowEndsAt", "witnessAt", "witnessDeadline", "witnessKind",
];

/** The exact keys of one entry of `GET /mfa/reset/pending`, sorted. */
const PENDING_FIELDS = ["createdAt", "emailConfirmedAt", "requestId", "requester", "state", "windowEndsAt", "witnessDeadline"];

/** Request → confirm, returning the request row and the plaintext 8-digit code the devices received. */
async function reachMailboxStep(app: Awaited<ReturnType<typeof setup>>["app"]) {
  const requested = await request(app);
  expect(requested.statusCode).toBe(200);
  const requestId = requested.json().requestId as string;
  const confirmed = await confirm(app, confirmTokenFor(app, requested));
  expect(confirmed.statusCode).toBe(200);
  const code = commands.find((c) => c.type === "show_reset_code" && c.payload.requestId === requestId)
    ?.payload.code as string | undefined;
  return { requestId, row: resets.find((r) => r.id === requestId)!, code };
}

/** Run the witness step to a passed window. */
async function reachWindow(app: Awaited<ReturnType<typeof setup>>["app"]) {
  const { requestId, code } = await reachMailboxStep(app);
  const passed = await witness(app, requestId, code!);
  expect(passed.statusCode).toBe(200);
  return { requestId, resolved: passed.json() };
}

describe("MFA reset — request (ADR-0031 claim 1a, 7)", () => {
  beforeEach(() => resetPrismaMock());

  it("claim 1a: a wrong password gets exactly /login's refusal; an unknown address is indistinguishable", async () => {
    const { app } = await setup();
    const loginWrong = await app.inject({ method: "POST", url: "/v1/auth/login", payload: { email: SUBJECT_EMAIL, password: "WrongHorseBatteryStaple!" } });
    const resetWrong = await request(app, { password: "WrongHorseBatteryStaple!" });
    expect(loginWrong.statusCode).toBe(401);
    expect(resetWrong.statusCode).toBe(loginWrong.statusCode);
    expect(resetWrong.json()).toEqual(loginWrong.json());

    const unknown = await request(app, { email: `nobody-${Date.now()}@example.com` });
    expect(unknown.statusCode).toBe(401);
    expect(unknown.json()).toEqual({ error: "invalid_credentials" });
    // Nothing was stored for a refused request.
    expect(prismaMock.mfaResetRequest.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("claim 7: a family with no paired device and no other owner/co-parent is refused with no_witness, and nothing is stored", async () => {
    const { app } = await setup({ familyDevices: 0 });
    // Only the subject is left in fam-1: the co-parent and guardian are removed for this case.
    parents = parents.filter((p) => p.id === "parent-1" || p.familyId !== "fam-1");

    const res = await request(app);
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "no_witness" });
    expect(resets).toHaveLength(0);
    expect(commands).toHaveLength(0);
    // The refusal's own rate-limit counter is all that may be touched: no reset row exists.
    expect(prismaMock.mfaResetRequest.create).not.toHaveBeenCalled();
    expect(prismaMock.deviceCommand.create).not.toHaveBeenCalled();
    await app.close();
  });

  // Issue #790: a pending device is not the family's device yet — it is a pairing claim whose phone has
  // not made one accepted request — so it is neither a witness nor a recipient of the reset code the
  // witness step can issue. Mutant: drop `pairedAt: { not: null }` from `familyWitnesses` -> a family
  // whose only row is a phone that never answered passes claim 7.
  it("#790: a family whose only device is still pending has no witness", async () => {
    const { app } = await setup({ familyDevices: 0 });
    devices.push({ id: "dev-pending", childId: "child-1", familyId: "fam-1", model: "Pixel P", pairedAt: null });
    parents = parents.filter((p) => p.id === "parent-1" || p.familyId !== "fam-1");

    const res = await request(app);
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "no_witness" });
    expect(resets).toHaveLength(0);
    expect(prismaMock.deviceCommand.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("#790 / B3: the reset code goes to the paired device only, never to a pending sibling", async () => {
    // Antigravity's M11 on #888: with one paired and one pending device in the family, dropping
    // `pairedAt: { not: null }` from the confirm fan-out still passed every test. Without that filter a
    // phone that never proved itself would be handed the parent's recovery code — a reset command to a
    // device the app never told anyone about.
    const { app } = await setup();
    devices.push({ id: "dev-pending", childId: "child-1", familyId: "fam-1", model: "Pixel P", pairedAt: null });

    const requested = await request(app);
    expect(requested.statusCode).toBe(200);
    const confirmed = await confirm(app, confirmTokenFor(app, requested));

    expect(confirmed.statusCode).toBe(200);
    const recipients = commands.filter((c) => c.type === "show_reset_code").map((c) => c.deviceId);
    expect(recipients).toContain("dev-1");
    expect(recipients).not.toContain("dev-pending");
    await app.close();
  });

  it("claim 1b: no show_reset_code command exists before the mailbox link is clicked", async () => {
    const { app } = await setup();
    const requested = await request(app);
    expect(requested.statusCode).toBe(200);
    expect(prismaMock.deviceCommand.create).not.toHaveBeenCalled();

    const confirmed = await confirm(app, confirmTokenFor(app, requested));
    expect(confirmed.statusCode).toBe(200);
    // One command per paired device of the family, each carrying the same code.
    const sent = commands.filter((c) => c.type === "show_reset_code");
    expect(sent.map((c) => c.deviceId).sort()).toEqual(["dev-1", "dev-2"]);
    const codes = new Set<string>(sent.map((c) => String(c.payload.code)));
    expect(codes.size).toBe(1);
    expect([...codes][0]).toMatch(/^\d{8}$/);
    expect(resets[0].codeHash).toBe(createHash("sha256").update([...codes][0]).digest("hex"));
    await app.close();
  });

  it("refuses an account without MFA: there is no second factor to reset", async () => {
    const { app } = await setup({ mfaEnabled: false });
    const res = await request(app);
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "mfa_not_enabled" });
    expect(resets).toHaveLength(0);
    await app.close();
  });

  // Mutant: count from 30 days ago only -> the first row fails. The second row is the old rule, unchanged.
  it.each([
    { third: "completed", answer: 200 },
    { third: "cancelled_by_signin", answer: 429 },
  ])("limits: after three requests, the third $third, a fourth is answered $answer", async ({ third, answer }) => {
    const { app } = await setup();
    const HOUR = 60 * 60 * 1000;
    for (const [index, state] of ["expired", "cancelled_by_link", third].entries()) {
      const at = new Date(Date.now() - (30 - index * 10) * HOUR);
      resets.push({
        id: `old-${index}`, parentId: "parent-1", familyId: "fam-1", state, createdAt: at, emailConfirmedAt: at,
        witnessKind: null, witnessRef: null, witnessAt: null, windowEndsAt: null, failedCodeAttempts: 0, codeHash: null,
        codeExpiresAt: null, completedAt: state === "completed" ? new Date(at.getTime() + HOUR) : null, cancelledReason: null,
        outcomeAt: new Date(at.getTime() + HOUR),
      });
    }
    // The way of the last email: a new password first.
    subject().passwordHash = await argon2.hash("AnotherLongPassphrase!");
    expect((await request(app, { password: "AnotherLongPassphrase!" })).statusCode).toBe(answer);
    if (answer === 200) {
      // The new count is three again, not without an end.
      expect((await request(app, { password: "AnotherLongPassphrase!" })).statusCode).toBe(200);
      expect((await request(app, { password: "AnotherLongPassphrase!" })).statusCode).toBe(200);
      expect((await request(app, { password: "AnotherLongPassphrase!" })).statusCode).toBe(429);
    }
    await app.close();
  });

  it("limits: one open request per parent, and three requests per 30 days", async () => {
    const { app } = await setup();
    expect((await request(app)).statusCode).toBe(200);
    // Amendment 2026-10-22 (gap 3): a second request supersedes the parent's own open request instead
    // of being refused, and the superseded attempt still counts toward the three per 30 days.
    expect((await request(app)).statusCode).toBe(200);
    const open = resets.filter((r) => r.parentId === "parent-1" && ["requested", "mailbox_confirmed", "witness_passed"].includes(r.state));
    expect(open).toHaveLength(1);
    expect(resets.filter((r) => r.parentId === "parent-1")).toHaveLength(2);

    expect((await request(app)).statusCode).toBe(200);
    const fourth = await request(app);
    expect(fourth.statusCode).toBe(429);
    expect(fourth.json()).toEqual({ error: "reset_limit_reached" });
    // Three rows, three attempts: the limit counts superseded requests too, so superseding grants none.
    expect(resets.filter((r) => r.parentId === "parent-1")).toHaveLength(3);
    // A refused request must not supersede the open one it could not replace.
    expect(resets.filter((r) => r.parentId === "parent-1" && ["requested", "mailbox_confirmed", "witness_passed"].includes(r.state))).toHaveLength(1);
    await app.close();
  });
});

describe("MFA reset — a new request supersedes the parent's own open one (amendment 2026-10-22)", () => {
  beforeEach(() => resetPrismaMock());

  it("while the first is mailbox_confirmed: the second succeeds, the first expires, and its code is cleared", async () => {
    const { app } = await setup();
    const first = await reachMailboxStep(app);
    expect(first.row.state).toBe("mailbox_confirmed");
    const live = () => commands.filter((c) => c.type === "show_reset_code" && c.payload?.requestId === first.requestId && typeof c.payload?.code === "string");
    expect(live()).toHaveLength(2);

    const second = await request(app);
    expect(second.statusCode).toBe(200);
    const secondId = second.json().requestId as string;
    expect(secondId).not.toBe(first.requestId);
    expect(first.row.state).toBe("expired");
    expect(first.row.outcomeAt).toBeInstanceOf(Date);
    // The dead request's code must not keep showing on the child's phones for its remaining 10 minutes.
    expect(live()).toHaveLength(0);
    // Still exactly one open request — the new one.
    expect(resets.filter((r) => r.state !== "expired").map((r) => r.id)).toEqual([secondId]);

    // And the superseded request is closed for good: its own confirm link is spent for nothing.
    store.set("mfa:reset:confirm:stale", `${first.requestId}|parent-1`);
    const staleConfirm = await confirm(app, app.jwt.sign({ sub: "parent-1", purpose: "mfa_reset_confirm", jti: "stale" }, { expiresIn: "30m" }));
    expect(staleConfirm.statusCode).toBe(409);
    expect(staleConfirm.json()).toEqual({ error: "request_not_open" });
    expect(commands.filter((c) => c.payload?.requestId === first.requestId && typeof c.payload?.code === "string")).toHaveLength(0);
    await app.close();
  });

  it("while the first is requested: the second succeeds and the first expires", async () => {
    const { app } = await setup();
    expect((await request(app)).statusCode).toBe(200);
    expect(resets[0].state).toBe("requested");

    const second = await request(app);
    expect(second.statusCode).toBe(200);
    expect(resets[0].state).toBe("expired");
    expect(resets[0].outcomeAt).toBeInstanceOf(Date);
    expect(resets[1].state).toBe("requested");
    await app.close();
  });

  it("while the first is witness_passed: still 409 reset_already_pending, and nothing is touched", async () => {
    const { app } = await setup();
    const { requestId } = await reachWindow(app);
    const row = resets.find((r) => r.id === requestId)!;

    const second = await request(app);
    expect(second.statusCode).toBe(409);
    expect(second.json()).toEqual({ error: "reset_already_pending" });
    // A passed witness opened a window nobody may overwrite: the row is untouched and still the only one.
    expect(row.state).toBe("witness_passed");
    expect(row.outcomeAt).toBeNull();
    expect(new Date(row.windowEndsAt!).getTime()).toBeGreaterThan(Date.now());
    expect(resets.filter((r) => r.parentId === "parent-1")).toHaveLength(1);
    await app.close();
  });
});

describe("MFA reset — mailbox confirmation", () => {
  beforeEach(() => resetPrismaMock());

  it("the confirm link is single-use, 30 minutes, and only valid for its own purpose", async () => {
    const { app } = await setup();
    const requested = await request(app);
    const token = confirmTokenFor(app, requested);
    // The link's record lives exactly as long as the token: 30 minutes.
    expect([...store.keys()].filter((k) => k.startsWith("mfa:reset:confirm:"))).toHaveLength(1);

    const wrongPurpose = await confirm(app, app.jwt.sign({ sub: "parent-1", purpose: "password_reset", jti: "x" }));
    expect(wrongPurpose.statusCode).toBe(401);
    expect(wrongPurpose.json().error).toBe("invalid_or_expired_token");

    expect((await confirm(app, token)).statusCode).toBe(200);
    const replay = await confirm(app, token);
    expect(replay.statusCode).toBe(401);
    expect(replay.json().error).toBe("invalid_or_expired_token");
    expect([...store.keys()].filter((k) => k.startsWith("mfa:reset:confirm:"))).toHaveLength(0);
    await app.close();
  });

  it("the actual mailbox step records parent email proof and retires outstanding verification links", async () => {
    // Mutant: advance only the MFA request; the mailbox proof never reaches Parent/token state.
    const { app } = await setup();
    const requested = await request(app);
    const confirmed = await confirm(app, confirmTokenFor(app, requested));

    expect(confirmed.statusCode).toBe(200);
    expect(subject().emailVerifiedAt).toBeInstanceOf(Date);
    expect(prismaMock.emailVerificationToken.updateMany).toHaveBeenCalledWith({
      where: { parentId: "parent-1", usedAt: null },
      data: { usedAt: expect.any(Date) },
    });
    await app.close();
  });

  it("a second confirm of an already-confirmed request changes nothing", async () => {
    const { app } = await setup();
    const requested = await request(app);
    const requestId = requested.json().requestId as string;
    expect((await confirm(app, confirmTokenFor(app, requested))).statusCode).toBe(200);
    const commandsAfterFirst = commands.length;

    // A fresh link for the same request (the route mints one per request, so the store can hold one).
    const jti = "second-confirm-jti";
    store.set(`mfa:reset:confirm:${jti}`, `${requestId}|parent-1`);
    const again = await confirm(app, app.jwt.sign({ sub: "parent-1", purpose: "mfa_reset_confirm", jti }, { expiresIn: "30m" }));
    expect(again.statusCode).toBe(409);
    expect(again.json()).toEqual({ error: "request_not_open" });
    expect(commands.length).toBe(commandsAfterFirst);
    expect(resets.find((r) => r.id === requestId)!.emailConfirmedAt).toBeInstanceOf(Date);
    await app.close();
  });

  it("a family with no paired device confirms into the parent-witness branch and sends nothing", async () => {
    const { app } = await setup({ familyDevices: 0 });
    const requested = await request(app);
    expect(requested.statusCode).toBe(200);
    const confirmed = await confirm(app, confirmTokenFor(app, requested));
    expect(confirmed.statusCode).toBe(200);
    expect(confirmed.json().witness).toBe("parent");
    expect(commands).toHaveLength(0);
    expect(resets[0].codeHash).toBeNull();
    await app.close();
  });
});

describe("MFA reset — witness (ADR-0031 claims 1c, 2)", () => {
  beforeEach(() => resetPrismaMock());

  it("claim 1c: five wrong codes end the request as too_many_attempts, and the real code no longer works", async () => {
    const { app } = await setup();
    const { requestId, code } = await reachMailboxStep(app);

    for (let attempt = 1; attempt <= 4; attempt++) {
      const res = await witness(app, requestId, String(attempt).padStart(8, "0"));
      expect(res.statusCode).toBe(401);
      expect(res.json().error).toBe("invalid_witness");
      expect(res.json().attemptsRemaining).toBe(5 - attempt);
      expect(resets[0].failedCodeAttempts).toBe(attempt);
    }
    const fifth = await witness(app, requestId, "99999999");
    expect(fifth.statusCode).toBe(401);
    expect(fifth.json().error).toBe("too_many_attempts");
    expect(resets[0].state).toBe("too_many_attempts");
    expect(resets[0].outcomeAt).toBeInstanceOf(Date);

    const late = await witness(app, requestId, code!);
    expect(late.statusCode).toBe(409);
    expect(late.json().error).toBe("request_not_open");
    expect(sessionVersion()).toBe(0);
    await app.close();
  });

  it("claim 2: passing the witness bumps the parent's session version by exactly one", async () => {
    const { app } = await setup();
    const { requestId, code } = await reachMailboxStep(app);
    expect(sessionVersion()).toBe(0);

    const passed = await witness(app, requestId, code!);
    expect(passed.statusCode).toBe(200);
    expect(passed.json().state).toBe("witness_passed");
    expect(sessionVersion()).toBe(1);

    // The window starts at the witness and is 72 hours long.
    const row = resets[0];
    expect(row.witnessKind).toBe("device");
    expect(row.witnessAt).toBeInstanceOf(Date);
    const span = row.windowEndsAt!.getTime() - row.witnessAt!.getTime();
    expect(span).toBe(WINDOW_MS);
    await app.close();
  });

  it("a code past its 10-minute life is refused without spending an attempt", async () => {
    const { app } = await setup();
    const { requestId, code } = await reachMailboxStep(app);
    const row = resets[0];
    expect(row.codeExpiresAt!.getTime() - Date.now()).toBeLessThanOrEqual(CODE_TTL_MS);
    row.codeExpiresAt = new Date(Date.now() - 1000);

    const res = await witness(app, requestId, code!);
    expect(res.statusCode).toBe(401);
    expect(res.json().error).toBe("invalid_witness");
    expect(row.failedCodeAttempts).toBe(0);
    await app.close();
  });

  it("the witness step needs the mailbox confirmation first", async () => {
    const { app } = await setup();
    const requested = await request(app);
    const requestId = requested.json().requestId as string;
    const early = await witness(app, requestId, "12345678");
    expect(early.statusCode).toBe(409);
    expect(early.json().error).toBe("request_not_open");
    expect(sessionVersion()).toBe(0);
    await app.close();
  });
});

describe("MFA reset — approve (ADR-0031 claim 4)", () => {
  beforeEach(() => resetPrismaMock());

  const approve = (app: Awaited<ReturnType<typeof setup>>["app"], headers: Record<string, string>, requestId: string) =>
    app.inject({ method: "POST", url: "/v1/auth/mfa/reset/approve", headers, payload: { requestId } });

  it("claim 4: an owner or co-parent of the family approves; the guardian and another family's owner are refused", async () => {
    const { app } = await setup({ familyDevices: 0 });
    const requested = await request(app);
    const requestId = requested.json().requestId as string;
    expect((await confirm(app, confirmTokenFor(app, requested))).statusCode).toBe(200);

    const guardian = await approve(app, authHeader(app, "fam-1", "parent-3"), requestId);
    expect(guardian.statusCode).toBe(403);
    expect(guardian.json()).toEqual({ error: "role_not_allowed" });

    const foreign = await approve(app, authHeader(app, "fam-2", "parent-4"), requestId);
    expect(foreign.statusCode).toBe(403);
    expect(foreign.json()).toEqual({ error: "forbidden" });

    const self = await approve(app, authHeader(app, "fam-1", "parent-1"), requestId);
    expect(self.statusCode).toBe(403);

    expect(resets[0].state).toBe("mailbox_confirmed");
    expect(sessionVersion()).toBe(0);

    const coParent = await approve(app, authHeader(app, "fam-1", "parent-2"), requestId);
    expect(coParent.statusCode).toBe(200);
    expect(coParent.json().state).toBe("witness_passed");
    expect(resets[0].witnessKind).toBe("parent");
    expect(resets[0].witnessRef).toBe("parent-2");
    expect(sessionVersion()).toBe(1);
    await app.close();
  });

  it("an owner of the family may approve as well", async () => {
    const { app } = await setup({ familyDevices: 0 });
    // Promote parent-2 to owner for this case.
    parents.find((p) => p.id === "parent-2")!.role = "owner";
    const requested = await request(app);
    const requestId = requested.json().requestId as string;
    expect((await confirm(app, confirmTokenFor(app, requested))).statusCode).toBe(200);

    const res = await approve(app, authHeader(app, "fam-1", "parent-2"), requestId);
    expect(res.statusCode).toBe(200);
    expect(resets[0].witnessRef).toBe("parent-2");
    await app.close();
  });

  it("approval needs the mailbox step: a request still awaiting the link is not open to approval", async () => {
    const { app } = await setup({ familyDevices: 0 });
    const requested = await request(app);
    const res = await approve(app, authHeader(app, "fam-1", "parent-2"), requested.json().requestId);
    expect(res.statusCode).toBe(409);
    expect(res.json().error).toBe("request_not_open");
    await app.close();
  });
});

describe("MFA reset — cancel (ADR-0031 decision 3)", () => {
  beforeEach(() => resetPrismaMock());

  it("the cancel link cancels without a sign-in", async () => {
    const { app } = await setup();
    const { requestId } = await reachMailboxStep(app);
    const token = app.jwt.sign({ sub: "parent-1", purpose: "mfa_reset_cancel", requestId }, { expiresIn: "7d" });

    const res = await app.inject({ method: "POST", url: "/v1/auth/mfa/reset/cancel", payload: { token } });
    expect(res.statusCode).toBe(200);
    expect(res.json().state).toBe("cancelled_by_link");
    expect(resets[0].cancelledReason).toBe("link");
    expect(resets[0].outcomeAt).toBeInstanceOf(Date);
    // The plaintext code does not outlive the cancellation.
    expect(JSON.stringify(commands)).not.toContain(resets[0].codeHash!);
    expect(commands.every((c) => c.payload.code === undefined)).toBe(true);

    // One click, no sign-in, and a second click keeps things as they are.
    expect((await app.inject({ method: "POST", url: "/v1/auth/mfa/reset/cancel", payload: { token } })).statusCode).toBe(200);
    await app.close();
  });

  it("another owner or co-parent cancels from their app; a guardian or a stranger cannot", async () => {
    const { app } = await setup();
    const { requestId } = await reachMailboxStep(app);

    const guardian = await app.inject({ method: "POST", url: "/v1/auth/mfa/reset/cancel", headers: authHeader(app, "fam-1", "parent-3"), payload: { requestId } });
    expect(guardian.statusCode).toBe(403);
    const foreign = await app.inject({ method: "POST", url: "/v1/auth/mfa/reset/cancel", headers: authHeader(app, "fam-2", "parent-4"), payload: { requestId } });
    expect(foreign.statusCode).toBe(403);
    const unauthenticated = await app.inject({ method: "POST", url: "/v1/auth/mfa/reset/cancel", payload: { requestId } });
    expect(unauthenticated.statusCode).toBe(401);
    expect(resets[0].state).toBe("mailbox_confirmed");

    const coParent = await app.inject({ method: "POST", url: "/v1/auth/mfa/reset/cancel", headers: authHeader(app, "fam-1", "parent-2"), payload: { requestId } });
    expect(coParent.statusCode).toBe(200);
    expect(coParent.json().state).toBe("cancelled_by_parent");
    expect(resets[0].cancelledReason).toBe("parent");
    await app.close();
  });

  it("a cancel link for another parent's request is refused", async () => {
    const { app } = await setup();
    const { requestId } = await reachMailboxStep(app);
    const token = app.jwt.sign({ sub: "parent-2", purpose: "mfa_reset_cancel", requestId }, { expiresIn: "7d" });
    const res = await app.inject({ method: "POST", url: "/v1/auth/mfa/reset/cancel", payload: { token } });
    expect(res.statusCode).toBe(401);
    expect(resets[0].state).toBe("mailbox_confirmed");
    await app.close();
  });
});

describe("MFA reset — complete (ADR-0031 claims 1d, 5)", () => {
  beforeEach(() => resetPrismaMock());

  it("claim 1d: complete before windowEndsAt changes nothing", async () => {
    const { app } = await setup();
    const { requestId } = await reachWindow(app);
    const secretBefore = subject().mfaSecret;
    const versionBefore = sessionVersion();
    const createsBefore = prismaMock.parentMfaRecoveryCode.createMany.mock.calls.length;

    const res = await complete(app, requestId);
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "window_open" });
    expect(res.json().recoveryToken).toBeUndefined();
    expect(subject().mfaSecret).toBe(secretBefore);
    expect(sessionVersion()).toBe(versionBefore);
    expect(resets[0].state).toBe("witness_passed");
    expect(resets[0].completedAt).toBeNull();
    expect(prismaMock.parentMfaRecoveryCode.createMany.mock.calls.length).toBe(createsBefore);
    await app.close();
  });

  it("claim 5: after the window it produces exactly ADR-0023's recovered state", async () => {
    const { app } = await setup();
    const { requestId } = await reachWindow(app);
    // Seed the batch a recovery would have to clear.
    await prismaMock.parentMfaRecoveryCode.createMany({ data: [{ parentId: "parent-1", codeHash: hashRecoveryCode("ABCD1234ABCD1234"), createdAt: new Date() }] });
    expect(codeRows).toHaveLength(1);
    const versionBeforeComplete = sessionVersion();
    resets[0].windowEndsAt = new Date(Date.now() - 1000);

    const res = await complete(app, requestId);
    expect(res.statusCode).toBe(200);
    expect(Object.keys(res.json())).toEqual(["recoveryToken"]);

    // ADR-0023's state: policy on, no bound factor, no codes left, sessions revoked.
    expect(subject().mfaEnabled).toBe(true);
    expect(subject().mfaSecret).toBeNull();
    expect(codeRows).toHaveLength(0);
    expect(sessionVersion()).toBe(versionBeforeComplete + 1);
    expect(resets[0].state).toBe("completed");
    expect(resets[0].completedAt).toBeInstanceOf(Date);
    expect(resets[0].outcomeAt).toBeInstanceOf(Date);

    // The token is the purpose-scoped recovery credential, not a session.
    const token = res.json().recoveryToken as string;
    const claims = app.jwt.verify(token) as { sub: string; purpose?: string; role?: string; familyId?: string; jti?: string };
    expect(claims.sub).toBe("parent-1");
    expect(claims.purpose).toBe("mfa_recovery");
    expect(claims.role).toBeUndefined();
    expect(claims.familyId).toBeUndefined();
    expect(store.get(`mfa:recovery:${claims.jti}`)).toBe("parent-1");

    const auth = { authorization: `Bearer ${token}` };
    for (const [method, url] of [
      ["POST", "/v1/auth/logout-all"],
      ["POST", "/v1/auth/mfa/recovery-codes"],
    ] as const) {
      const refused = await app.inject({ method, url, headers: auth, payload: {} });
      expect({ url, status: refused.statusCode }).toEqual({ url, status: 401 });
    }
    // /mfa/enroll and /mfa/verify are the only two routes that accept it.
    expect((await app.inject({ method: "POST", url: "/v1/auth/mfa/enroll", headers: auth, payload: {} })).statusCode).toBe(200);
    const secret = (await app.inject({ method: "POST", url: "/v1/auth/mfa/enroll", headers: auth, payload: {} })).json().secret as string;
    const verify = await app.inject({
      method: "POST",
      url: "/v1/auth/mfa/verify",
      headers: auth,
      payload: { code: totpAtCounter(secret, currentCounter() + 1) },
    });
    expect(verify.statusCode).toBe(200);
    expect(verify.json().recoveryCodes).toHaveLength(10);
    await app.close();
  });

  it("complete needs the account password, and only for its own request", async () => {
    const { app } = await setup();
    const { requestId } = await reachWindow(app);
    resets[0].windowEndsAt = new Date(Date.now() - 1000);

    const wrong = await complete(app, requestId, { password: "WrongHorseBatteryStaple!" });
    expect(wrong.statusCode).toBe(401);
    expect(wrong.json()).toEqual({ error: "invalid_credentials" });

    const unknown = await complete(app, "no-such-request");
    expect(unknown.statusCode).toBe(404);
    expect(unknown.json().error).toBe("request_not_found");
    expect(subject().mfaSecret).not.toBeNull();
    await app.close();
  });

  it("a cancelled request cannot be completed, whichever way it was cancelled", async () => {
    const { app } = await setup();
    const { requestId } = await reachWindow(app);
    resets[0].windowEndsAt = new Date(Date.now() - 1000);
    const token = app.jwt.sign({ sub: "parent-1", purpose: "mfa_reset_cancel", requestId }, { expiresIn: "7d" });
    await app.inject({ method: "POST", url: "/v1/auth/mfa/reset/cancel", payload: { token } });

    const res = await complete(app, requestId);
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "request_cancelled" });
    expect(subject().mfaSecret).not.toBeNull();
    await app.close();
  });

  it("a request whose witness step never happened cannot be completed", async () => {
    const { app } = await setup();
    const { requestId } = await reachMailboxStep(app);
    resets[0].emailConfirmedAt = new Date(Date.now() - 25 * 60 * 60 * 1000);
    const res = await complete(app, requestId);
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "witness_required" });
    await app.close();
  });
});

describe("MFA reset — a sign-in cancels it (ADR-0031 claim 3)", () => {
  beforeEach(() => resetPrismaMock());

  it("claim 3: a successful /login during the window sets cancelled_by_signin and complete is refused", async () => {
    const { app } = await setup();
    const { requestId } = await reachWindow(app);
    resets[0].windowEndsAt = new Date(Date.now() - 1000);

    const login = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: SUBJECT_EMAIL, password: PASSWORD, code: totpAtCounter(OLD_SECRET, currentCounter() + 1) },
    });
    expect(login.statusCode).toBe(200);
    expect(login.json().token).toBeTruthy();

    expect(resets[0].state).toBe("cancelled_by_signin");
    expect(resets[0].cancelledReason).toBe("signin");
    expect(resets[0].outcomeAt).toBeInstanceOf(Date);

    const res = await complete(app, requestId);
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "request_cancelled" });
    expect(subject().mfaSecret).not.toBeNull();
    await app.close();
  });

  it("#305 review 4: a sign-in cancels the request AND clears the code on the child's phone", async () => {
    const { app } = await setup();
    const { requestId } = await reachMailboxStep(app);
    // The code is live at this point: the mailbox step is confirmed, the witness has not passed.
    expect(commands.find((c) => c.type === "show_reset_code" && c.payload?.code)).toBeTruthy();

    const login = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: SUBJECT_EMAIL, password: PASSWORD, code: totpAtCounter(OLD_SECRET, currentCounter() + 1) },
    });
    expect(login.statusCode).toBe(200);
    expect(resets.find((r) => r.id === requestId)!.state).toBe("cancelled_by_signin");
    // A cancelled request must not leave a code readable on the phone for its remaining 10 minutes.
    expect(commands.filter((c) => c.type === "show_reset_code" && c.payload?.code)).toHaveLength(0);
    await app.close();
  });

  it("a failed sign-in does not cancel anything", async () => {
    const { app } = await setup();
    await reachWindow(app);
    const login = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      payload: { email: SUBJECT_EMAIL, password: PASSWORD, code: "000000" },
    });
    expect(login.statusCode).toBe(401);
    expect(resets[0].state).toBe("witness_passed");
    await app.close();
  });
});

describe("MFA reset — claim 6: the plaintext code is never stored", () => {
  beforeEach(() => resetPrismaMock());

  it("the request row stores only the SHA-256, and the payload carries the plaintext", async () => {
    const { app } = await setup();
    const { requestId, code } = await reachMailboxStep(app);
    expect(code).toMatch(/^\d{8}$/);
    const row = resets.find((r) => r.id === requestId)!;
    expect(row.codeHash).toBe(createHash("sha256").update(code!).digest("hex"));
    // Nothing in the request row is the plaintext.
    expect(JSON.stringify(row)).not.toContain(code);
    expect(JSON.stringify(row)).not.toContain(JSON.stringify(code));
    await app.close();
  });

  it("acknowledgement by the device clears the payload, so no database row keeps the code", async () => {
    // The auth app installs the stateful tables; the device surface runs over the same ones.
    const { app: auth } = await setup();
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const requested = await request(auth);
    expect((await confirm(auth, confirmTokenFor(auth, requested))).statusCode).toBe(200);
    const code = commands.find((c) => c.type === "show_reset_code")!.payload.code as string;
    expect(JSON.stringify(commands)).toContain(code);

    // The drain would hand the row to the phone; the ack is what must clear the plaintext.
    const command = commands.find((c) => c.type === "show_reset_code")!;
    command.status = "delivered";
    const ack = await app.inject({
      method: "POST",
      url: `/v1/devices/dev-1/commands/${command.id}/ack`,
      headers: deviceHeader(app, { deviceId: "dev-1", childId: "child-1", familyId: "fam-1" }),
      payload: { status: "ok" },
    });
    expect(ack.statusCode).toBe(200);
    // The acknowledged row is clear. The second device's row still carries the code because it has
    // neither been acknowledged nor expired — claim 6's other half is the expiry sweep, tested in
    // test/mfa-reset-expiry.test.ts.
    expect(command.payload).toEqual({});
    const live = commands.filter((c) => c.status !== "acked" && c.status !== "failed");
    expect(live.map((c) => c.id)).toEqual(["cmd-3"]);
    expect(JSON.stringify(commands.filter((c) => c.status === "acked"))).not.toContain(code);
    await auth.close();
    await app.close();
  });
});

describe("MFA reset — the show_reset_code command (ADR-0019, ADR-0031 decision 2.3)", () => {
  beforeEach(() => resetPrismaMock());

  it("is NOT parent-issueable: the reset flow is its only producer (#305 review)", async () => {
    await setup();
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({ id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } });
    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/command",
      headers: authHeader(app),
      payload: { command: "show_reset_code", payload: { requestId: "req-1", code: "12345678" } },
    });
    // Claude's finding: a parent-issueable command of this name lets a guardian — or the parent being
    // reset — put a reset notice with a chosen code on the child's phone. The schema refuses it before
    // any consent or device lookup, and nothing is queued.
    expect(res.statusCode).toBe(400);
    expect(commands).toHaveLength(0);
    expect(prismaMock.consentRecord.findFirst).not.toHaveBeenCalled();
    await app.close();
  });
});

describe("MFA reset — recovery codes that survive (sanity)", () => {
  beforeEach(() => resetPrismaMock());

  it("a completed reset issues no recovery code batch: re-enrolment does, through /mfa/verify", async () => {
    const { app } = await setup();
    const { requestId } = await reachWindow(app);
    resets[0].windowEndsAt = new Date(Date.now() - 1000);
    expect((await complete(app, requestId)).statusCode).toBe(200);
    // Recovery clears the batch; the plaintext codes are issued only by the existing verify route.
    expect(codeRows).toHaveLength(0);
    expect(prismaMock.parentMfaRecoveryCode.createMany).not.toHaveBeenCalled();
    await app.close();
  });
});

// ---------------------------------------------------------------------------------------------------
// ADR-0031 amendment 2026-10-23 (`docs/adr/0031-mfa-reset-family-witness.md`): the two reads #311's
// parent app could not do — the requester re-reading their own request with no session, and a
// co-parent's approval prompt finding a request and naming its requester.
// ---------------------------------------------------------------------------------------------------

describe("MFA reset — the requester reads their own request (amendment 2026-10-23, claims 1, 2)", () => {
  beforeEach(() => resetPrismaMock());

  /**
   * Every write the mocked client can take, by call count: a read must move none of them. Every model
   * and every write method is listed, not a chosen few: the auto-mock answers any method name with a
   * silent `vi.fn()`, so a write nobody counted passes unseen (#313 review: a `status` that called
   * `mfaResetRequest.update` passed the hand-picked version). `$executeRaw` is
   * `clearResetCodePayloads` (the device code); `$queryRaw` is how the witness counter writes.
   */
  const WRITE_METHODS = ["create", "createMany", "update", "updateMany", "upsert", "delete", "deleteMany"];
  const writeCounts = () => ({
    ...Object.fromEntries(
      MOCKED_MODELS.flatMap((model) =>
        WRITE_METHODS.map((method) => [`${model}.${method}`, prismaMock[model][method].mock.calls.length]),
      ),
    ),
    $executeRaw: prismaMock.$executeRaw.mock.calls.length,
    $queryRaw: prismaMock.$queryRaw.mock.calls.length,
    $transaction: prismaMock.$transaction.mock.calls.length,
  });

  it("claim 1: status changes no row — MfaResetRequest, DeviceCommand and the session version are byte-identical before and after, in every open state", async () => {
    const { app } = await setup();
    const requested = await request(app);
    const requestId = requested.json().requestId as string;

    /** Read the request, and prove the read moved nothing — rows, commands, session version and writes. */
    const readAndCompare = async (label: string) => {
      const rows = JSON.stringify(resets);
      const commandRows = JSON.stringify(commands);
      const version = sessionVersion();
      const writes = writeCounts();
      const res = await status(app, requestId);
      expect({ label, status: res.statusCode }).toEqual({ label, status: 200 });
      expect({ label, rows: JSON.stringify(resets) }).toEqual({ label, rows });
      expect({ label, commands: JSON.stringify(commands) }).toEqual({ label, commands: commandRows });
      expect({ label, sessionVersion: sessionVersion() }).toEqual({ label, sessionVersion: version });
      expect({ label, writes: writeCounts() }).toEqual({ label, writes });
      return res.json();
    };

    expect((await readAndCompare("requested")).state).toBe("requested");
    expect((await confirm(app, confirmTokenFor(app, requested))).statusCode).toBe(200);
    expect((await readAndCompare("mailbox_confirmed")).state).toBe("mailbox_confirmed");
    const code = commands.find((c) => c.type === "show_reset_code" && c.payload.requestId === requestId)!
      .payload.code as string;
    expect((await witness(app, requestId, code)).statusCode).toBe(200);
    expect((await readAndCompare("witness_passed")).state).toBe("witness_passed");
    await app.close();
  });

  it("claim 2: status is not a sign-in — after windowEndsAt it still answers witness_passed and complete still completes", async () => {
    const { app } = await setup();
    const { requestId } = await reachWindow(app);
    const row = resets.find((r) => r.id === requestId)!;

    const inWindow = await status(app, requestId);
    expect(inWindow.statusCode).toBe(200);
    expect(inWindow.json()).toMatchObject({ state: "witness_passed", windowEndsAt: row.windowEndsAt!.toISOString() });

    // The window passes; refreshing the screen is the only thing `status` is for. If it cancelled the
    // request the way a `/login` does, `complete` below would answer 409 request_cancelled.
    row.windowEndsAt = new Date(Date.now() - 1000);
    const afterWindow = await status(app, requestId);
    expect(afterWindow.statusCode).toBe(200);
    expect(afterWindow.json().state).toBe("witness_passed");
    expect(afterWindow.json().outcomeAt).toBeNull();

    const res = await complete(app, requestId);
    expect(res.statusCode).toBe(200);
    expect(res.json().recoveryToken).toBeTruthy();
    expect(row.state).toBe("completed");

    // And it reads back the recorded outcome, not a request still pretending to be open.
    const done = await status(app, requestId);
    expect(done.json()).toMatchObject({ state: "completed", attemptsRemaining: null, witnessDeadline: null });
    expect(done.json().outcomeAt).toBe(row.outcomeAt!.toISOString());
    await app.close();
  });

  it("the status body names only the current state's deadline, and never a stale one", async () => {
    const { app } = await setup();
    const requested = await request(app);
    const requestId = requested.json().requestId as string;

    // `requested`: the mailbox link is the only clock, 30 minutes from creation.
    const atRequest = (await status(app, requestId)).json();
    const createdRow = resets.find((r) => r.id === requestId)!;
    expect(Object.keys(atRequest).sort()).toEqual(STATUS_FIELDS);
    expect(atRequest.requestId).toBe(requestId);
    expect(atRequest.createdAt).toBe(createdRow.createdAt.toISOString());
    expect(atRequest.mailboxLinkExpiresAt).toBe(new Date(createdRow.createdAt.getTime() + 30 * 60 * 1000).toISOString());
    expect(atRequest).toMatchObject({
      emailConfirmedAt: null, witnessDeadline: null, codeExpiresAt: null, attemptsRemaining: null,
      witnessKind: null, witnessAt: null, windowEndsAt: null, outcomeAt: null,
    });

    expect((await confirm(app, confirmTokenFor(app, requested))).statusCode).toBe(200);
    // One wrong code, so the count the parent reads is the live one: five minus what is spent.
    expect((await witness(app, requestId, "00000000")).statusCode).toBe(401);
    const atMailbox = (await status(app, requestId)).json();
    const confirmedRow = resets.find((r) => r.id === requestId)!;
    expect(atMailbox.mailboxLinkExpiresAt).toBeNull();
    expect(atMailbox.witnessDeadline).toBe(
      new Date(confirmedRow.emailConfirmedAt!.getTime() + 24 * 60 * 60 * 1000).toISOString(),
    );
    expect(atMailbox.codeExpiresAt).toBe(confirmedRow.codeExpiresAt!.toISOString());
    expect(atMailbox.attemptsRemaining).toBe(4);

    const code = commands.find((c) => c.type === "show_reset_code" && c.payload.requestId === requestId)!
      .payload.code as string;
    expect((await witness(app, requestId, code)).statusCode).toBe(200);
    const atWindow = (await status(app, requestId)).json();
    const windowRow = resets.find((r) => r.id === requestId)!;
    expect(atWindow).toMatchObject({
      state: "witness_passed", witnessKind: "device", mailboxLinkExpiresAt: null,
      witnessDeadline: null, attemptsRemaining: null,
    });
    expect(atWindow.witnessAt).toBe(windowRow.witnessAt!.toISOString());
    expect(atWindow.windowEndsAt).toBe(windowRow.windowEndsAt!.toISOString());
    // The code is spent when the witness passes: a deadline for it would be a stale field.
    expect(atWindow.codeExpiresAt).toBeNull();
    // `witnessRef` is stored for the approving-parent witness; `status` never returns it at all.
    expect(atWindow).not.toHaveProperty("witnessRef");
    await app.close();
  });
});

describe("MFA reset — status is not an oracle (claim 3)", () => {
  beforeEach(() => resetPrismaMock());

  it("claim 3: another parent's valid requestId with the caller's own credentials answers 404 request_not_found", async () => {
    const { app } = await setup();
    const mine = await reachMailboxStep(app);
    // A second, valid request in the same family: the id exists, it is simply not the caller's.
    parents.find((p) => p.id === "parent-2")!.mfaEnabled = true;
    const theirs = await request(app, { email: CO_PARENT_EMAIL });
    expect(theirs.statusCode).toBe(200);
    const theirsId = theirs.json().requestId as string;
    expect(theirsId).not.toBe(mine.requestId);

    const otherIdOwnCredentials = await status(app, theirsId);
    expect(otherIdOwnCredentials.statusCode).toBe(404);
    expect(otherIdOwnCredentials.json()).toEqual({ error: "request_not_found" });
    // ...and the mirror: the caller's own id with the other parent's credentials.
    const ownIdOtherCredentials = await status(app, mine.requestId, { email: CO_PARENT_EMAIL });
    expect(ownIdOtherCredentials.statusCode).toBe(404);
    expect(ownIdOtherCredentials.json()).toEqual({ error: "request_not_found" });
    // "No such id" is the same answer as "someone else's id", with nothing else in the body.
    const noSuchId = await status(app, "no-such-request");
    expect(noSuchId.statusCode).toBe(404);
    expect(noSuchId.json()).toEqual({ error: "request_not_found" });

    // The front door is `/complete`'s: a wrong password and an unknown address are one 401.
    const wrongPassword = await status(app, mine.requestId, { password: "WrongHorseBatteryStaple!" });
    expect(wrongPassword.statusCode).toBe(401);
    expect(wrongPassword.json()).toEqual({ error: "invalid_credentials" });
    const unknownEmail = await status(app, mine.requestId, { email: `nobody-${Date.now()}@example.com` });
    expect(unknownEmail.statusCode).toBe(401);
    expect(unknownEmail.json()).toEqual({ error: "invalid_credentials" });

    // None of it moved the request it was asking about.
    expect(mine.row.state).toBe("mailbox_confirmed");
    expect(JSON.stringify(commands)).toContain(mine.code!);
    await app.close();
  });
});

describe("MFA reset — the co-parent's read (amendment 2026-10-23, claims 4, 5)", () => {
  beforeEach(() => resetPrismaMock());

  const openForeignRequest = () => {
    parents.push({
      id: "parent-5", familyId: "fam-2", email: "foreign-coparent@example.com",
      passwordHash: "unused", displayName: "Foreign Co Parent", role: "co-parent",
      permissions: [], mfaEnabled: false, mfaSecret: null,
    });
    resets.push({
      id: "req-foreign", parentId: "parent-5", familyId: "fam-2", state: "mailbox_confirmed",
      createdAt: new Date(), emailConfirmedAt: new Date(), witnessKind: null, witnessRef: null,
      witnessAt: null, windowEndsAt: null, failedCodeAttempts: 0, codeHash: null, codeExpiresAt: null,
      completedAt: null, cancelledReason: null, outcomeAt: null,
    });
  };

  it("claim 4: pending lists neither the caller's own request nor another family's; a guardian gets 403 role_not_allowed", async () => {
    const { app } = await setup();
    // parent-1's request (the requester the co-parent must see), still at the mailbox step.
    const mine = await reachMailboxStep(app);
    // parent-2's own request, same family: it must not appear in parent-2's own list.
    parents.find((p) => p.id === "parent-2")!.mfaEnabled = true;
    const theirs = await request(app, { email: CO_PARENT_EMAIL });
    expect(theirs.statusCode).toBe(200);
    const theirsId = theirs.json().requestId as string;
    expect((await confirm(app, confirmTokenFor(app, theirs))).statusCode).toBe(200);
    // A `requested` row and another family's open row: neither belongs in fam-1's list.
    resets.push({
      id: "req-not-confirmed", parentId: "parent-3", familyId: "fam-1", state: "requested",
      createdAt: new Date(), emailConfirmedAt: null, witnessKind: null, witnessRef: null,
      witnessAt: null, windowEndsAt: null, failedCodeAttempts: 0, codeHash: null, codeExpiresAt: null,
      completedAt: null, cancelledReason: null, outcomeAt: null,
    });
    openForeignRequest();

    const asCoParent = await pending(app, authHeader(app, "fam-1", "parent-2"));
    expect(asCoParent.statusCode).toBe(200);
    const list = asCoParent.json().requests as Array<Record<string, any>>;
    expect(list.map((r) => r.requestId)).toEqual([mine.requestId]);
    expect(Object.keys(list[0]).sort()).toEqual(PENDING_FIELDS);
    expect(list[0]).toMatchObject({
      state: "mailbox_confirmed",
      requester: { parentId: "parent-1", displayName: "Subject Parent", role: "owner" },
      windowEndsAt: null,
    });
    expect(list[0].witnessDeadline).toBe(
      new Date(mine.row.emailConfirmedAt!.getTime() + 24 * 60 * 60 * 1000).toISOString(),
    );
    // The prompt names the requester; the address stays out of it.
    expect(JSON.stringify(list)).not.toContain(SUBJECT_EMAIL);
    // A request still waiting for its mailbox click is not open to approval, so it is not listed.
    expect(list.some((r) => r.requestId === "req-not-confirmed")).toBe(false);

    // The owner's own request is excluded too — the list is for acting on someone else's.
    const asOwner = await pending(app, authHeader(app, "fam-1", "parent-1"));
    expect(asOwner.statusCode).toBe(200);
    expect((asOwner.json().requests as Array<{ requestId: string }>).map((r) => r.requestId)).toEqual([theirsId]);

    // A `witness_passed` request is listed, with the window and without the witness deadline.
    const theirCode = commands.find((c) => c.type === "show_reset_code" && c.payload.requestId === theirsId)!
      .payload.code as string;
    expect((await witness(app, theirsId, theirCode)).statusCode).toBe(200);
    const afterWitness = await pending(app, authHeader(app, "fam-1", "parent-1"));
    const passed = afterWitness.json().requests as Array<Record<string, any>>;
    expect(passed.map((r) => r.requestId)).toEqual([theirsId]);
    expect(passed[0]).toMatchObject({ state: "witness_passed", witnessDeadline: null });
    expect(typeof passed[0].windowEndsAt).toBe("string");
    expect(afterWitness.json().requests[0]).not.toHaveProperty("witnessRef");

    // Another family's owner sees their own family's open request and never fam-1's.
    const foreign = await pending(app, authHeader(app, "fam-2", "parent-4"));
    expect(foreign.statusCode).toBe(200);
    expect((foreign.json().requests as Array<{ requestId: string; state: string }>).map((r) => r.requestId)).toEqual(["req-foreign"]);

    // The rule `/approve` uses: partial access is not approval.
    const guardian = await pending(app, authHeader(app, "fam-1", "parent-3"));
    expect(guardian.statusCode).toBe(403);
    expect(guardian.json()).toEqual({ error: "role_not_allowed" });
    const anonymous = await pending(app);
    expect(anonymous.statusCode).toBe(401);
    await app.close();
  });

  it("claim 5: neither response carries codeHash, the plaintext code or witnessRef", async () => {
    const { app } = await setup();
    const { requestId, row, code } = await reachMailboxStep(app);
    expect(row.codeHash).toBe(createHash("sha256").update(code!).digest("hex"));

    const seen = await status(app, requestId);
    expect(Object.keys(seen.json()).sort()).toEqual(STATUS_FIELDS);
    const seenText = JSON.stringify(seen.json());
    expect(seenText).not.toContain(row.codeHash!);
    expect(seenText).not.toContain(String(code));
    expect(seen.json()).not.toHaveProperty("codeHash");
    expect(seen.json()).not.toHaveProperty("code");
    expect(seen.json()).not.toHaveProperty("witnessRef");

    const familyView = await pending(app, authHeader(app, "fam-1", "parent-2"));
    const viewText = JSON.stringify(familyView.json());
    expect(viewText).not.toContain(row.codeHash!);
    expect(viewText).not.toContain(String(code));
    expect(viewText).not.toContain(SUBJECT_EMAIL);
    expect(viewText).not.toContain("codeHash");
    expect(viewText).not.toContain("witnessRef");
    await app.close();
  });

  it("claim 5, parent witness: the approving parent's id is stored as witnessRef and is still not returned", async () => {
    // No paired device, so the witness is another parent and `witnessRef` holds their id.
    const { app } = await setup({ familyDevices: 0 });
    const requested = await request(app);
    const requestId = requested.json().requestId as string;
    expect((await confirm(app, confirmTokenFor(app, requested))).statusCode).toBe(200);
    const approved = await app.inject({
      method: "POST",
      url: "/v1/auth/mfa/reset/approve",
      headers: authHeader(app, "fam-1", "parent-2"),
      payload: { requestId },
    });
    expect(approved.statusCode).toBe(200);
    const row = resets.find((r) => r.id === requestId)!;
    expect(row.witnessKind).toBe("parent");
    expect(row.witnessRef).toBe("parent-2");

    const seen = await status(app, requestId);
    expect(seen.statusCode).toBe(200);
    expect(seen.json()).toMatchObject({ state: "witness_passed", witnessKind: "parent" });
    expect(seen.json()).not.toHaveProperty("witnessRef");
    // The approver's id is the whole value of `witnessRef`; it must not travel in any field of either
    // read — and the approver is exactly the caller who sees this request in their own list.
    expect(JSON.stringify(seen.json())).not.toContain("parent-2");

    const familyView = await pending(app, authHeader(app, "fam-1", "parent-2"));
    expect(familyView.statusCode).toBe(200);
    expect((familyView.json().requests as Array<{ requestId: string }>).map((r) => r.requestId)).toEqual([requestId]);
    expect(JSON.stringify(familyView.json())).not.toContain("parent-2");
    await app.close();
  });
});

/**
 * #2397: the emails. Mutants these rows are for:
 * - answer 200 when the email failed, or keep the failed attempt -> E2 fails.
 * - end the old request before the new email is out -> E2 fails.
 * - drop the claim (NX) -> E3 fails. Keep the claim after a failure -> E4 fails.
 * - send to guardians or to another family -> E1 fails.
 * - don't read the state again before sending -> E5 fails.
 */
describe("MFA reset — the emails (#2397, ADR-0031 decision 4)", () => {
  let mails: EmailMessage[];
  let answer: (message: EmailMessage) => EmailResult;
  const HOUR = 60 * 60 * 1000;
  const FORM = { "content-type": "application/x-www-form-urlencoded" };

  beforeEach(() => {
    resetPrismaMock();
    mails = [];
    answer = () => ({ ok: true });
    setEmailSender({ name: "test", send: async (message) => {
      const result = answer(message);
      if (result.ok) mails.push(message);
      return result;
    } });
  });
  afterEach(() => setEmailSender(null));

  const to = (address: string) => mails.filter((mail) => mail.to === address);
  const path = (mail: EmailMessage, page: "confirm" | "cancel") => {
    const link = new RegExp(`https?://[^\\s]+(/mfa/reset/${page}\\?token=\\S+)`).exec(mail.text);
    if (!link) throw new Error(`no ${page} link in the email`);
    return link[1];
  };
  /** Open the page a link leads to and press its button, as a parent does. */
  async function press(app: Awaited<ReturnType<typeof setup>>["app"], url: string) {
    const opened = await app.inject({ method: "GET", url });
    expect(opened.statusCode).toBe(200);
    const token = new URL(url, "http://localhost").searchParams.get("token")!;
    return app.inject({ method: "POST", url: url.split("?")[0], headers: FORM, payload: new URLSearchParams({ token }).toString() });
  }
  const signer = (app: Awaited<ReturnType<typeof setup>>["app"]) => cancelTokenSigner((payload) => app.jwt.sign(payload));

  it("E1: the whole way, by the links in the emails: request, link, code, 72 hours, new authenticator", async () => {
    const { app } = await setup();
    const requested = await request(app);
    expect(requested.statusCode).toBe(200);
    const requestId = requested.json().requestId as string;
    expect(mails.map((mail) => mail.to)).toEqual([SUBJECT_EMAIL]);

    const pressed = await press(app, path(mails[0], "confirm"));
    expect(pressed.statusCode).toBe(200);
    expect(pressed.body).toContain("A code is now shown on your child's phone.");
    const code = commands.find((command) => command.payload.requestId === requestId)!.payload.code as string;
    expect((await witness(app, requestId, code)).statusCode).toBe(200);
    await settleResetNotices();

    // The start: the parent and the other co-parent. Not the guardian, not another family.
    expect(mails.slice(1).map((mail) => mail.to).sort()).toEqual([CO_PARENT_EMAIL, SUBJECT_EMAIL]);
    expect(to(SUBJECT_EMAIL)[1].subject).toContain("A reset of your two-step verification has started");
    const other = to(CO_PARENT_EMAIL)[0];
    expect(other.subject).toContain("A parent asked to reset two-step verification");
    expect(other.subject).not.toContain("Subject Parent");
    expect(other.text).toContain("Subject Parent");
    for (const mail of mails) expect(mail.text).not.toContain("@example.com");

    // Two days later: nothing. In the last 24 hours: the reminder, once.
    const end = resets[0].windowEndsAt!.getTime();
    expect(await sendDueResetNotices(signer(app), new Date(end - 25 * HOUR))).toBe(0);
    expect(await sendDueResetNotices(signer(app), new Date(end - 24 * HOUR))).toBe(2);
    expect(to(SUBJECT_EMAIL)[2].subject).toContain("Your two-step verification can be reset soon");
    expect(to(SUBJECT_EMAIL)[2].text).toContain("After that, there are 7 days to finish the reset");
    expect(await sendDueResetNotices(signer(app), new Date(end - 23 * HOUR))).toBe(0);
    // On the last day only the reminder is looked at, never a late "the wait has started".
    for (const key of [...store.keys()]) if (key.includes(":started:")) store.delete(key);
    expect(await sendDueResetNotices(signer(app), new Date(end - 22 * HOUR))).toBe(0);

    resets[0].windowEndsAt = new Date(Date.now() - 1000);
    const finished = await complete(app, requestId);
    expect(finished.statusCode).toBe(200);
    await settleResetNotices();
    expect(to(SUBJECT_EMAIL)).toHaveLength(4);
    expect(to(CO_PARENT_EMAIL)).toHaveLength(3);
    expect(to(SUBJECT_EMAIL)[3].subject).toContain("Your two-step verification was reset");
    // It is done: there is nothing left to cancel.
    expect(to(SUBJECT_EMAIL)[3].text).not.toContain("/mfa/reset/");
    expect(to(CO_PARENT_EMAIL)[2].text).not.toContain("/mfa/reset/");
    expect(mails.some((mail) => mail.to === GUARDIAN_EMAIL || mail.to === FOREIGN_EMAIL)).toBe(false);

    const headers = { authorization: `Bearer ${finished.json().recoveryToken}` };
    const secret = (await app.inject({ method: "POST", url: "/v1/auth/mfa/enroll", headers, payload: {} })).json().secret as string;
    const verified = await app.inject({ method: "POST", url: "/v1/auth/mfa/verify", headers, payload: { code: totpAtCounter(secret, currentCounter() + 1) } });
    expect(verified.statusCode).toBe(200);
    await app.close();
  });

  it.each([
    ["the provider refuses it", () => ({ ok: false as const, reason: "refused", retryable: true })],
    ["the sender throws", () => { throw new Error("down"); }],
  ])("E2: when %s, the app is told, nothing counts, and the older request stays open", async (_name, fail) => {
    const { app } = await setup();
    const { requestId } = await reachMailboxStep(app);
    answer = fail;
    for (let i = 0; i < 4; i++) {
      const res = await request(app);
      expect(res.statusCode).toBe(503);
      expect(res.json()).toEqual({ error: "reset_unavailable" });
    }
    expect(resets.map((row) => [row.id, row.state])).toEqual([[requestId, "mailbox_confirmed"]]);
    expect([...store.keys()].filter((key) => key.startsWith("mfa:reset:confirm:"))).toEqual([]);

    answer = () => ({ ok: true });
    expect((await request(app)).statusCode).toBe(200);
    expect(resets.map((row) => row.state)).toEqual(["expired", "requested"]);
    await app.close();
  });

  it("E2a: in production, a server without an email provider doesn't say that an email is on its way", async () => {
    const { app } = await setup();
    answer = () => ({ ok: true, delivered: false });
    vi.stubEnv("NODE_ENV", "production");
    const res = await request(app).finally(() => vi.unstubAllEnvs());
    expect(res.statusCode).toBe(503);
    expect(resets).toEqual([]);
    await app.close();
  });

  it("E2b: a witness that passes while the new email is on its way keeps its wait", async () => {
    const { app } = await setup();
    await reachMailboxStep(app);
    answer = () => { resets[0].state = "witness_passed"; return { ok: true }; };
    const res = await request(app);
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "reset_already_pending" });
    expect(resets.map((row) => row.state)).toEqual(["witness_passed", "expired"]);
    await app.close();
  });

  it("E3: two servers at the same time send each email once", async () => {
    const { app } = await setup();
    await reachWindow(app);
    await settleResetNotices();
    mails = [];
    const at = new Date(resets[0].windowEndsAt!.getTime() - HOUR);
    await Promise.all([sendDueResetNotices(signer(app), at), sendDueResetNotices(signer(app), at)]);
    expect(mails.map((mail) => mail.to).sort()).toEqual([CO_PARENT_EMAIL, SUBJECT_EMAIL]);
    await app.close();
  });

  it("E4: a failed notice changes nothing about the reset, and the job sends it later", async () => {
    const { app } = await setup();
    const log = { error: vi.fn() };
    const { requestId, code } = await reachMailboxStep(app);
    mails = [];
    answer = (message) => message.to === SUBJECT_EMAIL ? { ok: false, reason: "busy", retryable: true } : { ok: true };
    expect((await witness(app, requestId, code!)).statusCode).toBe(200);
    await settleResetNotices();
    expect(mails.map((mail) => mail.to)).toEqual([CO_PARENT_EMAIL]);

    answer = () => ({ ok: true });
    expect(await sendDueResetNotices(signer(app), new Date(), log)).toBe(1);
    expect(mails.map((mail) => mail.to)).toEqual([CO_PARENT_EMAIL, SUBJECT_EMAIL]);

    // An address the provider never takes is tried once per stage, not every five minutes.
    const at = new Date(resets[0].windowEndsAt!.getTime() - HOUR);
    const tried: unknown[] = [];
    answer = (message) => { tried.push(message.to); return { ok: false, reason: "bad address", retryable: false }; };
    await sendDueResetNotices(signer(app), at, log);
    await sendDueResetNotices(signer(app), at, log);
    expect(tried).toHaveLength(2);
    await app.close();
  });

  it("E5: the cancel link of another parent's email stops the reset, and nothing is sent after that", async () => {
    const { app } = await setup();
    await reachWindow(app);
    await settleResetNotices();
    const pressed = await press(app, path(to(CO_PARENT_EMAIL)[0], "cancel"));
    expect(pressed.body).toContain("The reset was cancelled");
    expect(resets[0].state).toBe("cancelled_by_link");

    mails = [];
    const at = new Date(resets[0].windowEndsAt!.getTime() - HOUR);
    // Cancelled between the job's list and the email.
    prismaMock.mfaResetRequest.findMany.mockResolvedValueOnce([]).mockResolvedValueOnce([{ id: resets[0].id }]);
    expect(await sendDueResetNotices(signer(app), at)).toBe(0);
    expect(mails).toEqual([]);
    await app.close();
  });

  // Mutant: a fixed life of 7 days from sending -> the emails of the request and of the start fail.
  it.each([0, 1, 2])("E5b: the cancel link of email %i still works on the last day the reset can be finished", async (index) => {
    const { app } = await setup();
    await reachWindow(app);
    await settleResetNotices();
    const end = resets[0].windowEndsAt!.getTime();
    await sendDueResetNotices(signer(app), new Date(end - HOUR));
    const url = path(to(SUBJECT_EMAIL)[index], "cancel");
    vi.useFakeTimers({ toFake: ["Date"], now: end + 7 * 24 * HOUR - 60_000 });
    try {
      expect((await press(app, url)).body).toContain("The reset was cancelled");
      if (index > 0) {
        vi.setSystemTime(end + 7 * 24 * HOUR + 60_000);
        expect((await app.inject({ method: "GET", url })).statusCode).toBe(404);
      }
    } finally {
      vi.useRealTimers();
    }
    await app.close();
  });

  // Mutant: cancel without looking at the state -> both rows fail.
  it.each(["completed", "expired"])("E5c: the first email's cancel link, opened after the request ended (%s), changes nothing and says so", async (state) => {
    const { app } = await setup();
    await reachWindow(app);
    await settleResetNotices();
    Object.assign(resets[0], { state, ...(state === "completed" ? { completedAt: new Date() } : {}) });
    const before = { ...resets[0] };
    const answered = await press(app, path(to(SUBJECT_EMAIL)[0], "cancel"));
    expect(answered.body).not.toContain("The reset was cancelled");
    expect(answered.body).toContain("This request is already closed");
    expect(resets[0]).toEqual(before);
    await app.close();
  });

  it("E6: the language is the app's on the request, else the one of the newest consent, else English and Arabic", async () => {
    const { app } = await setup();
    prismaMock.parentConsentEvent.findFirst.mockImplementation(async ({ where }: { where: { parentId: string } }) =>
      where.parentId === "parent-2" ? { locale: "fr-FR" } : null);
    const res = await app.inject({
      method: "POST", url: "/v1/auth/mfa/reset/request", headers: { "accept-language": "tr-TR" },
      payload: { email: SUBJECT_EMAIL, password: PASSWORD },
    });
    expect(mails[0].subject).toBe("İki adımlı doğrulamanın sıfırlanmasını onaylayın");
    await confirm(app, confirmTokenFor(app, res));
    const code = commands[0].payload.code as string;
    await witness(app, res.json().requestId, code);
    await settleResetNotices();
    expect(to(CO_PARENT_EMAIL)[0].subject).toBe("Un parent a demandé à réinitialiser la vérification en deux étapes");
    expect(to(SUBJECT_EMAIL)[1].subject).toBe("A reset of your two-step verification has started · بدأت إعادة تعيين التحقق بخطوتين لحسابك");
    await app.close();
  });
});

/**
 * #2397, Ahmed's decision 8110640409: the push messages. Mutants these rows are for:
 * - read the push list after the sign-out -> P1 fails. Wait for the push before answering -> P2 fails.
 * - push before the request is claimed -> P3 fails. Put the name in the text -> P4 fails.
 * - send a wake instead of finished text -> P4 fails. Drop the claim -> P1 fails.
 */
describe("MFA reset — the push messages (#2397, ADR-0031 decision 4)", () => {
  let pushes: { token: string; message: PushMessage }[];
  let phones: { id: string; parentId: string; token: string; sessionVersion: number }[];
  let push: () => Promise<PushResult>;
  const HOUR = 60 * 60 * 1000;
  const OWN = "A reset of your two-step verification has started. If it wasn't you, sign in to stop it.";
  const quiet = { error: () => {} };

  beforeEach(() => {
    resetPrismaMock();
    pushes = [];
    phones = [
      { id: "t1", parentId: "parent-1", token: "own-phone", sessionVersion: 0 },
      { id: "t2", parentId: "parent-2", token: "co-phone", sessionVersion: 0 },
      { id: "t3", parentId: "parent-3", token: "guardian-phone", sessionVersion: 0 },
      { id: "t4", parentId: "parent-4", token: "foreign-phone", sessionVersion: 0 },
    ];
    push = async () => ({ ok: true });
    setEmailSender({ name: "test", send: async () => ({ ok: true }) });
    setPushProviders([{ platform: "android", send: (token, message) => {
      pushes.push({ token, message });
      return push();
    } }]);
  });
  afterEach(() => {
    setEmailSender(null);
    setPushProviders(null);
  });

  async function start() {
    const made = await setup();
    prismaMock.parentPushToken.findMany.mockImplementation(async ({ where }: { where: { parentId: string; sessionVersion: { gte: number } } }) =>
      phones.filter((phone) => phone.parentId === where.parentId && phone.sessionVersion >= where.sessionVersion.gte));
    prismaMock.parentPushToken.deleteMany.mockImplementation(async ({ where }: { where: { parentId?: string; id?: string } }) => {
      const before = phones.length;
      phones = phones.filter((phone) => (where.id ? phone.id !== where.id : phone.parentId !== where.parentId));
      return { count: before - phones.length };
    });
    prismaMock.parentConsentEvent.findFirst.mockResolvedValue({ locale: "en" });
    return made;
  }
  const signer = (app: Awaited<ReturnType<typeof setup>>["app"]) => cancelTokenSigner((payload) => app.jwt.sign(payload));

  it("P1: the start reaches the parent's own phone, although it is off the list by then; later stages only the co-parent", async () => {
    const { app } = await start();
    await reachWindow(app);
    await settleResetNotices();
    expect(phones.some((phone) => phone.parentId === "parent-1")).toBe(false);
    expect(pushes.map((p) => p.token).sort()).toEqual(["co-phone", "own-phone"]);
    expect(pushes.find((p) => p.token === "own-phone")!.message.body).toBe(OWN);

    const end = resets[0].windowEndsAt!.getTime();
    await sendDueResetNotices(signer(app), new Date(end - 48 * HOUR), quiet as never);
    await settleResetNotices();
    expect(pushes).toHaveLength(2);
    // Even if a phone of that parent were on the list again, it isn't told what the other parents are.
    phones.push({ id: "t5", parentId: "parent-1", token: "own-new-phone", sessionVersion: 1 });
    Object.assign(subject(), { sessionVersion: 1 });
    await sendDueResetNotices(signer(app), new Date(end - HOUR), quiet as never);
    await settleResetNotices();
    expect(pushes.slice(2).map((p) => [p.token, p.message.body])).toEqual([
      ["co-phone", "A parent's two-step verification can be reset soon. Check your email."],
    ]);
    await app.close();
  });

  it("P2: a push service that hangs holds up neither the answer, nor the sign-out, nor the emails", async () => {
    const sent: string[] = [];
    setEmailSender({ name: "test", send: async (message) => {
      sent.push(message.to);
      return { ok: true };
    } });
    let release!: (result: PushResult) => void;
    const hanging = new Promise<PushResult>((resolve) => { release = resolve; });
    push = () => hanging;
    const { app } = await start();
    await reachWindow(app);
    expect(resets[0].state).toBe("witness_passed");
    expect(phones.some((phone) => phone.parentId === "parent-1")).toBe(false);
    await vi.waitFor(() => expect(sent).toEqual([SUBJECT_EMAIL, SUBJECT_EMAIL, CO_PARENT_EMAIL]));
    release({ ok: true });
    await settleResetNotices();
    await app.close();
  });

  it("P3: a request that was cancelled while the witness was passing sends no push", async () => {
    const { app } = await start();
    const { requestId, code } = await reachMailboxStep(app);
    const read = prismaMock.parentPushToken.findMany.getMockImplementation()!;
    prismaMock.parentPushToken.findMany.mockImplementation(async (args: never) => {
      resets[0].state = "cancelled_by_link";
      return read(args);
    });
    await witness(app, requestId, code!);
    await settleResetNotices();
    expect(pushes).toEqual([]);
    await app.close();
  });

  it("P4: the phone shows the text by itself, and it holds no name, address, link or code", async () => {
    const { app } = await start();
    await reachWindow(app);
    await settleResetNotices();
    expect(pushes).toHaveLength(2);
    for (const { token, message } of pushes) {
      const text = JSON.stringify(message);
      for (const secret of ["Subject", "Co Parent", "@", "http", resets[0].id]) expect(text).not.toContain(secret);
      expect(text).not.toMatch(/\d/);
      const wire = FcmProvider.buildMessage(token, message).message as { notification?: { title?: string; body?: string } };
      expect(wire.notification).toEqual({ title: "Two-step verification", body: message.body });
    }
    await app.close();
  });

  it("P5: a failed push changes nothing; the other parent gets it later, the parent's own phone doesn't", async () => {
    push = async () => ({ ok: false, invalidToken: false, reason: "HTTP 503" });
    const { app } = await start();
    await reachWindow(app);
    await settleResetNotices();
    expect(resets[0].state).toBe("witness_passed");
    pushes = [];
    push = async () => ({ ok: true });
    await sendDueResetNotices(signer(app), new Date(resets[0].windowEndsAt!.getTime() - 48 * HOUR), quiet as never);
    await settleResetNotices();
    expect(pushes.map((p) => p.token)).toEqual(["co-phone"]);
    await app.close();
  });
});
