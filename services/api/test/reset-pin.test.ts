import { readFileSync } from "node:fs";
import { Writable } from "node:stream";
import Fastify from "fastify";
import fastifyJwt from "@fastify/jwt";
import argon2 from "argon2";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { prismaMock, resetPrismaMock, buildApp, authHeader, deviceHeader, type MockRedis } from "./helpers.js";

vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/redis.js", async () => {
  const { MockRedis } = await import("./helpers.js");
  const redis = new MockRedis();
  return {
    getRedis: () => redis,
    publishJson: vi.fn(async () => undefined),
    setJson: vi.fn(async () => undefined),
    getJson: vi.fn(async () => null),
    setJsonNx: vi.fn(async () => true),
  };
});
vi.mock("argon2", () => ({
  default: { verify: vi.fn(async () => true), hash: vi.fn(async () => "argon2$stub") },
}));
vi.mock("../src/lib/mfaVerify.js", () => ({ verifyTotpFresh: vi.fn(async () => false) }));
vi.mock("../src/lib/alerts.js", () => ({ raiseAlertOnce: vi.fn(async () => ({ alert: { id: "al-1" }, deduplicated: false })) }));

import { authRoutes } from "../src/routes/auth.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { getRedis, publishJson } from "../src/redis.js";
import { raiseAlertOnce } from "../src/lib/alerts.js";
import { verifyTotpFresh } from "../src/lib/mfaVerify.js";
import {
  RESET_PIN_MAX_PER_HOUR,
  ackDeviceCommand,
  claimDeviceCommand,
  claimPendingCommands,
  commandReceipt,
  enqueueResetPin,
  listDeviceCommands,
  peekPendingCommands,
  ttlFor,
} from "../src/lib/deviceCommands.js";
import { CAPABILITIES_MAX_AGE_MS, parseCapabilities, resetPinRefusal, setupFor } from "../src/lib/capabilities.js";
import { runMfaResetExpiry } from "../src/jobs/mfaResetExpiry.js";
import { registerErrorHandler } from "../src/lib/errorHandler.js";
import { encryptSecret } from "../src/lib/secretVault.js";
import { LOGGER_SERIALIZERS } from "../src/lib/logRedaction.js";
import { REDACT_PATHS } from "../src/lib/requestLog.js";
import { SECURITY_CHANGE_COOLDOWN_MS, recentSecurityChange } from "../src/lib/securityChange.js";
import { levelFor, NotificationLevelsWriteSchema } from "../src/lib/notificationLevels.js";
import {
  PARENT_PIN_KDF,
  hashParentPin,
  isPrehashedParentPin,
  normalizePinDigits,
  parentPinValidationError,
  verifyParentPinForTest,
} from "../src/lib/parentPin.js";

/**
 * #1108 / #894: reset the child's PIN from the parent app. P1–P10 are the threat model's properties
 * (#894, 7593688314); "condition N" is Ahmed's R3 ruling (#1108, 7151514667).
 */

const PIN = "4729";
const PASSWORD = "correct horse battery staple";
const HASH = "pbkdf2$120000$AAECAwQFBgcICQoLDA0ODw==$Zz5BjmcTJWsWodarg1ATvRcZTtRsaDM8dnrc7YvWMjo=";
const MINUTE = 60_000;

function report(features: Record<string, string> = { lock_screen: "ready", reset_pin: "ready" }, flavour = "full") {
  return { client: { app: "child-android", version: "0.4.0", build: 40, flavour }, grants: {}, features };
}

function deviceRow(over: Record<string, unknown> = {}) {
  return {
    id: "dev-1",
    childId: "child-1",
    platform: "android",
    model: "Galaxy Z Flip4",
    pairedAt: new Date(Date.now() - 24 * 60 * MINUTE),
    protectionRemovedReason: null,
    capabilities: report(),
    capabilitiesReportedAt: new Date(Date.now() - 2 * MINUTE),
    child: { id: "child-1", familyId: "fam-1", displayName: "Sara" },
    ...over,
  };
}

const PARENT = {
  id: "parent-1",
  familyId: "fam-1",
  displayName: "Karim",
  role: "owner",
  passwordHash: "argon2$x",
  mfaEnabled: false,
  mfaSecret: null,
  permissions: [],
  lastSecurityChangeAt: null,
};

type Call = [Record<string, any>];
const created = () => prismaMock.deviceCommand.create.mock.calls.map((c: unknown[]) => (c as Call)[0].data);
const updates = () => prismaMock.deviceCommand.updateMany.mock.calls.map((c: unknown[]) => (c as Call)[0]);
const sqlCalls = (m: { mock: { calls: unknown[][] } }) => m.mock.calls.map((c) => (c[0] as string[]).join("?"));

function prime(device: Record<string, unknown> = deviceRow(), parent: Record<string, unknown> = PARENT) {
  prismaMock.device.findUnique.mockResolvedValue(device);
  prismaMock.parent.findUnique.mockResolvedValue(parent);
  prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "c-1", childId: "child-1", grantedAt: new Date(), revokedAt: null });
  prismaMock.deviceCommand.findMany.mockResolvedValue([]);
  prismaMock.deviceCommand.updateMany.mockResolvedValue({ count: 0 });
  prismaMock.deviceCommand.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
    id: "cmd-pin-1",
    status: "pending",
    attempts: 0,
    createdAt: new Date(),
    ...data,
  }));
}

