import { afterEach, beforeEach, expect, it, vi } from "vitest";
import Fastify, { LogController } from "fastify";
import { registerErrorHandler } from "../src/lib/errorHandler.js";
import { signV2 } from "../src/lib/internalAuth.js";
import { LOGGER_SERIALIZERS } from "../src/lib/logRedaction.js";
import { REDACT_PATHS } from "../src/lib/requestLog.js";
import { loadPreviewPermission, previewDisclosureId, previewToken } from "../src/lib/incomingPreviews.js";
import { socialRoutes } from "../src/routes/social.js";
import { prismaMock, resetPrismaMock } from "./helpers.js";

const receipt = vi.hoisted(() => ({ createMany: vi.fn(), deleteMany: vi.fn(), updateMany: vi.fn() }));
vi.mock("../src/db.js", async () => ({
  prisma: { ...(await import("./helpers.js")).prismaMock, uploadReceipt: receipt },
}));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

const marker = "SyntheticSenderCanary";
const secret = "local-fixture";
beforeEach(() => {
  resetPrismaMock();
  receipt.createMany.mockReset().mockResolvedValue({ count: 1 });
  receipt.deleteMany.mockReset().mockResolvedValue({ count: 1 });
  receipt.updateMany.mockReset().mockResolvedValue({ count: 0 });
  vi.stubEnv("INTERNAL_HMAC_SECRET", secret);
  vi.stubEnv("VAULT_KEY", Buffer.alloc(32, 8).toString("base64"));
  vi.stubEnv("AI_ENGINE_URL", "http://fixture.invalid");
  vi.stubGlobal("fetch", vi.fn(async () => ({
    ok: true, json: async () => ({ flagged: true, severity: "warning", categories: { self_harm: 0.9 } }),
  })));
  prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", family: { timezone: "Asia/Dubai" } });
});
afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
});

async function loggedApp(failure?: Error) {
  let log = "";
  const app = Fastify({
    logController: new LogController({ disableRequestLogging: true }),
    logger: {
      stream: { write(line: string) { log += line; } },
      serializers: LOGGER_SERIALIZERS,
      redact: { paths: REDACT_PATHS, censor: "[redacted]" },
    },
  });
  registerErrorHandler(app);
  if (failure) app.addHook("preHandler", async () => { throw failure; });
  await app.register(socialRoutes, { prefix: "/v1/social" });
  return { app, lines: () => log };
}

// Mutants: log a complete Error, interpolate its message, or trust its arbitrary code.
for (const source of ["screen", "notification"]) for (const batch of [false, true]) {
  it.each(["receipt", "transient", "invalid", "unknown"])(
    source + (batch ? " batch" : " single") + " keeps a failed write private (%s)", async (kind) => {
      const { app, lines } = await loggedApp();
      try {
        const item = { source, childId: "child-1", app: "whatsapp", contact: marker, text: "Synthetic warning.",
          ...(kind === "receipt" ? { eventId: "00000000-0000-4000-8000-000000000001" } : {}) };
        const err = Object.assign(new Error("write failed for " + marker), {
          code: kind === "transient" ? "P1008" : kind === "invalid" ? "P2003" : marker,
          name: kind === "invalid" ? "PrismaClientKnownRequestError" : "Error", contact: marker, meta: { value: marker },
        });
        prismaMock.socialEvent.create.mockRejectedValue(err);
        const raw = JSON.stringify(batch ? { items: [item] } : item);
        const res = await app.inject({ method: "POST", url: "/v1/social/scan", payload: raw,
          headers: { "content-type": "application/json", ...signV2(secret, raw, { caller: "ai-engine" }) } });
        expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(1);
        expect(res.statusCode).toBe(kind === "invalid" ? 400 : kind === "unknown" ? 500 : 503);
        const log = lines();
        expect(res.body).not.toContain(marker);
        const tags = log.trim().split("\n").map((line) => JSON.parse(line).failure);
        const allowed = { receipt: "scan_upload", transient: "db_unavailable", invalid: "db_invalid_input", unknown: "scan_failed" };
        expect(tags).toContain(allowed[kind as keyof typeof allowed]);
        expect(log).not.toContain(marker);
      } finally {
        await app.close();
      }
    },
  );
}

