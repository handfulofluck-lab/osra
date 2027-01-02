import { vi } from "vitest";
import Fastify, { type FastifyInstance } from "fastify";
import fastifyJwt from "@fastify/jwt";
import { registerErrorHandler } from "../src/lib/errorHandler.js";

/** Proxy-based auto-mock: every property access returns a stable vi.fn(). */
const allMocks: Array<ReturnType<typeof vi.fn>> = [];

function autoMockModel(): Record<string, ReturnType<typeof vi.fn>> {
  const fns = new Map<string, ReturnType<typeof vi.fn>>();
  return new Proxy({}, {
    get(_target, prop: string) {
      if (!fns.has(prop)) {
        const fn = vi.fn();
        fns.set(prop, fn);
        allMocks.push(fn);
      }
      return fns.get(prop)!;
    },
  }) as Record<string, ReturnType<typeof vi.fn>>;
}

/** Every model the mocked client has; a test that must prove "no write" walks this list. */
export const MOCKED_MODELS = [
  "family",
  "parent",
  "revokedToken",
  "parentMfaRecoveryCode",
  "mfaResetRequest",
  "phoneVerificationChallenge",
  "child",
  "device",
  "ruleSet",
  "geofence",
  "alert",
  "helpRequest",
  "accessRequestResolution",
  "consentRecord",
  "usChildConsent",
  // ADR-0059 D2 / #846 step 2: the adult's consent rows.
  "parentConsentEvent",
  "locationPing",
  "activityEvent",
  "socialEvent",
  "socialEventFeedback",
  // #1531: what a "Not concerning" vote mutes.
  "socialSenderMute",
  "trainingFeedbackSample",
  "trainingBatchRun",
  "stagingScanOutcome",
  "digestPrefs",
  "digestRecipient",
  "digestSend",
  "familyInvite",
  "familyPurchase",
  "refundedPurchase",
  "unansweredRefund",
  "replacedPurchase",
  "servicePause",
  "pauseWarning",
  "familyCharge",
  "parentPushToken",
  "deviceCommand",
  "childInternetOperation",
  "deviceApp",
  "pairingDecision",
  "childBirthYearChange",
  "installRequest",
  "appUsageDaily",
  "appUsageLocalDaily",
  "usageTelemetryWindow",
  "webVisit",
  "activityEventReceipt",
  "activityGapCounter",
  "pinOpening",
  "computerZone",
  "computerZoneAnswer",
  "socialLineSeen",
  "alertSummarySkip",
  "accountDeletionToken",
  "familyDeletionRequest",
  "restoreRecordState",
  "emailVerificationToken",
  // Issue #890: per-family, per-day scan counters.
  "aiScanUsage",
] as const;

/** Build the mocked PrismaClient shape used by all route tests. */
function makePrismaMock() {
  const root: Record<string, unknown> = {
    $transaction: vi.fn(),
    $queryRaw: vi.fn(async () => [{}]),
    $executeRaw: vi.fn(async () => 0),
  };
  allMocks.push(root.$transaction as ReturnType<typeof vi.fn>);
  allMocks.push(root.$queryRaw as ReturnType<typeof vi.fn>);
  allMocks.push(root.$executeRaw as ReturnType<typeof vi.fn>);
  for (const model of MOCKED_MODELS) {
    root[model] = autoMockModel();
  }
  const mock = root as unknown as {
    [k: string]: Record<string, ReturnType<typeof vi.fn>>;
  } & { $transaction: ReturnType<typeof vi.fn>; $queryRaw: ReturnType<typeof vi.fn>; $executeRaw: ReturnType<typeof vi.fn> };
  // Default: run callback transactions against the mock itself, resolve promise arrays.
  mock.$transaction.mockImplementation((arg: unknown) =>
    typeof arg === "function"
      ? (arg as (tx: unknown) => unknown)(mock)
      : Promise.all(arg as Promise<unknown>[]),
  );
  // #1531: scans now ask whether the sender is muted; the default answer is "no mute" so every
  // existing social test keeps its behaviour without wiring this model itself.
  mock.socialSenderMute.findMany.mockResolvedValue([]);
  // #1729: retention and telemetry window guards default to empty/zero so existing tests stay isolated.
  mock.usageTelemetryWindow.deleteMany.mockResolvedValue({ count: 0 });
  mock.helpRequest.deleteMany.mockResolvedValue({ count: 0 });
  mock.familyCharge.findMany.mockResolvedValue([]);
  return mock;
}

