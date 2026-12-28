import type { FastifyInstance } from "fastify";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { buildParentAlertMessage, notifyParentsOfAlert } from "../src/lib/push/notify.js";
import { canonicalVisitDomain, siteBlockUpdate } from "../src/lib/suggestiveSite.js";
import { filterAgentRules } from "../src/lib/ruleSync.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

const reserve = vi.hoisted(() => vi.fn());
vi.mock("../src/lib/stagingAiQuota.js", () => ({ reserveStagingAiCall: reserve }));
vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: class extends MockRedis { readonly status = "ready"; } };
});
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("../src/lib/push/notify.js", async (load) => ({
  ...await load<typeof import("../src/lib/push/notify.js")>(),
  notifyParentsOfAlert: vi.fn(async () => undefined),
}));

const DEVICE_SECRET = "device-key-site-1817";
const SERVICE_SECRET = "service-key-site-1817";
const HOST = "example.org";
const DEVICE = {
  id: "dev-1",
  childId: "child-1",
  child: { familyId: "fam-1" },
  platform: "android",
  internalSecret: DEVICE_SECRET,
  pairedAt: new Date("2026-12-01T12:00:00Z"),
  protectionRemovedAt: null,
};
const RULES = { blockedDomains: [], blockedCategories: [], allowedDomains: [], appRules: [], socialMonitoring: {} };
const CHILD = {
  id: "child-1", familyId: "fam-1", displayName: "Test Child", birthYear: 2014,
  family: { region: "US", timezone: "Asia/Dubai" }, ruleSet: RULES,
};
const ALERT = {
  id: "alert-1", category: "suggestive_site", childId: "child-1", familyId: "fam-1", heldDuringSetup: false,
  metadata: { domain: HOST },
};

