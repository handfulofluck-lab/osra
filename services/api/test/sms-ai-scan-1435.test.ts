import { existsSync, readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { randomBytes } from "node:crypto";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { DEFAULT_RULESET, defaultRuleSetRow } from "../src/lib/defaultRules.js";
import { stagingQaModel } from "../src/lib/stagingQaModel.js";
import { socialRoutes } from "../src/routes/social.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const SECRET = "test-internal-secret";
const VAULT_KEY = Buffer.alloc(32, 7).toString("base64");
const DEVICE_ID = "dev-sms-1";
const DEVICE_KEY = randomBytes(32).toString("hex");
const CHILD = {
  id: "child-sms-1",
  familyId: "fam-sms-1",
  displayName: "Zaid",
  birthYear: 2013,
  family: { timezone: "Asia/Dubai", region: "AE" },
};

const throttleStore = new Map<string, string>();
function mockThrottleSet() {
  const set = getRedis().set as unknown as {
    mockImplementation: (fn: (key: string, value: string, ...rest: unknown[]) => Promise<string | null>) => void;
  };
  set.mockImplementation((key, value, ...rest) => {
    if (rest.includes("NX")) {
      if (throttleStore.has(key)) return Promise.resolve(null);
      throttleStore.set(key, value);
      return Promise.resolve("OK");
    }
    return Promise.resolve("OK");
  });
}

describe("SMS AI scan path (#1435)", () => {
  beforeEach(() => {
    resetPrismaMock();
    for (const r of MockRedis.instances) r.publish.mockClear();
    throttleStore.clear();
    process.env.INTERNAL_HMAC_SECRET = SECRET;
    process.env.VAULT_KEY = VAULT_KEY;
    process.env.AI_ENGINE_URL = "http://ai-engine:8000";
    mockThrottleSet();
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    vi.unstubAllEnvs();
  });

  it("accepts source='sms' on /v1/social/scan (batch) and raises a social_concern alert with app='sms' and contact number label", async () => {
    // Mutant: omitting "sms" from ScanSchema.source returns 400 / ok:false invalid_item and creates no alert.
    const analyze = vi.fn(async () => ({
      ok: true,
      json: async () => ({
        flagged: true,
        severity: "warning",
        categories: { cyberbullying: 0.91, safe: 0.09 },
      }),
    }));
    vi.stubGlobal("fetch", analyze);
    prismaMock.device.findUnique.mockResolvedValue({ id: DEVICE_ID, childId: CHILD.id, internalSecret: DEVICE_KEY });
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, ruleSet: { socialMonitoring: DEFAULT_RULESET.socialMonitoring } });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "evt-sms-1" });
    prismaMock.alert.create.mockResolvedValue({ id: "alert-sms-1" });

    const app = await buildApp(socialRoutes, "/v1/social");
    const raw = JSON.stringify({
      deviceId: DEVICE_ID,
      items: [{
        childId: CHILD.id,
        deviceId: DEVICE_ID,
        app: "sms",
        contact: "+971501234567",
        text: "nobody at school wants you around anymore",
        source: "sms",
      }],
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/social/scan",
      headers: { "content-type": "application/json", ...signV2(DEVICE_KEY, raw) },
      payload: raw,
    });

    expect(res.statusCode).toBe(200);
    const body = res.json() as { results: Array<{ ok: boolean; flagged?: boolean; severity?: string }> };
    expect(body.results).toHaveLength(1);
    expect(body.results[0]).toMatchObject({ ok: true, flagged: true, severity: "warning" });
    expect(analyze).toHaveBeenCalledTimes(1);
    expect(prismaMock.socialEvent.create).toHaveBeenCalledWith(expect.objectContaining({
      data: expect.objectContaining({
        childId: CHILD.id,
        app: "sms",
        contact: "+971501234567",
      }),
    }));
    expect(prismaMock.alert.create).toHaveBeenCalledWith(expect.objectContaining({
      data: expect.objectContaining({
        childId: CHILD.id,
        category: "social_concern",
      }),
    }));
  });

  it("refuses SMS scans with 428 when parental consent is withdrawn (same gate as chats)", async () => {
    // Mutant: skipping checkActiveConsent for app='sms' would return 200 instead of 428.
    prismaMock.device.findUnique.mockResolvedValue({ id: DEVICE_ID, childId: CHILD.id, internalSecret: DEVICE_KEY });
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, ruleSet: { socialMonitoring: DEFAULT_RULESET.socialMonitoring } });
    prismaMock.consentRecord.findFirst.mockResolvedValue(null);

    const app = await buildApp(socialRoutes, "/v1/social");
    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: DEVICE_ID,
      app: "sms",
      contact: "+971501234567",
      text: "you are worthless",
      source: "sms",
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/social/scan",
      headers: { "content-type": "application/json", ...signV2(DEVICE_KEY, raw) },
      payload: raw,
    });

    expect(res.statusCode).toBe(428);
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("refuses SMS scans with 403 social_monitoring_disabled on both single and batch routes when sms switch is off or unset, with zero analyzer/usage/event/alert writes", async () => {
    // Mutant (osra-security#113): only checking socialMonitoring inside stagingQaModel lets ordinary analyzer,
    // localKeywordCheck, recordScanUsage, socialEvent.create, and alert.create run when sms=false or missing.
    const analyze = vi.fn(async () => ({
      ok: true,
      json: async () => ({ flagged: true, severity: "critical", categories: { self_harm: 0.99 } }),
    }));
    vi.stubGlobal("fetch", analyze);
    prismaMock.device.findUnique.mockResolvedValue({ id: DEVICE_ID, childId: CHILD.id, internalSecret: DEVICE_KEY });

    const app = await buildApp(socialRoutes, "/v1/social");

    for (const socialMonitoring of [{ sms: false }, {}, null]) {
      prismaMock.child.findUnique.mockResolvedValue({
        ...CHILD,
        ruleSet: socialMonitoring === null ? null : { socialMonitoring },
      });

      // Single-item route (even with a text that matches localKeywordCheck!)
      const singleRaw = JSON.stringify({
        childId: CHILD.id,
        deviceId: DEVICE_ID,
        app: "sms",
        contact: "+971501234567",
        text: "seriously you should kill yourself",
        source: "sms",
      });
      const singleRes = await app.inject({
        method: "POST",
        url: "/v1/social/scan",
        headers: { "content-type": "application/json", ...signV2(DEVICE_KEY, singleRaw) },
        payload: singleRaw,
      });
      expect(singleRes.statusCode).toBe(403);
      expect(singleRes.json()).toMatchObject({ error: "social_monitoring_disabled" });

      // Batch route returns permanent item-level rejection for already-queued rows
      const batchRaw = JSON.stringify({
        deviceId: DEVICE_ID,
        items: [{
          childId: CHILD.id,
          deviceId: DEVICE_ID,
          app: "sms",
          contact: "+971501234567",
          text: "seriously you should kill yourself",
          source: "sms",
        }],
      });
      const batchRes = await app.inject({
        method: "POST",
        url: "/v1/social/scan",
        headers: { "content-type": "application/json", ...signV2(DEVICE_KEY, batchRaw) },
        payload: batchRaw,
      });
      expect(batchRes.statusCode).toBe(200);
      expect(batchRes.json().results).toEqual([{ ok: false, reason: "social_monitoring_disabled" }]);
    }

    expect(analyze).not.toHaveBeenCalled();
    expect(prismaMock.aiScanUsage.upsert).not.toHaveBeenCalled();
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("enforces strict app/source binding for SMS on both single and batch routes before analyzer or retention", async () => {
    // Mutant (osra-security#113): omitting the route-level app/source check lets app='sms' + source='screen'
    // or app='whatsapp' + source='sms' enter the ordinary analyzer / local keyword path.
    const analyze = vi.fn();
    vi.stubGlobal("fetch", analyze);
    prismaMock.device.findUnique.mockResolvedValue({ id: DEVICE_ID, childId: CHILD.id, internalSecret: DEVICE_KEY });
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, ruleSet: { socialMonitoring: DEFAULT_RULESET.socialMonitoring } });

    const app = await buildApp(socialRoutes, "/v1/social");

    for (const mismatch of [
      { app: "sms", source: "screen" },
      { app: "sms", source: "notification" },
      { app: "sms" },
      { app: "whatsapp", source: "sms" },
    ]) {
      const singleRaw = JSON.stringify({
        childId: CHILD.id,
        deviceId: DEVICE_ID,
        contact: "+971501234567",
        text: "kill yourself",
        ...mismatch,
      });
      const singleRes = await app.inject({
        method: "POST",
        url: "/v1/social/scan",
        headers: { "content-type": "application/json", ...signV2(DEVICE_KEY, singleRaw) },
        payload: singleRaw,
      });
      expect(singleRes.statusCode).toBe(400);
      expect(singleRes.json()).toMatchObject({ error: "invalid_sms_source" });

      const batchRaw = JSON.stringify({
        deviceId: DEVICE_ID,
        items: [{
          childId: CHILD.id,
          deviceId: DEVICE_ID,
          contact: "+971501234567",
          text: "kill yourself",
          ...mismatch,
        }],
      });
      const batchRes = await app.inject({
        method: "POST",
        url: "/v1/social/scan",
        headers: { "content-type": "application/json", ...signV2(DEVICE_KEY, batchRaw) },
        payload: batchRaw,
      });
      expect(batchRes.statusCode).toBe(200);
      expect(batchRes.json().results).toEqual([{ ok: false, reason: "invalid_sms_source" }]);
    }

    expect(analyze).not.toHaveBeenCalled();
    expect(prismaMock.aiScanUsage.upsert).not.toHaveBeenCalled();
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("routes enabled SMS captures through stagingQaModel while failing closed on opt-out or mismatched source", () => {
    // Mutant: omitting "sms" from ANDROID_MONITORED_APPS or source='sms' from eligibleCaptureSource returns null.
    const now = Date.parse("2026-12-03T00:00:00Z");
    const broadEnv = {
      OSRA_DEPLOYMENT_SCOPE: "staging",
      OSRA_STAGING_QA_ANALYZER_ENABLED: "1",
      OSRA_STAGING_AI_ALL_CHILDREN: "1",
      OSRA_STAGING_QA_ENGINE: "own",
      OSRA_OWN_MODEL_REGION: "eu-north-1",
      OSRA_STAGING_QA_ANALYZER_URL: "http://ai-engine.osra-qa.internal:8000",
    };
    const smsCapture = {
      device: { id: DEVICE_ID, childId: CHILD.id },
      deviceId: DEVICE_ID,
      childId: CHILD.id,
      app: "sms",
      source: "sms",
      text: "synthetic sms test text",
      socialMonitoring: DEFAULT_RULESET.socialMonitoring,
    };

    expect(stagingQaModel(smsCapture, broadEnv, now)).toMatchObject({ providerMode: "own", allChildren: true });
    // OSRA_STAGING_QA_SCREEN_APPS restricts screen captures only and must not suppress SMS captures.
    expect(stagingQaModel(smsCapture, { ...broadEnv, OSRA_STAGING_QA_SCREEN_APPS: "whatsapp" }, now)).not.toBeNull();
    // Parent switch OFF or missing key fails closed.
    expect(stagingQaModel({ ...smsCapture, socialMonitoring: { sms: false } }, broadEnv, now)).toBeNull();
    expect(stagingQaModel({ ...smsCapture, socialMonitoring: {} }, broadEnv, now)).toBeNull();
    // Cross-pairing app/source mismatches fail closed.
    expect(stagingQaModel({ ...smsCapture, source: "screen" }, broadEnv, now)).toBeNull();
    expect(stagingQaModel({ ...smsCapture, source: "notification" }, broadEnv, now)).toBeNull();
    expect(stagingQaModel({ ...smsCapture, app: "whatsapp", source: "sms", socialMonitoring: { whatsapp: true } }, broadEnv, now)).toBeNull();
  });

  it("includes sms: true in DEFAULT_RULESET and ships an additive backfill migration for existing RuleSet rows", () => {
    // Mutant: omitting sms from DEFAULT_RULESET or dropping the migration leaves existing staging children opted out.
    expect(DEFAULT_RULESET.socialMonitoring.sms).toBe(true);
    expect(defaultRuleSetRow("child-1").socialMonitoring.sms).toBe(true);
    const migrationPath = fileURLToPath(
      new URL("../prisma/migrations/0058_default_social_monitoring_sms/migration.sql", import.meta.url),
    );
    expect(existsSync(migrationPath)).toBe(true);
    const sql = existsSync(migrationPath) ? readFileSync(migrationPath, "utf8") : "";
    expect(sql).toContain('UPDATE "RuleSet"');
    expect(sql).toContain('"sms": true');
    expect(sql).toContain("NOT (\"socialMonitoring\" ? 'sms')");
    expect(sql).not.toMatch(/DELETE|DROP TABLE/i);
  });
});