/** Mocked PrismaClient; wire it in test files with vi.mock("../src/db.js", () => ({ prisma: prismaMock })). */
export const prismaMock = makePrismaMock();

/**
 * ADR-0059 D3: the consent block `POST /v1/auth/register` now requires, exactly as the parent app sends it
 * (`apps/parent-app/lib/providers/auth_provider.dart`). Shared so a new register row cannot forget it and
 * fail for the wrong reason.
 */
export const SIGNUP_CONSENTS = { termsPrivacy: true, textVersion: "signup-v1", locale: "en" } as const;

/**
 * Emulate `SESSION_VERSION_FLOOR_SCRIPT` and `SESSION_VERSION_CLEANUP_BELOW_FLOOR_SCRIPT` against a
 * `MockRedis` instance by delegating through its `get` / `set` / `incrby` / `del` mocks (matching the
 * `multi()` pattern below). Real-Redis Lua execution is covered separately in `session-version-redis.test.ts`.
 */
export function evalSessionVersionScript(
  redis: Pick<MockRedis, "get" | "set" | "incrby" | "del">,
  script: unknown,
  key: unknown,
  floorArg: unknown,
  allowCreateArg?: unknown,
): Promise<unknown> | undefined {
  if (typeof script !== "string") return undefined;
  const k = String(key ?? "");
  // #894, `lib/pendingAuthenticator.ts`: every mock of `eval` comes through here.
  if (script.startsWith("-- osra:take-pending-authenticator\n")) {
    return (async () => ((await redis.get(k)) === floorArg ? redis.del(k) : 0))();
  }
  if (script.startsWith("-- osra:take-proof-attempt\n")) return redis.incrby(k, 1);
  if (script.startsWith("-- osra:return-proof-attempt\n")) return redis.incrby(k, -1);
  const floor = Number(floorArg ?? 0);
  if (script.startsWith("-- osra:session-version-floor\n")) {
    const allowCreate = allowCreateArg === undefined ? true : String(allowCreateArg) === "1";
    return (async () => {
      const cur = await redis.get(k);
      if (cur === "deleted") return "deleted";
      if (cur === null) {
        if (!allowCreate) return "__MISS__";
        if (floor === 0) {
          await redis.set(k, "0");
          return "0";
        }
        return String(await redis.incrby(k, floor));
      }
      const n = Number(cur);
      if (!Number.isFinite(n) || cur !== String(Math.floor(n)) || n < 0) {
        await redis.set(k, String(floor));
        return String(floor);
      }
      const curFloor = Math.floor(n);
      if (curFloor < floor) {
        return String(await redis.incrby(k, floor - curFloor));
      }
      return cur;
    })();
  }
  if (script.startsWith("-- osra:session-version-cleanup-below-floor\n")) {
    return (async () => {
      const cur = await redis.get(k);
      if (cur === null || cur === "deleted") return 0;
      const n = Number(cur);
      if (!Number.isFinite(n) || cur !== String(Math.floor(n)) || n < floor) {
        return redis.del(k);
      }
      return 0;
    })();
  }
  return undefined;
}