type App = Awaited<ReturnType<typeof buildApp>>;
const open = () => buildApp(deviceRoutes, "/v1/devices");
const post = (app: App, payload: Record<string, unknown> = { pin: PIN, password: PASSWORD }, headers = authHeader(app)) =>
  app.inject({ method: "POST", url: "/v1/devices/dev-1/reset-pin", headers, payload });

beforeEach(() => {
  resetPrismaMock();
  vi.mocked(publishJson).mockClear();
  vi.mocked(raiseAlertOnce).mockReset();
  vi.mocked(raiseAlertOnce).mockResolvedValue({ alert: { id: "al-1" }, deduplicated: false } as never);
  vi.mocked(argon2.verify).mockReset();
  vi.mocked(argon2.verify).mockResolvedValue(true);
  vi.mocked(verifyTotpFresh).mockResolvedValue(false);
});

describe("the API's KDF is the phone's (shared vectors, condition 3)", () => {
  const rows = readFileSync(new URL("../../../docs/test-vectors/parent-pin.tsv", import.meta.url), "utf8")
    .split("\n")
    .filter((l) => l && !l.startsWith("#"))
    .map((l) => l.split("\t").map((c) => (c === "<empty>" ? "" : c)));

  it("refuses and accepts exactly the PINs the phone does", () => {
    const validate = rows.filter((r) => r[0] === "validate");
    expect(validate.length).toBeGreaterThan(10);
    for (const [, pin, want] of validate) expect(parentPinValidationError(pin)).toBe(want === "ok" ? null : want);
  });

  it("reads every stored hash in the vectors the way the phone does", async () => {
    const verify = rows.filter((r) => r[0] === "verify");
    expect(verify.length).toBeGreaterThan(4);
    for (const [, pin, stored, want] of verify) expect(await verifyParentPinForTest(pin, stored)).toBe(want === "true");
  });

  it("writes the phone's format with a fresh 16-byte salt and the shared iteration count", async () => {
    const a = await hashParentPin(PIN);
    const b = await hashParentPin(PIN);
    expect(a).not.toBe(b);
    for (const h of [a, b]) {
      expect(isPrehashedParentPin(h)).toBe(true);
      const [, iterations, salt, key] = h.split("$");
      expect(Number(iterations)).toBe(PARENT_PIN_KDF.iterations);
      expect(Buffer.from(salt, "base64")).toHaveLength(16);
      expect(Buffer.from(key, "base64")).toHaveLength(32);
      expect(await verifyParentPinForTest(PIN, h)).toBe(true);
      expect(await verifyParentPinForTest("4728", h)).toBe(false);
    }
  });

  it("hashes an Arabic-keyboard PIN as the same PIN (#771)", async () => {
    expect(normalizePinDigits("٤٧۲۹")).toBe("4729");
    expect(await verifyParentPinForTest(PIN, await hashParentPin("٤٧٢٩"))).toBe(true);
  });

  it("matches the known vector byte for byte for a fixed salt", async () => {
    const salt = Buffer.from("AAECAwQFBgcICQoLDA0ODw==", "base64");
    expect(await hashParentPin(PIN, salt)).toBe("pbkdf2$120000$AAECAwQFBgcICQoLDA0ODw==$Zz5BjmcTJWsWodarg1ATvRcZTtRsaDM8dnrc7YvWMjo=");
  });
});