const phoneKey = "local-device-fixture";
const deviceId = "dev-1";
const childId = "child-1";
async function phonePreview() {
  // Exercise the actual permission checks without touching a server or a real phone.
  vi.stubEnv("INCOMING_PREVIEWS_ENABLED", "true");
  const phone = { id: deviceId, previewAccess: true, previewDisclosureId: null as string | null, previewRevision: 1 };
  prismaMock.child.findUnique.mockResolvedValue({
    id: childId, familyId: "fam-1", devices: [phone],
    family: { region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "device" },
    ruleSet: { id: "rule-1", socialMonitoring: { whatsapp: true } },
  });
  prismaMock.device.findUnique.mockResolvedValue({ id: deviceId, childId, internalSecret: phoneKey, clientFlavour: "play" });
  prismaMock.consentRecord.findFirst.mockResolvedValue({
    id: "consent-default", childId, jurisdiction: "OTHER", method: "sms_plus", grantedAt: new Date(), expiresAt: null,
  });
  phone.previewDisclosureId = previewDisclosureId(await loadPreviewPermission(childId), deviceId);
  const token = previewToken(await loadPreviewPermission(childId), deviceId, "whatsapp");
  expect(token).toBeTruthy();
  return { deviceId, childId, app: "whatsapp", source: "notification", contact: marker, text: "Synthetic warning.",
    eventId: "00000000-0000-4000-8000-000000000002", previewToken: token };
}

for (const batch of [false, true]) {
  // Mutants: mask the first failure but still forward the cleanup rejection, or skip permission checks.
  it.each(["allowed", "stale", "off"])("device preview " + (batch ? "batch" : "single") + " (%s)", async (permission) => {
    const item = await phonePreview();
    if (permission === "stale") item.previewToken = "no-longer-current";
    if (permission === "off") vi.stubEnv("INCOMING_PREVIEWS_ENABLED", "false");
    const failure = Object.assign(new Error(marker), { contact: marker, code: marker });
    prismaMock.socialEvent.create.mockRejectedValue(failure);
    receipt.deleteMany.mockRejectedValue(failure);
    const { app, lines } = await loggedApp();
    try {
      const raw = JSON.stringify(batch ? { deviceId, items: [item] } : item);
      const res = await app.inject({ method: "POST", url: "/v1/social/scan", payload: raw,
        headers: { "content-type": "application/json", ...signV2(phoneKey, raw) } });
      if (permission === "allowed") {
        expect(res.statusCode).toBe(503);
        expect(res.headers["retry-after"]).toBe("30");
        expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(1);
        expect(prismaMock.socialEvent.create.mock.calls[0][0].data).toMatchObject({ origin: "play_preview", contact: marker });
        expect(receipt.deleteMany).toHaveBeenCalledTimes(1);
        expect(lines().trim().split("\n").map((line) => JSON.parse(line).failure)).toEqual(["scan_upload", "scan_release"]);
      } else {
        expect(res.statusCode).toBe(batch ? 200 : 403);
        expect(res.body).toContain(permission === "off" ? "incoming_previews_off" : "preview_not_current");
        expect(receipt.createMany).not.toHaveBeenCalled();
        expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
        expect(fetch).not.toHaveBeenCalled();
      }
      expect(lines() + res.body).not.toContain(marker);
    } finally {
      await app.close();
    }
  });
}

// Mutant: log the raw error for bookkeeping writes that should never interrupt an alert.
for (const source of ["notification", "screen"]) {
  it("keeps " + source + " bookkeeping failures private without losing the alert", async () => {
    const { app, lines } = await loggedApp();
    try {
      const err = Object.assign(new Error(marker), { contact: marker, code: marker });
      prismaMock.device.findUnique.mockResolvedValue({ id: deviceId, childId, internalSecret: phoneKey, clientFlavour: "full" });
      prismaMock.device.updateMany.mockRejectedValue(err);
      prismaMock.aiScanUsage.upsert.mockRejectedValue(err);
      prismaMock.socialEvent.create.mockResolvedValue({ id: "synthetic-event" });
      prismaMock.socialEvent.findMany.mockRejectedValue(err);
      prismaMock.socialEvent.updateMany.mockRejectedValue(err);
      prismaMock.alert.create.mockResolvedValue({ id: "synthetic-alert" });
      const raw = JSON.stringify({ deviceId, childId, app: "whatsapp", source, text: "Synthetic warning.",
        contact: marker, messageAt: Date.now(), messageIndex: 1, maybeReadWithinMs: 200 });
      const res = await app.inject({ method: "POST", url: "/v1/social/scan", payload: raw,
        headers: { "content-type": "application/json", ...signV2(phoneKey, raw) } });
      expect(res.statusCode).toBe(200);
      expect(res.json().flagged).toBe(true);
      expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
      expect(prismaMock.aiScanUsage.upsert).toHaveBeenCalledTimes(2);
      expect(prismaMock.socialEvent.updateMany).toHaveBeenCalledTimes(1);
      const tags = lines().trim().split("\n").map((line) => JSON.parse(line).failure);
      expect(tags).toContain("scan_usage_write");
      expect(tags).toContain("scan_replay_write");
      expect(tags).toContain(source === "notification" ? "scan_edition_write" : "scan_late_read");
      expect(lines() + res.body).not.toContain(marker);
    } finally {
      await app.close();
    }
  });
}