/** In-memory stand-in for ioredis so no live Redis is needed. */
export class MockRedis {
  static instances: MockRedis[] = [];
  publish = vi.fn(async (_channel: string, _message: string) => 1);
  ping = vi.fn(async () => "PONG");
  psubscribe = vi.fn(async (_pattern: string) => undefined);
  on = vi.fn();
  get = vi.fn(async (_key: string) => null as string | null);
  /**
   * The shared test server runs Redis 5.0.14, which has no GETDEL: calling it is an error there, and
   * this mock says so instead of pretending. Production code must use the Lua GET+DEL consume
   * (devices.ts:217, auth.ts /reset/confirm) and tests mock `eval` for the same job.
   */
  getdel = vi.fn(async (_key: string): Promise<string | null> => {
    throw new Error("ERR unknown command 'getdel'");
  });
  set = vi.fn(async (..._args: unknown[]): Promise<string | null> => "OK");
  quit = vi.fn(async () => "OK");
  lpush = vi.fn(async (_key: string, _value: string) => 1);
  ltrim = vi.fn(async (..._args: unknown[]) => "OK");
  eval = vi.fn(async (...args: unknown[]) => {
    const sv = evalSessionVersionScript(this, args[0], args[2], args[3], args[4]);
    return sv !== undefined ? sv : (null as unknown);
  });
  lrange = vi.fn(async (_key: string, _start: number, _stop: number) => [] as string[]);
  del = vi.fn(async (..._keys: string[]) => 0);
  sadd = vi.fn(async (_key: string, ..._members: string[]) => 1);
  srem = vi.fn(async (..._args: unknown[]) => 1);
  smembers = vi.fn(async (_key: string) => [] as string[]);
  incrby = vi.fn(async (_key: string, _increment: number) => 1);
  expire = vi.fn(async (_key: string, _seconds: number) => 1);
  /** Hash storage for the idle-request counters (roadmap 5.8) and anything else that counts in a hash. */
  readonly hashes = new Map<string, Record<string, string>>();
  hincrby = vi.fn(async (key: string, field: string, increment: number) => {
    const hash = this.hashes.get(key) ?? {};
    hash[field] = String(Number(hash[field] ?? 0) + increment);
    this.hashes.set(key, hash);
    return Number(hash[field]);
  });
  hset = vi.fn(async (key: string, field: string, value: string) => {
    this.hashes.set(key, { ...this.hashes.get(key), [field]: value });
    return 1;
  });
  hdel = vi.fn(async (key: string, field: string) => {
    const hash = this.hashes.get(key);
    if (!hash || !(field in hash)) return 0;
    delete hash[field];
    return 1;
  });
  hgetall = vi.fn(async (key: string) => this.hashes.get(key) ?? {});
  /**
   * A MULTI that behaves like the one `recordDeviceRequest` uses: `multi().hincrby(...).expire(...).exec()`
   * queues both commands and applies them on `exec`, in order, through the same `hincrby`/`expire` mocks. A
   * fake inside the test would assert the fake; this one means a broken chain (a missing `exec`, a dropped
   * `expire`) actually fails the test.
   */
  multi = vi.fn(() => {
    const queued: Array<() => Promise<unknown>> = [];
    const chain = {
      hincrby: (key: string, field: string, increment: number) => {
        queued.push(() => this.hincrby(key, field, increment));
        return chain;
      },
      expire: (key: string, seconds: number) => {
        queued.push(() => this.expire(key, seconds));
        return chain;
      },
      exec: async () => Promise.all(queued.map((run) => run())),
    };
    return chain;
  });
  /** Seed a hash as if a previous process had written it. */
  seedHash(key: string, values: Record<string, string>): void {
    this.hashes.set(key, { ...values });
  }
  constructor() {
    MockRedis.instances.push(this);
  }
}