describe("the device must be known to support it, before anything is queued", () => {
  const now = Date.parse("2026-12-23T10:00:00Z");
  const base = { platform: "android", pairedAt: new Date(now - 60 * MINUTE), capabilities: report() as unknown, capabilitiesReportedAt: new Date(now - MINUTE) as Date | null };

  it("allows only a fresh Android report that says ready, in both editions", () => {
    expect(resetPinRefusal(base, now)).toBeNull();
    expect(resetPinRefusal({ ...base, capabilities: report({ reset_pin: "ready" }, "play") }, now)).toBeNull();
  });

  it.each(["degraded", "unavailable", "not_supported"])("a fresh %s is not supported", (state) => {
    expect(resetPinRefusal({ ...base, capabilities: report({ reset_pin: state }) }, now)).toBe("command_not_supported");
  });

  it("an older build's fresh report, without the key, is not supported", () => {
    expect(resetPinRefusal({ ...base, capabilities: report({ lock_screen: "ready" }) }, now)).toBe("command_not_supported");
  });

  // Mutant: treat a missing key as unsupported whatever the report's origin.
  it("a phone that has sent only its pairing report is unknown, not unsupported", () => {
    const claimed = { ...base, capabilities: report({ lock_screen: "ready" }), pairedAt: new Date(now), capabilitiesReportedAt: new Date(now - MINUTE) };
    expect(resetPinRefusal(claimed, now)).toBe("capability_unknown");
  });

  // Mutant: `>` instead of `>=` at the age limit.
  it("a missing, unreadable or 20-minute-old report is unknown", () => {
    expect(resetPinRefusal({ ...base, capabilitiesReportedAt: null }, now)).toBe("capability_unknown");
    expect(resetPinRefusal({ ...base, capabilities: { junk: true } }, now)).toBe("capability_unknown");
    expect(resetPinRefusal({ ...base, capabilitiesReportedAt: new Date(now - CAPABILITIES_MAX_AGE_MS) }, now)).toBe("capability_unknown");
    expect(resetPinRefusal({ ...base, capabilitiesReportedAt: new Date(now - CAPABILITIES_MAX_AGE_MS + 1) }, now)).toBeNull();
  });

  describe("an iPhone, which reports only when its app is opened", () => {
    const iosReport = (features: Record<string, string>) => ({
      client: { app: "child-ios", version: "0.2.0", build: 200, flavour: "appstore" }, grants: {}, features,
    });
    const old = new Date(now - 30 * 60 * MINUTE);
    const ios = {
      platform: "ios", pairedAt: new Date(now - 60 * 60 * MINUTE),
      capabilities: iosReport({ reset_pin: "ready" }) as unknown, capabilitiesReportedAt: old as Date | null,
    };

    it("is allowed by its own ready report, fresh or old", () => {
      expect(parseCapabilities(ios.capabilities, "ios").ok).toBe(true);
      expect(resetPinRefusal(ios, now)).toBeNull();
      expect(resetPinRefusal({ ...ios, capabilitiesReportedAt: new Date(now - MINUTE) }, now)).toBeNull();
    });

    it("is unknown without a report, or with one from before this pairing", () => {
      expect(resetPinRefusal({ ...ios, capabilitiesReportedAt: null }, now)).toBe("capability_unknown");
      expect(resetPinRefusal({ ...ios, pairedAt: null }, now)).toBe("capability_unknown");
      expect(resetPinRefusal({ ...ios, pairedAt: old }, now)).toBe("capability_unknown");
      expect(resetPinRefusal({ ...ios, pairedAt: new Date(old.getTime() - 1) }, now)).toBeNull();
    });

    it("an older build is not supported while its report is fresh, and unknown after that", () => {
      const older = { ...ios, capabilities: iosReport({ lock_screen: "ready" }) };
      expect(resetPinRefusal({ ...older, capabilitiesReportedAt: new Date(now - MINUTE) }, now)).toBe("command_not_supported");
      expect(resetPinRefusal(older, now)).toBe("capability_unknown");
    });

    it("needs the iPhone app's report, and an Android phone needs its own", () => {
      expect(resetPinRefusal({ ...ios, capabilities: report() }, now)).toBe("command_not_supported");
      expect(resetPinRefusal({ ...base, capabilities: iosReport({ reset_pin: "ready" }) }, now)).toBe("command_not_supported");
    });
  });

  it.each(["windows", "macos"])("%s is not supported even with no fresh report", (platform) => {
    expect(resetPinRefusal({ ...base, platform, capabilitiesReportedAt: null }, now)).toBe("command_not_supported");
  });

  it("is not shown among the phone's protections, where an older Parent app would print its raw name", () => {
    const setup = setupFor({ capabilities: report(), capabilitiesReportedAt: new Date() });
    expect(setup.features).toHaveProperty("lock_screen");
    expect(setup.features).not.toHaveProperty("reset_pin");
  });

  it("the report parser takes the key, and still refuses one it does not know", () => {
    expect(parseCapabilities(report(), "android").ok).toBe(true);
    expect(parseCapabilities(report({ reset_pin_v2: "ready" }), "android").ok).toBe(false);
  });

  it.each([
    ["a Windows computer", { platform: "windows" }, "command_not_supported"],
    ["an iPhone that has not reported yet", { platform: "ios", capabilitiesReportedAt: null }, "capability_unknown"],
    ["an older Android build", { capabilities: report({ lock_screen: "ready" }) }, "command_not_supported"],
    ["a stale report", { capabilitiesReportedAt: new Date(Date.now() - 21 * MINUTE) }, "capability_unknown"],
  ])("the route refuses %s with 409: no hash, no row, no alert, no password check", async (_name, over, error) => {
    const app = await open();
    prime(deviceRow(over));
    const res = await post(app);
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error });
    expect(created()).toHaveLength(0);
    expect(updates()).toHaveLength(0);
    expect(argon2.verify).not.toHaveBeenCalled();
    expect(raiseAlertOnce).not.toHaveBeenCalled();
    await app.close();
  });
});