describe("#1817 private suggestive-site reporting and block action", () => {
  let app: FastifyInstance;
  let classifier: ReturnType<typeof vi.fn>;

  beforeEach(async () => {
    resetPrismaMock();
    vi.clearAllMocks();
    vi.stubEnv("SITE_NAMES_ENABLED", "true");
    vi.stubEnv("SUGGESTIVE_SITE_ALERTS_ENABLED", "true");
    vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "");
    vi.stubEnv("OSRA_STAGING_AI_ALL_CHILDREN", "");
    vi.stubEnv("INTERNAL_HMAC_SECRET", SERVICE_SECRET);
    vi.stubEnv("AI_ENGINE_URL", "https://classifier.example.org");
    vi.stubEnv("VAULT_KEY", Buffer.alloc(32, 7).toString("base64"));
    reserve.mockResolvedValue({ allowed: true });
    classifier = vi.fn(async () => new Response(JSON.stringify({
      flagged: true, severity: "warning", categories: { sexual_content: 0.97 },
    })));
    vi.stubGlobal("fetch", classifier);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.device.findFirst.mockResolvedValue({ id: DEVICE.id });
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.parent.findMany.mockResolvedValue([]);
    prismaMock.consentRecord.findFirst.mockResolvedValue({ jurisdiction: "US", thirdPartySharing: true });
    prismaMock.alert.findUnique.mockResolvedValue(ALERT);
    app = await buildApp(async (server) => {
      await server.register(deviceRoutes, { prefix: "/devices" });
      await server.register(alertsRoutes, { prefix: "/alerts" });
    }, "/v1");
  });

  afterEach(async () => {
    vi.unstubAllGlobals();
    vi.unstubAllEnvs();
    await app.close();
  });

  function report(payload: unknown = { domain: HOST }, signer: "device" | "service" | "none" = "device") {
    const raw = JSON.stringify(payload);
    const signature = signer === "device" ? signV2(DEVICE_SECRET, raw)
      : signer === "service" ? signV2(SERVICE_SECRET, raw, { caller: "ai-engine" }) : {};
    return app.inject({
      method: "POST", url: "/v1/devices/dev-1/suggestive-site-visit", payload: raw,
      headers: {
        ...deviceHeader(app), ...signature, "x-device-id": DEVICE.id,
        "content-type": "application/json",
      },
    });
  }

  function block(payload: object = {}) {
    return app.inject({ method: "POST", url: "/v1/alerts/alert-1/block-site", headers: authHeader(app), payload });
  }

  it("requires both flags before advertising or accepting a report, and hides existing rows while off", async () => {
    // Mutant: expose/accept with one flag alone, or create a parallel ungated feed.
    for (const gate of ["SITE_NAMES_ENABLED", "SUGGESTIVE_SITE_ALERTS_ENABLED"]) {
      vi.stubEnv(gate, "false");
      expect((await report()).statusCode).toBe(404);
      expect((await block()).statusCode).toBe(404);
      expect((await filterAgentRules(CHILD.id, {}))).toMatchObject({ suggestiveSiteAlerts: false });
      await app.inject({ method: "GET", url: "/v1/alerts", headers: authHeader(app) });
      expect(prismaMock.alert.findMany).toHaveBeenLastCalledWith(expect.objectContaining({
        where: expect.objectContaining({ NOT: { category: "suggestive_site" } }),
      }));
      vi.stubEnv(gate, "true");
    }
    expect(await filterAgentRules(CHILD.id, {})).toMatchObject({ suggestiveSiteAlerts: true });
    expect(classifier).not.toHaveBeenCalled();
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("requires the enrolled device's signature, a domain-only body and active consent", async () => {
    // Mutant: accept any signature/JWT, ignore unknown fields, or classify after consent withdrawal.
    expect((await report(undefined, "none")).statusCode).toBe(401);
    expect((await report(undefined, "service")).statusCode).toBe(401);
    expect((await report({ domain: HOST, title: "untrusted title" })).statusCode).toBe(400);
    expect((await report({ domain: "https://example.org/path?private=x" })).statusCode).toBe(400);
    prismaMock.consentRecord.findFirst.mockResolvedValue(null);
    expect((await report()).statusCode).toBe(428);
    expect(classifier).not.toHaveBeenCalled();
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("does not send a pending, protection-removed, or already blocked visit to the classifier", async () => {
    // Mutant: read an enrollment's body before establishing that collection is active.
    prismaMock.device.findUnique.mockResolvedValue({ ...DEVICE, pairedAt: null });
    expect((await report()).statusCode).toBe(404);
    prismaMock.device.findUnique.mockResolvedValue({ ...DEVICE, protectionRemovedAt: new Date() });
    expect((await report()).statusCode).toBe(404);
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, ruleSet: { ...RULES, blockedDomains: [HOST] } });
    expect((await report({ domain: "www.example.org" })).statusCode).toBe(202);
    expect(classifier).not.toHaveBeenCalled();
  });

  it("uses only the canonical domain and stores a localized warning for the family-local day", async () => {
    // Mutant: carry client text into a push or omit one of the server-owned localization keys.
    prismaMock.alert.create.mockImplementation(async ({ data }) => ({ id: ALERT.id, ...data }));
    expect((await report({ domain: "EXAMPLE.org." })).json()).toEqual({ accepted: true });
    const [url, request] = classifier.mock.calls[0];
    expect(url).toBe("https://classifier.example.org/analyze");
    expect(JSON.parse(request.body)).toMatchObject({ context: "web", text: HOST });
    expect(request.redirect).toBe("error");
    const create = prismaMock.alert.create.mock.calls[0][0].data;
    expect(create).toMatchObject({
      childId: CHILD.id, familyId: CHILD.familyId, severity: "warning", category: "suggestive_site",
      metadata: {
        domain: HOST, titleKey: "alertTitleSuggestiveSite", bodyKey: "alertBodySuggestiveSite",
        bodyParams: { childName: CHILD.displayName, site: HOST },
      },
    });
    expect(create.body).not.toContain(HOST);
    expect(JSON.stringify(buildParentAlertMessage("ios", create))).not.toContain(HOST);
    expect(notifyParentsOfAlert).toHaveBeenCalledTimes(1);
    expect(prismaMock.$queryRaw.mock.calls.some(([chunks]) => chunks.join("").includes('FROM "Child"') &&
      chunks.join("").includes("FOR UPDATE"))).toBe(true);
    // The second enrolled device shares the child/domain/day claim, without a device ID in the alert key.
    prismaMock.alert.findFirst.mockResolvedValue({ id: ALERT.id, ...create });
    prismaMock.device.findUnique.mockResolvedValue({ ...DEVICE, id: "dev-2" });
    const raw = JSON.stringify({ domain: HOST });
    const duplicate = await app.inject({
      method: "POST", url: "/v1/devices/dev-2/suggestive-site-visit", payload: raw,
      headers: {
        ...deviceHeader(app, { deviceId: "dev-2", childId: CHILD.id, familyId: CHILD.familyId }),
        ...signV2(DEVICE_SECRET, raw), "content-type": "application/json", "x-device-id": "dev-2",
      },
    });
    expect(duplicate.statusCode).toBe(202);
    expect(prismaMock.alert.findFirst).toHaveBeenLastCalledWith({
      where: { deviceId: null, category: "suggestive_site", dedupeKey: create.dedupeKey },
    });
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    expect(notifyParentsOfAlert).toHaveBeenCalledTimes(1);
  });

  it("fails quiet without sharing consent or when a provider times out or does not clearly flag adult content", async () => {
    // Mutant: promote an unrelated verdict, uncalibrated score, or provider failure to a warning.
    prismaMock.consentRecord.findFirst.mockResolvedValueOnce({ jurisdiction: "US", thirdPartySharing: false });
    expect((await report()).statusCode).toBe(202);
    expect(classifier).not.toHaveBeenCalled();
    classifier
      .mockRejectedValueOnce(new Error("provider timeout"))
      .mockResolvedValueOnce(Response.json({ flagged: true, categories: { violence: 0.99 } }))
      .mockResolvedValueOnce(Response.json({ flagged: true, categories: { sexual_content: 0.89 } }));
    for (const domain of ["timeout.example.org", "wrong-label.example.org", "low-signal.example.org"]) {
      expect((await report({ domain })).statusCode).toBe(202);
    }
    expect(classifier).toHaveBeenCalledTimes(3);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("accepts validated Stockholm receipts and observes the existing staging cap", async () => {
    // Mutant: silently route staging to the ordinary provider, or ignore the validated private receipt.
    const env = {
      OSRA_DEPLOYMENT_SCOPE: "staging",
      OSRA_STAGING_QA_ANALYZER_ENABLED: "1",
      OSRA_STAGING_AI_ALL_CHILDREN: "1",
      OSRA_STAGING_QA_ENGINE: "own",
      OSRA_OWN_MODEL_REGION: "eu-north-1",
      AWS_REGION: "eu-north-1",
      OSRA_STAGING_QA_ANALYZER_URL: "http://qa-ai.osra.internal:8000",
    };
    for (const [name, value] of Object.entries(env)) vi.stubEnv(name, value);
    prismaMock.alert.create.mockImplementation(async ({ data }) => ({ id: ALERT.id, ...data }));
    reserve.mockResolvedValueOnce({ allowed: false, reason: "family" });
    expect((await report({ domain: "quota.example.org" })).statusCode).toBe(202);
    expect(classifier).not.toHaveBeenCalled();
    classifier.mockImplementationOnce(async (_url, request) => {
      const body = JSON.parse(request.body);
      expect(body.text).toBe(HOST);
      return Response.json({
        trace_id: body.trace_id, mode: "own", region: "eu-north-1",
        outcomes: { own: {
          status: "scored", model: "v9b", flagged: true, severity: "warning",
          categories: { cyberbullying: 0, self_harm: 0, grooming: 0, violence: 0, sexual_content: 0.94, substance_use: 0, hate_speech: 0 },
          flagged_categories: ["sexual_content"],
        } },
      });
    });
    expect((await report()).statusCode).toBe(202);
    expect(String(classifier.mock.calls[0]?.[0])).toBe("http://qa-ai.osra.internal:8000/analyze/staging-qa");
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
  });

  it("blocks only the alert's domain, increments the rules once, and replays sync for both devices on retry", async () => {
    // Mutant: trust a caller-supplied domain, drop existing domains, or update only the alerting device.
    let row = { childId: CHILD.id, ...RULES, blockedDomains: ["existing.example.org"], allowedDomains: [HOST], rulesVersion: 8 };
    prismaMock.child.findUnique.mockImplementation(async () => ({ ...CHILD, ruleSet: row }));
    prismaMock.ruleSet.findUnique.mockImplementation(async () => row);
    prismaMock.ruleSet.upsert.mockImplementation(async ({ update }) => {
      row = { ...row, ...update, rulesVersion: row.rulesVersion + update.rulesVersion.increment };
      return row;
    });
    prismaMock.device.findMany.mockResolvedValue([{ id: "dev-1" }, { id: "dev-2" }]);
    expect((await block({ domain: "caller-supplied.example.org" })).statusCode).toBe(400);
    expect((await block()).json()).toEqual({ blocked: true });
    expect((await block()).json()).toEqual({ blocked: true });
    expect(row).toMatchObject({ blockedDomains: ["existing.example.org", HOST], allowedDomains: [], rulesVersion: 9 });
    expect(prismaMock.ruleSet.upsert).toHaveBeenCalledTimes(1);
    const fanOut = JSON.stringify(prismaMock.deviceCommand.create.mock.calls);
    expect(fanOut).toContain("dev-1");
    expect(fanOut).toContain("dev-2");
  });

  it("rejects cross-family, permission-limited and invalid alerts and honors another explicit allow policy", async () => {
    // Mutant: the notification becomes a way around family or rules-editor permissions.
    prismaMock.alert.findUnique.mockResolvedValueOnce({ ...ALERT, familyId: "other-family" });
    expect((await block()).statusCode).toBe(403);
    prismaMock.alert.findUnique.mockResolvedValueOnce({ ...ALERT, category: "web_threat" });
    expect((await block()).statusCode).toBe(404);
    prismaMock.alert.findUnique.mockResolvedValueOnce({ ...ALERT, metadata: { domain: "www.example.org" } });
    prismaMock.child.findUnique.mockResolvedValueOnce({ ...CHILD, ruleSet: { ...RULES, allowedDomains: [HOST] } });
    expect((await block()).json()).toEqual({ error: "site_allow_rule_conflict" });
    prismaMock.parent.findUnique.mockResolvedValue({
      id: "parent-1", familyId: "fam-1", role: "co-parent", permissions: ["alerts"], sessionVersion: 0,
    });
    expect((await block()).statusCode).toBe(403);
    expect(prismaMock.ruleSet.upsert).not.toHaveBeenCalled();
  });
});

describe("#1817 domain and list policy", () => {
  it("rejects addresses and non-site hosts before accepting a canonical public-style DNS name", () => {
    // Mutant: hostOf-style parsing permits private addresses and elides a URL path.
    for (const host of ["http://example.org", "example.org/private", "127.0.0.1", "localhost",
      "auth.local", "instrument.internal", "connectivitycheck.gstatic.com", "sub.osratech.com"]) {
      expect(canonicalVisitDomain(host)).toBeNull();
    }
    expect(canonicalVisitDomain("WWW.Example.org.")).toBe("www.example.org");
  });

  it("refuses a full block list without replacing other site rules", () => {
    // Mutant: silently cut the existing policy to fit an insertion.
    const maximum = Array.from({ length: 1000 }, (_, i) => `host${i}.example.org`);
    expect(siteBlockUpdate(HOST, maximum, [])).toEqual({ status: "limit" });
    expect(siteBlockUpdate(maximum[0], maximum, [])).toMatchObject({ status: "blocked", changed: false });
  });
});
