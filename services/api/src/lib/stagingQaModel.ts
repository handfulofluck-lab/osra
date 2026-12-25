import type { ProviderMode } from "./stagingProviderOutcomes.js";
import { createHash, randomUUID } from "node:crypto";
import { normalizeSocialMonitoring } from "./ruleSync.js";
import { DEFAULT_IN_APP_SEARCH_ENABLED } from "./defaultRules.js";

export const STAGING_QA_MODEL = "openai.gpt-oss-20b-1:0";
export const STAGING_QA_REGION = "eu-central-1";

export type StagingQaModel = {
  endpoint: URL;
  expiresAt: number;
  traceId: string;
  fixtureNumber: number | null;
  providerMode?: ProviderMode;
  allChildren?: true;
  hybridSecondLook?: true;
};

// App keys emitted by Android MonitoredApps.appKeyFor plus SMS (#1435, full flavor only).
const ANDROID_MONITORED_APPS = new Set([
  "whatsapp", "instagram", "tiktok", "snapchat", "twitter", "discord",
  "roblox", "line", "youtube", "telegram", "reddit", "messenger", "sms",
]);

type Capture = {
  device: { id: string; childId: string } | null | undefined;
  deviceId: string | undefined;
  childId: string;
  app: string;
  source: string | undefined;
  text: string;
  socialMonitoring?: unknown;
};

export function stagingQaModelEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.OSRA_DEPLOYMENT_SCOPE === "staging" && env.OSRA_STAGING_QA_ANALYZER_ENABLED === "1";
}

export function stagingAiAllChildrenEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  const hybridFlag = env.OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED ?? "0";
  return env.OSRA_STAGING_AI_ALL_CHILDREN === "1" && stagingQaModelEnabled(env) &&
    env.OSRA_STAGING_QA_ENGINE === "own" && env.OSRA_OWN_MODEL_REGION === "eu-north-1" &&
    (env.AWS_REGION ?? "eu-north-1") === "eu-north-1" && hybridFlag === "0";
}

export function assertStagingAiScope(env: NodeJS.ProcessEnv = process.env): void {
  if (env.OSRA_STAGING_AI_ALL_CHILDREN === "1" && env.OSRA_DEPLOYMENT_SCOPE !== "staging") {
    throw new Error("OSRA_STAGING_AI_ALL_CHILDREN requires staging deployment scope");
  }
}

function parseStagingQaScreenApps(raw: string | undefined): Set<string> | null {
  if (raw === undefined) return null;
  const trimmed = raw.trim();
  if (!trimmed) return new Set();
  const apps = trimmed.split(",").map((app) => app.trim());
  if (!apps.every((app) => ANDROID_MONITORED_APPS.has(app))) return new Set();
  return new Set(apps);
}

function eligibleCaptureSource(
  capture: Capture,
  androidSources: string | undefined,
  screenAppsRaw?: string,
): boolean {
  const screenApps = parseStagingQaScreenApps(screenAppsRaw);
  if (androidSources === undefined || androidSources === "0") {
    if (capture.source === "notification") return capture.app === "whatsapp";
    if (capture.source === "screen") return screenApps !== null && screenApps.has(capture.app);
    return false;
  }
  if (androidSources !== "1" || !ANDROID_MONITORED_APPS.has(capture.app)) return false;
  if (capture.app === "sms") {
    if (capture.source !== "sms") return false;
  } else {
    if (capture.source !== "screen" && capture.source !== "notification") return false;
    if (capture.source === "screen" && screenApps !== null && !screenApps.has(capture.app)) return false;
  }
  const rules = capture.socialMonitoring;
  return typeof rules === "object" && rules !== null && Object.hasOwn(rules, capture.app) &&
    (rules as Record<string, unknown>)[capture.app] === true;
}

function privateAnalyzerUrl(env: NodeJS.ProcessEnv, allChildren: boolean): URL | null {
  let endpoint: URL;
  try {
    endpoint = new URL(env.OSRA_STAGING_QA_ANALYZER_URL ?? "");
  } catch {
    return null;
  }
  const privateHost = allChildren ? /\.internal$/ : /\.(?:internal|local)$/;
  if (!["https:", "http:"].includes(endpoint.protocol) || !privateHost.test(endpoint.hostname) ||
      endpoint.username || endpoint.password || endpoint.search || endpoint.hash || endpoint.pathname !== "/") return null;
  endpoint.pathname = "/analyze/staging-qa";
  return endpoint;
}

/**
 * The longest text our own models take, in UTF-16 units (`text.length`). They read it in parts. The engine's
 * `MAX_TEXT_CHARS` (`staging_own_model.py`) is the same number of code points, so it takes every text that passes here.
 */
export const OWN_MODEL_MAX_TEXT_CHARS = 16_000;
const FIXTURE_MAX_TEXT_BYTES = 1024;