describe("POST /v1/devices/:id/reset-pin", () => {
  it("queues one row holding only the hash, for 15 minutes, and returns no payload (P3, P4)", async () => {
    const app = await open();
    prime();
    const res = await post(app);
    expect(res.statusCode).toBe(202);
    expect(res.json()).toEqual({ command: { id: "cmd-pin-1", status: "pending", expiresAt: expect.any(String) } });
    const [row] = created();
    expect(row).toMatchObject({ deviceId: "dev-1", type: "reset_pin", requestedBy: "parent-1" });
    expect(Object.keys(row.payload)).toEqual(["pinHash"]);
    expect(isPrehashedParentPin(row.payload.pinHash)).toBe(true);
    expect(await verifyParentPinForTest(PIN, row.payload.pinHash)).toBe(true);
    expect(ttlFor("reset_pin")).toBe(15 * 60);
    expect(row.expiresAt.getTime() - row.createdAt.getTime()).toBe(15 * MINUTE);
    await app.close();
  });

  it.each([["1234", "pin_weak"], ["7777", "pin_weak"], ["472", "pin_too_short"], ["47a9", "pin_not_digits"], ["472947294", "pin_too_long"]])(
    "refuses %s with a code, never the PIN",
    async (pin, error) => {
      const app = await open();
      prime();
      const res = await post(app, { pin, password: PASSWORD });
      expect(res.statusCode).toBe(400);
      expect(res.json()).toEqual({ error });
      expect(created()).toHaveLength(0);
      await app.close();
    },
  );

  it("refuses extra fields, so a parent cannot hand over a hash of their own, and echoes nothing", async () => {
    const app = await open();
    prime();
    const res = await post(app, { pin: PIN, password: PASSWORD, pinHash: HASH });
    expect(res.statusCode).toBe(400);
    expect(res.json()).toEqual({ error: "invalid_body" });
    await app.close();
  });

  it("is refused for a device token, another family and a guardian without the devices permission (P1, P10)", async () => {
    const app = await open();
    prime();
    const asDevice = await app.inject({ method: "POST", url: "/v1/devices/dev-1/reset-pin", headers: deviceHeader(app), payload: { pin: PIN, password: PASSWORD } });
    expect(asDevice.statusCode).toBe(403);
    prime(deviceRow({ child: { id: "child-9", familyId: "fam-other" } }));
    expect((await post(app)).statusCode).toBe(403);
    prime(deviceRow(), { ...PARENT, role: "guardian", permissions: ["alerts"] });
    const guardian = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/reset-pin",
      headers: { authorization: `Bearer ${app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "guardian" })}` },
      payload: { pin: PIN, password: PASSWORD },
    });
    expect(guardian.statusCode).toBe(403);
    expect(created()).toHaveLength(0);
    await app.close();
  });

  it("cannot be sent through the general command route", async () => {
    const app = await open();
    prime();
    const res = await app.inject({ method: "POST", url: "/v1/devices/dev-1/command", headers: authHeader(app), payload: { command: "reset_pin", payload: { pinHash: HASH } } });
    expect(res.statusCode).toBe(400);
    expect(created()).toHaveLength(0);
    await app.close();
  });

  it("is refused for a pending phone and for one that is disconnecting (P9)", async () => {
    const app = await open();
    prime(deviceRow({ pairedAt: null }));
    expect((await post(app)).statusCode).toBe(404);
    prime(deviceRow({ protectionRemovedReason: "unpaired_by_parent_pin" }));
    const res = await post(app);
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "device_not_paired" });
    expect(created()).toHaveLength(0);
    await app.close();
  });
});