/**
 * Build a Fastify instance with jwt + the given route plugin mounted at prefix, and the production
 * error handler installed, so a route's status is what the server would send (a rethrow through the
 * handler is a 400 for anything Prisma-shaped, which is exactly what #167 had to stop doing).
 *
 * `opts.sessionGuard` mounts the production global auth gate (`middleware/sessionGuard.ts`, the
 * preHandler `server.ts` installs) for an app whose routes are registered after it. Without it a
 * test exercises a route without the gate in front of it, which is how the device-revocation rule
 * came to be tested only through the one router that re-implemented it (ADR-0032). The import is
 * dynamic so the files that never ask for the guard still do not load `src/db.ts`.
 *
 * `opts.pairedAtHook` mounts `middleware/pairedAt.ts`, the `onResponse` hook that clears a device's
 * pending state (#790) — the same pair `server.ts` registers, for the tests that assert what a device
 * request does to its own row.
 */
export async function buildApp(
  routes: (app: FastifyInstance) => Promise<void>,
  prefix: string,
  opts: { sessionGuard?: boolean; pairedAtHook?: boolean } = {},
): Promise<FastifyInstance> {
  const app = Fastify({ logger: false });
  await app.register(fastifyJwt, { secret: "test-secret" });
  registerErrorHandler(app);
  if (opts.sessionGuard) {
    const { sessionGuardHook } = await import("../src/middleware/sessionGuard.js");
    app.addHook("preHandler", sessionGuardHook);
  }
  if (opts.pairedAtHook) {
    const { registerPairedAtHook } = await import("../src/middleware/pairedAt.js");
    registerPairedAtHook(app);
  }
  await app.register(routes, { prefix });
  await app.ready();
  return app;
}

/** Sign a parent JWT and return an authorization header. */
export function authHeader(app: FastifyInstance, familyId = "fam-1", sub = "parent-1") {
  const token = app.jwt.sign({ sub, familyId, role: "parent" });
  return { authorization: `Bearer ${token}` };
}

/** Sign a device JWT (spec §14.1 claims) and return an authorization header. */
export function deviceHeader(
  app: FastifyInstance,
  claims = { deviceId: "dev-1", childId: "child-1", familyId: "fam-1" },
) {
  const token = app.jwt.sign({ sub: claims.deviceId, ...claims, role: "device" });
  return { authorization: `Bearer ${token}` };
}