/** Select the private analyzer for a paired capture under the enabled staging mode. */
export function stagingQaModel(capture: Capture, env: NodeJS.ProcessEnv = process.env, now = Date.now()): StagingQaModel | null {
  if (!stagingQaModelEnabled(env) || !capture.device || !capture.deviceId || !capture.childId ||
      capture.device.id !== capture.deviceId || capture.device.childId !== capture.childId ||
      !capture.text) return null;

  if (env.OSRA_STAGING_AI_ALL_CHILDREN === "1") {
    if (!stagingAiAllChildrenEnabled(env) || !capture.text.trim() || capture.text.length > OWN_MODEL_MAX_TEXT_CHARS || !eligibleCaptureSource(capture, "1", env.OSRA_STAGING_QA_SCREEN_APPS)) return null;
    const endpoint = privateAnalyzerUrl(env, true);
    if (!endpoint) return null;
    return { endpoint, expiresAt: Infinity, traceId: randomUUID(), fixtureNumber: null, providerMode: "own", allChildren: true };
  }

  if (Buffer.byteLength(capture.text, "utf8") > FIXTURE_MAX_TEXT_BYTES || capture.deviceId !== env.OSRA_STAGING_QA_DEVICE_ID ||
      capture.childId !== env.OSRA_STAGING_QA_CHILD_ID ||
      !eligibleCaptureSource(capture, env.OSRA_STAGING_QA_ANDROID_SOURCES, env.OSRA_STAGING_QA_SCREEN_APPS)) return null;

  const expiration = env.OSRA_STAGING_QA_EXPIRES_AT ?? "";
  const expiresAt = Date.parse(expiration);
  if (!expiration.endsWith("Z") || !(now < expiresAt && expiresAt <= now + 60 * 60 * 1000)) return null;

  const allowPairText = env.OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT ?? "0";
  if (allowPairText !== "0" && allowPairText !== "1") return null;
  let fixtureNumber: number | null = null;
  if (allowPairText === "0") {
    const digests = (env.OSRA_STAGING_QA_FIXTURE_SHA256 ?? "").split(",").map((digest) => digest.trim());
    if (digests.length > 8 || !digests.every((digest) => /^[a-f0-9]{64}$/.test(digest))) return null;
    const fixture = digests.indexOf(createHash("sha256").update(capture.text, "utf8").digest("hex"));
    if (fixture === -1) return null;
    fixtureNumber = fixture + 1;
  }

  const endpoint = privateAnalyzerUrl(env, false);
  if (!endpoint) return null;
  const providerMode = env.OSRA_STAGING_QA_ENGINE;
  if (providerMode !== undefined && providerMode !== "own" && providerMode !== "bedrock" && providerMode !== "both") return null;
  const hybridFlag = env.OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED ?? "0";
  if (hybridFlag !== "0" && hybridFlag !== "1") return null;
  const hybridSecondLook = providerMode === "own" && hybridFlag === "1" ? true : undefined;
  return { endpoint, expiresAt, traceId: randomUUID(), fixtureNumber, providerMode, ...(hybridSecondLook ? { hybridSecondLook } : {}) };
}

/** Absolute cutoff for an already validated staging capture. */
export function stagingQaDeadline(qa: StagingQaModel, batchDeadline: number, now: number): number {
  if (qa.providerMode === "own") return Math.min(qa.expiresAt, now + 10000, batchDeadline);
  return Math.min(qa.expiresAt, now + 2600);
}

type ContentCapture = {
  device: { id: string; childId: string } | null | undefined;
  deviceId: string | undefined;
  childId: string;
  kind: "web_search" | "youtube" | "in_app_search";
  text: string;
  socialMonitoring?: unknown;
};

/**
 * Select the private Stockholm own-model analyzer for a paired search or YouTube watch capture
 * when broad consented staging own-model scoring (`OSRA_STAGING_AI_ALL_CHILDREN=1`) is armed.
 */
export function stagingQaContentModel(
  capture: ContentCapture,
  env: NodeJS.ProcessEnv = process.env,
): StagingQaModel | null {
  if (
    !stagingAiAllChildrenEnabled(env) ||
    !capture.device ||
    !capture.childId ||
    capture.device.childId !== capture.childId ||
    (capture.deviceId && capture.device.id !== capture.deviceId) ||
    !capture.text ||
    !capture.text.trim() ||
    capture.text.length > OWN_MODEL_MAX_TEXT_CHARS
  ) {
    return null;
  }
  const normalized = normalizeSocialMonitoring(capture.socialMonitoring);
  if (capture.kind === "in_app_search") {
    const enabled = typeof normalized.in_app_search === "boolean"
      ? normalized.in_app_search
      : DEFAULT_IN_APP_SEARCH_ENABLED;
    if (!enabled) return null;
  } else if (normalized[capture.kind] === false) {
    return null;
  }
  const endpoint = privateAnalyzerUrl(env, true);
  if (!endpoint) return null;
  return {
    endpoint,
    expiresAt: Infinity,
    traceId: randomUUID(),
    fixtureNumber: null,
    providerMode: "own",
    allChildren: true,
  };
}