describe("re-auth, the account cooldown and the hourly limit (P2, P6, finding 3)", () => {
  it("a wrong password is 401, and writes nothing at all", async () => {
    const app = await open();
    prime();
    vi.mocked(argon2.verify).mockResolvedValue(false);
    const res = await post(app);
    expect(res.statusCode).toBe(401);
    expect(res.json()).toEqual({ error: "reauth_failed" });
    expect(created()).toHaveLength(0);
    expect(updates()).toHaveLength(0);
    expect(publishJson).not.toHaveBeenCalled();
    expect(raiseAlertOnce).not.toHaveBeenCalled();
    await app.close();
  });

  it("with MFA on, the password alone is refused and a fresh code passes", async () => {
    const app = await open();
    prime(deviceRow(), { ...PARENT, mfaEnabled: true, mfaSecret: "enc" });
    expect((await post(app)).json()).toEqual({ error: "reauth_failed" });
    vi.mocked(verifyTotpFresh).mockResolvedValue(true);
    expect((await post(app, { pin: PIN, password: PASSWORD, mfaCode: "123456" })).statusCode).toBe(202);
    await app.close();
  });

  it("carries the auth routes' fail-closed rate limit", () => {
    const source = readFileSync(new URL("../src/routes/devices.ts", import.meta.url), "utf8");
    expect(source).toMatch(/"\/:id\/reset-pin",\s*\{[\s\S]{0,300}config: \{ rateLimit: AUTH_RATE_LIMIT \}/);
  });

  it("refuses for 24 hours after an account change, and tells every parent once", async () => {
    const app = await open();
    const changed = new Date(Date.now() - 23 * 60 * MINUTE);
    prime(deviceRow(), { ...PARENT, lastSecurityChangeAt: changed });
    const res = await post(app);
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "recent_account_change", retryAt: new Date(changed.getTime() + SECURITY_CHANGE_COOLDOWN_MS).toISOString() });
    expect(created()).toHaveLength(0);
    const input = vi.mocked(raiseAlertOnce).mock.calls[0][0];
    expect(input).toMatchObject({ category: "device_pin_reset", bodyKey: "alertBodyDevicePinResetRefused", dedupeKey: `pin_reset_refused|parent-1|${changed.toISOString()}` });
    expect(input.excludeParentId).toBeUndefined();
    await app.close();
  });

  it("does not reveal the account change to someone with the wrong password", async () => {
    const app = await open();
    prime(deviceRow(), { ...PARENT, lastSecurityChangeAt: new Date() });
    vi.mocked(argon2.verify).mockResolvedValue(false);
    expect((await post(app)).json()).toEqual({ error: "reauth_failed" });
    expect(raiseAlertOnce).not.toHaveBeenCalled();
    await app.close();
  });

  it("the wait ends at exactly 24 hours", () => {
    const t = Date.parse("2026-12-23T10:00:00Z");
    expect(recentSecurityChange(new Date(t), t + SECURITY_CHANGE_COOLDOWN_MS - 1)).toEqual(new Date(t + SECURITY_CHANGE_COOLDOWN_MS));
    expect(recentSecurityChange(new Date(t), t + SECURITY_CHANGE_COOLDOWN_MS)).toBeNull();
    expect(recentSecurityChange(null, t)).toBeNull();
  });

  // Every write of a password hash or removal of a factor must stamp the column. Mutant: drop one stamp.
  it("every password change and every removed second factor stamps the account", () => {
    const source = readFileSync(new URL("../src/routes/auth.ts", import.meta.url), "utf8");
    const blocks = [...source.matchAll(/parent\.update\(\{[\s\S]*?\n?\s*\}\);/g)].map((m) => m[0]);
    const mustStamp = blocks.filter((b) => /data: \{ passwordHash|mfaSecret: null|mfaSmsEnabled: false/.test(b));
    expect(mustStamp.length).toBe(5);
    for (const b of mustStamp) expect(b).toContain("lastSecurityChangeAt");
  });

  // The wait after a new authenticator, through the real set-up and reset routes on one account.
  // Mutant: drop `lastSecurityChangeAt` from /mfa/verify, or stamp it on a first set-up too.
  describe("a new authenticator", () => {
    const NOW = new Date("2026-12-26T10:00:00Z");
    let account: Record<string, unknown>;
    let app: App;

    const start = async (over: Record<string, unknown>) => {
      account = { ...PARENT, email: "parent@example.com", mfaSmsEnabled: false, ...over };
      prime();
      const store = new Map<string, string>();
      const redis = getRedis() as unknown as MockRedis;
      redis.get.mockImplementation(async (key: string) => store.get(key) ?? null);
      redis.set.mockImplementation(async (...args: unknown[]) => (store.set(String(args[0]), String(args[1])), "OK"));
      redis.del.mockImplementation(async (...keys: string[]) => keys.filter((key) => store.delete(key)).length);
      prismaMock.parentMfaRecoveryCode.count.mockResolvedValue(0);
      prismaMock.parent.findUnique.mockImplementation(async () => ({ ...account }));
      prismaMock.parent.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
        account = { ...account, ...data };
        return { ...account };
      });
      app = await buildApp(async (root) => {
        await root.register(authRoutes, { prefix: "/v1/auth" });
        await root.register(deviceRoutes, { prefix: "/v1/devices" });
      }, "");
    };
    const enroll = (proof: Record<string, string> = { code: "123456" }) =>
      app.inject({ method: "POST", url: "/v1/auth/mfa/enroll", headers: authHeader(app), payload: { password: PASSWORD, ...proof } });
    /** Set up and accept: only this changes the account (#894). */
    const change = async (proof?: Record<string, string>) => {
      expect((await enroll(proof)).statusCode).toBe(200);
      const res = await app.inject({ method: "POST", url: "/v1/auth/mfa/verify", headers: authHeader(app), payload: { code: "123456" } });
      expect(res.statusCode).toBe(200);
    };
    // Accepting a new authenticator signs every older session out, so the reset comes from the new one.
    const reset = () => {
      const token = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent", sv: 1 });
      return post(app, { pin: PIN, password: PASSWORD, mfaCode: "123456" }, { authorization: `Bearer ${token}` });
    };
    const expectRefused = async () => {
      const res = await reset();
      expect(res.statusCode).toBe(409);
      expect(res.json()).toEqual({ error: "recent_account_change", retryAt: new Date(NOW.getTime() + SECURITY_CHANGE_COOLDOWN_MS).toISOString() });
      expect(created()).toHaveLength(0);
      const input = vi.mocked(raiseAlertOnce).mock.calls[0][0];
      expect(input).toMatchObject({ category: "device_pin_reset", bodyKey: "alertBodyDevicePinResetRefused" });
      expect(input.excludeParentId).toBeUndefined();
    };

    beforeEach(() => {
      vi.useFakeTimers({ toFake: ["Date"] });
      vi.setSystemTime(NOW);
      vi.mocked(verifyTotpFresh).mockResolvedValue(true);
    });
    afterEach(async () => {
      vi.useRealTimers();
      await app.close();
    });

    it("(a) that replaces the old one refuses a reset, queues nothing and tells every parent", async () => {
      await start({ mfaEnabled: true, mfaSecret: encryptSecret("JBSWY3DPEHPK3PXP") });
      await change();
      const write = (prismaMock.parent.update.mock.calls as unknown as Call[])[0][0];
      expect(write.data, "the secret and the time go in one write").toMatchObject({ mfaSecret: expect.any(String), lastSecurityChangeAt: NOW });
      await expectRefused();
    });

    it("(b) on an account that had only text messages does the same", async () => {
      await start({ mfaEnabled: true, mfaSmsEnabled: true });
      prismaMock.parentMfaRecoveryCode.updateMany.mockResolvedValue({ count: 1 });
      await change({ recoveryCode: "ABCD-1234-ABCD-1234" });
      await expectRefused();
    });

    it("(c) as the first second factor changes nothing, and neither does repeating it after a bad scan", async () => {
      await start({});
      expect((await enroll()).statusCode).toBe(200);
      await change();
      expect(account.lastSecurityChangeAt).toBeNull();
      expect((await reset()).statusCode).toBe(202);
      expect(created()).toHaveLength(1);
    });

    it("(d) lets a reset through again 24 hours later", async () => {
      await start({ mfaEnabled: true, mfaSecret: encryptSecret("JBSWY3DPEHPK3PXP") });
      await change();
      vi.setSystemTime(NOW.getTime() + SECURITY_CHANGE_COOLDOWN_MS - 1);
      // The phone has reported since, so only the wait can refuse.
      prismaMock.device.findUnique.mockResolvedValue(deviceRow());
      expect((await reset()).json()).toMatchObject({ error: "recent_account_change" });
      vi.setSystemTime(NOW.getTime() + SECURITY_CHANGE_COOLDOWN_MS);
      expect((await reset()).statusCode).toBe(202);
      expect(created()).toHaveLength(1);
    });
  });

  it("the sixth reset inside an hour is 429, says when to retry, and replaces nothing", async () => {
    const app = await open();
    prime();
    const oldest = Date.now() - 50 * MINUTE;
    prismaMock.deviceCommand.findMany.mockResolvedValue(
      Array.from({ length: RESET_PIN_MAX_PER_HOUR }, (_, i) => ({ createdAt: new Date(oldest + (RESET_PIN_MAX_PER_HOUR - 1 - i) * MINUTE) })),
    );
    const res = await post(app);
    expect(res.statusCode).toBe(429);
    expect(res.json().error).toBe("pin_reset_limit");
    expect(res.json().retryAfterSeconds).toBeGreaterThan(9 * 60);
    expect(res.json().retryAfterSeconds).toBeLessThanOrEqual(10 * 60);
    expect(created()).toHaveLength(0);
    expect(updates()).toHaveLength(0);
    await app.close();
  });
});