/** Reset all prisma mock call history and implementations. */
export function resetPrismaMock(): void {
  for (const fn of allMocks) fn.mockReset();
  prismaMock.$transaction.mockImplementation((arg: unknown) =>
    typeof arg === "function"
      ? (arg as (tx: unknown) => unknown)(prismaMock)
      : Promise.all(arg as Promise<unknown>[]),
  );
  // #1531: after a reset the scan asks "is this sender muted?"; "no mute" is the pre-#1531 behaviour.
  prismaMock.socialSenderMute.findMany.mockResolvedValue([]);
  prismaMock.usageTelemetryWindow.deleteMany.mockResolvedValue({ count: 0 });
  prismaMock.helpRequest.deleteMany.mockResolvedValue({ count: 0 });
  prismaMock.familyCharge.findMany.mockResolvedValue([]);
  // Default caller for tests: `authHeader()` signs as parent-1 of fam-1, an owner (ADR-0014 role gates).
  prismaMock.parent.findUnique.mockResolvedValue({
    id: "parent-1", familyId: "fam-1", email: "parent-1@example.com", displayName: "Parent One",
    role: "owner", permissions: [], passwordHash: "argon2$stub", mfaEnabled: false, mfaSecret: null,
    // ADR-0051: the default caller has confirmed its address, so verified-mail gates pass unless a test says otherwise.
    emailVerifiedAt: new Date(0), emailVerificationRequiredAt: null,
  });
  // Default active consent for tests: non-revoked, non-expired, US jurisdiction.
  prismaMock.consentRecord.findFirst.mockResolvedValue({
    id: "consent-default",
    childId: "child-1",
    parentId: "parent-1",
    method: "sms_plus",
    jurisdiction: "US",
    grantedAt: new Date(),
    expiresAt: null,
    revokedAt: null,
    thirdPartySharing: false,
  });
  prismaMock.consentRecord.findMany.mockResolvedValue([{
    id: "consent-default",
    childId: "child-1",
    parentId: "parent-1",
    method: "sms_plus",
    jurisdiction: "US",
    // Long ago, so protection has been running for longer than any silence window.
    grantedAt: new Date("2026-01-01T00:00:00.000Z"),
    expiresAt: null,
    revokedAt: null,
    thirdPartySharing: false,
  }]);
  prismaMock.consentRecord.updateMany.mockResolvedValue({ count: 1 });
  prismaMock.alert.findMany.mockResolvedValue([]);
  // Child-scoped fan-outs (rules_updated, consent_revoked) iterate the child's devices.
  prismaMock.device.findMany.mockResolvedValue([]);
  prismaMock.childInternetOperation.findUnique.mockResolvedValue(null);
  prismaMock.locationPing.findMany.mockResolvedValue([]);
  // An upload writes its positions in one statement and gets the rows back.
  // Nothing of this upload is stored yet, so no item counts as sent again.
  prismaMock.locationPing.findMany.mockResolvedValue([]);
  prismaMock.activityEvent.findMany.mockResolvedValue([]);
  prismaMock.locationPing.createManyAndReturn.mockImplementation(async ({ data }: { data: unknown[] }) =>
    data.map((row, index) => ({ id: `ping-${index + 1}`, ...(row as object) })));
  prismaMock.deviceCommand.createManyAndReturn.mockResolvedValue([]);
  // Phase 2a: alert push fan-out reads parents + tokens; default to none so route tests stay quiet.
  prismaMock.parent.findMany.mockResolvedValue([]);
  // ADR-0032: the durable revocation records. A parent with no row and no logout has nothing to
  // restore, which is what almost every route test means; the tests that care set these explicitly.
  prismaMock.revokedToken.findMany.mockResolvedValue([]);
  prismaMock.revokedToken.deleteMany.mockResolvedValue({ count: 0 });
  prismaMock.parentPushToken.findMany.mockResolvedValue([]);
  prismaMock.parentPushToken.deleteMany.mockResolvedValue({ count: 0 });
  // Phase 2b: commands are rows. Default create echoes a pending row so enqueue callers work.
  prismaMock.deviceCommand.findFirst.mockResolvedValue(null);
  prismaMock.deviceCommand.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
    id: `cmd-${Math.random().toString(36).slice(2, 8)}`,
    status: "pending",
    attempts: 0,
    createdAt: new Date(),
    deliveredAt: null,
    ackedAt: null,
    result: null,
    ...data,
  }));
  prismaMock.deviceCommand.updateMany.mockResolvedValue({ count: 0 });
  prismaMock.$queryRaw.mockResolvedValue([{}]);
  prismaMock.$executeRaw.mockResolvedValue(0);
  prismaMock.family.findUnique.mockResolvedValue({
    id: "fam-1",
    name: "Demo Family",
    region: "US",
  });
}

/** The counting half of @fastify/rate-limit's Redis store script (INCR, then PEXPIRE a new key). */
export class FakeRateLimitRedis {
  readonly counts = new Map<string, number>();
  down = false;
  defineCommand(): void {
    /* the store defines `rateLimit` only when it is missing; this class supplies it */
  }
  rateLimit(
    key: string,
    timeWindow: number,
    _max: number,
    _ban: number,
    _continueExceeding: boolean,
    cb: (err: Error | null, res: [number, number, boolean] | null) => void,
  ): void {
    if (this.down) {
      // What ioredis raises once `maxRetriesPerRequest` (2, src/redis.ts) is spent on a dead connection.
      const err = new Error("Reached the max retries per request limit (which is 2).");
      err.name = "MaxRetriesPerRequestError";
      return cb(err, null);
    }
    const current = (this.counts.get(key) ?? 0) + 1;
    this.counts.set(key, current);
    cb(null, [current, timeWindow, false]);
  }
}