// A parser error may quote the body. Keep the transport status, but never echo the error.
it.each([
  ["application/json", "", 400],
  ["application/json", '{"contact":"' + marker + '",}', 400],
  ["application/x-unknown", marker, 415],
] as const)("rejects %s input without echoing it (%s)", async (contentType, payload, status) => {
  const { app, lines } = await loggedApp();
  try {
    const res = await app.inject({ method: "POST", url: "/v1/social/scan", payload, headers: { "content-type": contentType } });
    expect(res.statusCode).toBe(status);
    expect(res.json()).toEqual({ error: "invalid_input" });
    expect(lines() + res.body).not.toContain(marker);
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
  } finally {
    await app.close();
  }
});

// A cache outage or upstream timeout remains retryable, including its original HTTP status.
it.each([
  ["ECONNREFUSED", 503, "cache_unavailable"],
  ["fixture-timeout", 504, "scan_failed"],
  ["fixture-throttle", 429, "scan_failed"],
] as const)("preserves %s status and only logs a fixed category", async (code, statusCode, tag) => {
  const { app, lines } = await loggedApp();
  try {
    prismaMock.child.findUnique.mockRejectedValue(Object.assign(new Error(marker), { code, statusCode }));
    const raw = JSON.stringify({ childId, app: "whatsapp", source: "screen", text: "Synthetic warning.", contact: marker });
    const res = await app.inject({ method: "POST", url: "/v1/social/scan", payload: raw,
      headers: { "content-type": "application/json", ...signV2(secret, raw, { caller: "ai-engine" }) } });
    expect(prismaMock.child.findUnique).toHaveBeenCalled();
    expect(res.statusCode).toBe(statusCode);
    expect(JSON.parse(lines()).failure).toBe(tag);
    expect(lines() + res.body).not.toContain(marker);
  } finally {
    await app.close();
  }
});

it("redacts structured contact fields without losing the diagnostic category", async () => {
  const { app, lines } = await loggedApp();
  try {
    app.log.warn({ contact: marker, detail: { contact: marker }, failure: "scan_failed" }, "request failed");
    expect(JSON.parse(lines())).toMatchObject({ contact: "[redacted]", detail: { contact: "[redacted]" }, failure: "scan_failed" });
    expect(lines()).not.toContain(marker);
  } finally {
    await app.close();
  }
});

// Mutants: fall through to Fastify for context, or log an arbitrary code supplied by a driver.
it.each([
  ["P2024", 503, "P2024"], ["P2002", 400, "P2002"], [marker, 400, "other"],
] as const)("logs only the allowed database code for %s", async (code, status, expected) => {
  const { app, lines } = await loggedApp(Object.assign(new Error(marker), { name: "PrismaClientKnownRequestError", code }));
  try {
    const res = await app.inject({ method: "POST", url: "/v1/social/context", payload: {} });
    expect(res.statusCode).toBe(status);
    expect(JSON.parse(lines()).dbCode).toBe(expected);
    expect(lines() + res.body).not.toContain(marker);
  } finally { await app.close(); }
});

it("keeps unexpected context failures private without losing the transport status", async () => {
  const { app, lines } = await loggedApp(Object.assign(new Error(marker), { statusCode: 504 }));
  try {
    const res = await app.inject({ method: "POST", url: "/v1/social/context", payload: {} });
    expect(res.statusCode).toBe(504);
    expect(res.json()).toEqual({ error: "internal_error" });
    expect(JSON.parse(lines()).failure).toBe("context_failed");
    expect(lines() + res.body).not.toContain(marker);
  } finally { await app.close(); }
});