describe("one live reset at a time (P3)", () => {
  it("replaces the earlier reset under the device lock, without rewriting its status", async () => {
    prime();
    const r = await enqueueResetPin("dev-1", HASH, { requestedBy: "parent-1" });
    expect(r.ok).toBe(true);
    const [supersede] = updates();
    expect(supersede.where).toMatchObject({ deviceId: "dev-1", type: "reset_pin", supersededAt: null });
    expect(supersede.data).toEqual({ supersededAt: expect.any(Date), payload: {} });
    expect(sqlCalls(prismaMock.$executeRaw)[0]).toContain("pg_advisory_xact_lock");
    const lock = prismaMock.$executeRaw.mock.invocationCallOrder[0];
    const replaced = prismaMock.deviceCommand.updateMany.mock.invocationCallOrder[0];
    const inserted = prismaMock.deviceCommand.create.mock.invocationCallOrder[0];
    expect(lock).toBeLessThan(replaced);
    expect(replaced).toBeLessThan(inserted);
  });

  it("is always stamped later than the reset before it, whatever this server's clock says", async () => {
    prime();
    const previous = new Date(Date.now() + 5_000);
    prismaMock.deviceCommand.findMany.mockResolvedValue([{ createdAt: previous }]);
    await enqueueResetPin("dev-1", HASH, { requestedBy: "parent-1" });
    expect(created()[0].createdAt.getTime()).toBe(previous.getTime() + 1);
  });

  it("no path hands a replaced reset to a phone", async () => {
    prime();
    prismaMock.$queryRaw.mockResolvedValue([]);
    await claimPendingCommands("dev-1", { ackCapable: true });
    await claimPendingCommands("dev-1");
    const drains = sqlCalls(prismaMock.$queryRaw).filter((q) => q.includes("RETURNING"));
    expect(drains).toHaveLength(2);
    for (const q of drains) expect(q).toContain('"supersededAt" IS NULL');
    await peekPendingCommands("dev-1");
    expect(prismaMock.deviceCommand.findMany.mock.calls.at(-1)![0].where).toMatchObject({ supersededAt: null });
    prismaMock.deviceCommand.findUnique.mockResolvedValue({ id: "c", deviceId: "dev-1", status: "pending", supersededAt: new Date(), expiresAt: new Date(Date.now() + MINUTE) });
    expect(await claimDeviceCommand("dev-1", "c")).toBeNull();
  });
});

describe("the hash is a secret: acknowledgement, expiry, history, pub/sub (P4, P5)", () => {
  it.each(["ok", "failed"] as const)("an %s acknowledgement clears it", async (outcome) => {
    prismaMock.deviceCommand.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.deviceCommand.findUnique.mockResolvedValue({ id: "cmd-pin-1", type: "reset_pin", payload: {} });
    await ackDeviceCommand("dev-1", "cmd-pin-1", outcome);
    const scrub = updates().find((u: any) => u.data.payload)!;
    expect(scrub.where.id).toBe("cmd-pin-1");
    expect(scrub.where.type.in).toContain("reset_pin");
    expect(scrub.data).toEqual({ payload: {} });
  });

  // Mutants: add `"status" = 'pending'` to the sweep; or set "status" in it.
  it("expiry clears it on every row past its time, and leaves the status alone", async () => {
    prismaMock.mfaResetRequest.updateMany.mockResolvedValue({ count: 0 });
    prismaMock.mfaResetRequest.deleteMany.mockResolvedValue({ count: 0 });
    prismaMock.$executeRaw.mockResolvedValue(1);
    const now = new Date();
    const run = await runMfaResetExpiry(now);
    expect(run.pinHashesCleared).toBe(1);
    prismaMock.$queryRaw.mockResolvedValue([]);
    await claimPendingCommands("dev-1", { ackCapable: true });
    const sweeps = sqlCalls(prismaMock.$executeRaw).filter((q) => q.includes("reset_pin"));
    expect(sweeps).toHaveLength(2); // the job, and the phone's own drain
    for (const q of sweeps) {
      expect(q).toContain(`SET "payload" = '{}'::jsonb`);
      expect(q).toContain('"expiresAt" <= ?');
      expect(q).not.toContain('"status"');
    }
  });

  it("the history never shows it, and the wake over pub/sub never carries it", async () => {
    prime();
    prismaMock.deviceCommand.findMany.mockResolvedValue([
      { id: "c", type: "reset_pin", payload: { pinHash: HASH }, status: "pending", expiresAt: new Date(Date.now() + MINUTE), createdAt: new Date() },
    ]);
    expect((await listDeviceCommands("dev-1"))[0].payload).toEqual({});
    await enqueueResetPin("dev-1", HASH, { requestedBy: "parent-1" });
    expect(publishJson).toHaveBeenCalledWith("device:dev-1:commands", expect.objectContaining({ type: "reset_pin", payload: {} }));
    expect(JSON.stringify(vi.mocked(publishJson).mock.calls)).not.toContain("pbkdf2");
  });
});

describe("GET /v1/devices/:id/commands/:commandId", () => {
  const T = Date.parse("2026-12-23T10:00:00Z");
  const row = (over: Record<string, unknown> = {}) => ({
    id: "cmd-pin-1", deviceId: "dev-1", type: "reset_pin", payload: { pinHash: HASH }, status: "pending", result: null,
    createdAt: new Date(T), expiresAt: new Date(T + 15 * MINUTE), ackedAt: null, supersededAt: null, ...over,
  });

  it.each([
    ["pending", 0, "pending"],
    ["delivered", 15 * MINUTE - 1, "delivered"],
    ["pending", 15 * MINUTE, "expired"],
    ["delivered", 15 * MINUTE + 1, "unconfirmed"],
    ["acked", 60 * MINUTE, "acked"],
    ["failed", 60 * MINUTE, "failed"],
  ])("a stored %s row at +%i ms reads %s", async (status, at, want) => {
    prismaMock.deviceCommand.findUnique.mockResolvedValue(row({ status }));
    expect((await commandReceipt("dev-1", "cmd-pin-1", T + at))?.status).toBe(want);
  });

  it("returns the receipt with no payload, and a late acknowledgement stays on the replaced row", async () => {
    const app = await open();
    prime();
    prismaMock.deviceCommand.findUnique.mockResolvedValue(row({ status: "acked", ackedAt: new Date(T + 1), supersededAt: new Date(T) }));
    const res = await app.inject({ method: "GET", url: "/v1/devices/dev-1/commands/cmd-pin-1", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().command).toMatchObject({ id: "cmd-pin-1", status: "acked", supersededAt: new Date(T).toISOString() });
    expect(Object.keys(res.json().command)).not.toContain("payload");
    expect(res.body).not.toContain("pbkdf2");
    await app.close();
  });

  it("passes on only a plain refusal word from the phone", async () => {
    prismaMock.deviceCommand.findUnique.mockResolvedValue(row({ status: "failed", result: { reason: "pin_write_failed", other: "x" } }));
    expect((await commandReceipt("dev-1", "cmd-pin-1"))?.reason).toBe("pin_write_failed");
    prismaMock.deviceCommand.findUnique.mockResolvedValue(row({ status: "failed", result: { reason: "Free text <b>" } }));
    expect((await commandReceipt("dev-1", "cmd-pin-1"))?.reason).toBeNull();
  });

  it("another device's command, a missing one and a device token are refused; /history still answers", async () => {
    const app = await open();
    prime();
    const get = (path: string, headers = authHeader(app)) => app.inject({ method: "GET", url: `/v1/devices/dev-1/commands/${path}`, headers });
    prismaMock.deviceCommand.findUnique.mockResolvedValue(row({ deviceId: "dev-2" }));
    expect((await get("cmd-pin-1")).statusCode).toBe(404);
    prismaMock.deviceCommand.findUnique.mockResolvedValue(null);
    expect((await get("nope")).statusCode).toBe(404);
    expect((await get("cmd-pin-1", deviceHeader(app))).statusCode).toBe(403);
    expect((await get("history")).json()).toEqual({ items: [] });
    await app.close();
  });
});

describe("every parent is told (P7)", () => {
  it("raises one alert naming the sender, for all parents, with no PIN and no hash", async () => {
    const app = await open();
    prime();
    await post(app);
    expect(raiseAlertOnce).toHaveBeenCalledTimes(1);
    const input = vi.mocked(raiseAlertOnce).mock.calls[0][0];
    expect(input).toMatchObject({
      familyId: "fam-1",
      deviceId: "dev-1",
      category: "device_pin_reset",
      bodyKey: "alertBodyDevicePinReset",
      params: { who: "Karim", device: "Galaxy Z Flip4" },
      metadata: { type: "device_pin_reset", requestedBy: "parent-1", commandId: "cmd-pin-1" },
    });
    expect(input.excludeParentId).toBeUndefined();
    expect(JSON.stringify(input)).not.toMatch(/4729|pbkdf2/);
    await app.close();
  });

  it("cannot be silenced: not by the severity floor, and not by a parent's own levels", async () => {
    const { shouldPush } = await import("../src/lib/push/notify.js");
    expect(shouldPush({ severity: "warning", category: "device_pin_reset", metadata: {} }, "critical")).toBe(true);
    expect(shouldPush({ severity: "warning", category: "geofence", metadata: {} }, "critical")).toBe(false);
    expect(levelFor({ device_pin_reset: "app_only" }, "device_pin_reset")).toBe("alert");
    expect(NotificationLevelsWriteSchema.safeParse({ levels: { device_pin_reset: "app_only" } }).success).toBe(false);
  });

  it("a failed alert write does not undo a reset that is already queued", async () => {
    const app = await open();
    prime();
    vi.mocked(raiseAlertOnce).mockRejectedValueOnce(new Error("db down"));
    expect((await post(app)).statusCode).toBe(202);
    await app.close();
  });
});

describe("the PIN, password, code and hash never reach a log (condition 1)", () => {
  async function appWithCapturedLog() {
    const lines: string[] = [];
    const stream = new Writable({ write(chunk, _enc, cb) { lines.push(chunk.toString()); cb(); } });
    // The production logger's own serializers and redaction list (server.ts).
    const app = Fastify({ logger: { level: "trace", serializers: LOGGER_SERIALIZERS, redact: { paths: REDACT_PATHS, censor: "[redacted]" }, stream } });
    await app.register(fastifyJwt, { secret: "test-secret" });
    registerErrorHandler(app);
    await app.register(deviceRoutes, { prefix: "/v1/devices" });
    await app.ready();
    return { app: app as unknown as App, lines };
  }

  it("not on success, on a refusal, or when the alert fails with the request attached", async () => {
    const { app, lines } = await appWithCapturedLog();
    prime();
    const pin = "58392176";
    const bodies = [await post(app, { pin, password: PASSWORD })];
    vi.mocked(raiseAlertOnce).mockRejectedValueOnce(Object.assign(new Error("db down"), { body: { pin, password: PASSWORD } }));
    bodies.push(await post(app, { pin, password: PASSWORD }));
    vi.mocked(argon2.verify).mockResolvedValue(false);
    bodies.push(await post(app, { pin, password: PASSWORD }), await post(app, { pin, password: PASSWORD, extra: true }));
    expect(bodies.map((b) => b.statusCode)).toEqual([202, 202, 401, 400]);
    const hash = created()[0].payload.pinHash as string;
    for (const text of [lines.join("\n"), ...bodies.map((b) => b.body)]) {
      for (const secret of [pin, PASSWORD, hash]) expect(text).not.toContain(secret);
    }
    expect(lines.join("\n")).toContain("pin_reset_alert_not_recorded"); // the failure path did log
    await app.close();
  });

  it("the logger drops each field if one is ever attached to a line", async () => {
    const { app, lines } = await appWithCapturedLog();
    app.log.info({ pin: "8173", mfaCode: "654321", row: { pinHash: "h1" }, payload: { pinHash: "h2" }, message: { payload: { pinHash: "h3" } } }, "probe");
    const text = lines.join("\n");
    expect(text).toContain("probe");
    for (const secret of ["8173", "654321", '"h1"', '"h2"', '"h3"']) expect(text).not.toContain(secret);
    await app.close();
  });
});
