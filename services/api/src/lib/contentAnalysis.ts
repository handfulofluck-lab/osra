import type { FastifyRequest } from "fastify";
import { isValidTimeZone } from "./digestSchedule.js";
import {
  failedProviders,
  readOwnScanScoreReceipt,
  readProviderAnalysis,
  readProviderModelSnapshot,
  type OwnScanScoreReceipt,
  type ProviderModelSnapshot,
  type ProviderReceipts,
} from "./stagingProviderOutcomes.js";
import { reserveStagingAiCall } from "./stagingAiQuota.js";
import { stagingQaDeadline, type StagingQaModel } from "./stagingQaModel.js";
import { capConcerns } from "./urgentConcerns.js";

const AI_TIMEOUT_MS = 5000;

export type Severity = "info" | "warning" | "critical";
export interface Verdict { flagged: boolean; severity: Severity; concernTypes: string[] }
export type ContentAnalysis = {
  verdict: Verdict | null;
  attempted: boolean;
  providers?: ProviderReceipts;
  model?: ProviderModelSnapshot;
  ownScore?: OwnScanScoreReceipt;
  adultConfidence?: number;
};

function adultConfidence(categories: Record<string, unknown>): number {
  const scores = [categories.sexual_content, categories.adult_content];
  return Math.max(0, ...scores.filter((score): score is number =>
    typeof score === "number" && Number.isFinite(score) && score >= 0 && score <= 1,
  ));
}

function aiVerdictFrom(data: unknown): Verdict | null {
  const d = data as { flagged?: unknown; severity?: unknown; categories?: unknown } | null;
  if (!d || typeof d.flagged !== "boolean") return null;
  const severity: Severity = d.severity === "info" || d.severity === "warning" || d.severity === "critical"
    ? d.severity
    : "warning";
  const categories = (d.categories ?? {}) as Record<string, unknown>;
  const concernTypes = capConcerns(Object.entries(categories)
    .filter(([k, v]) => k !== "safe" && typeof v === "number" && v >= 0.5)
    .sort((a, b) => Number(b[1]) - Number(a[1]))
    .map(([k]) => k), 3);
  if (d.flagged && concernTypes.length === 0) concernTypes.push("ai_concern");
  return { flagged: d.flagged, severity, concernTypes };
}

async function analyzeContentWithAi(text: string, context: "search" | "web", childAge: number | undefined, rejectRedirects: boolean): Promise<Pick<ContentAnalysis, "verdict" | "adultConfidence">> {
  const base = process.env.AI_ENGINE_URL;
  if (!base) return { verdict: null };
  try {
    const res = await fetch(`${base.replace(/\/$/, "")}/analyze`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ text, context, ...(childAge !== undefined ? { child_age: childAge } : {}) }),
      ...(rejectRedirects ? { redirect: "error" } : {}),
      signal: AbortSignal.timeout(AI_TIMEOUT_MS),
    });
    if (!res.ok) return { verdict: null };
    const data = await res.json();
    const verdict = aiVerdictFrom(data);
    return {
      verdict,
      adultConfidence: verdict?.flagged ? adultConfidence(data.categories ?? {}) : 0,
    };
  } catch {
    return { verdict: null };
  }
}

function localDay(now: Date, timeZone: string): string {
  const zone = isValidTimeZone(timeZone) ? timeZone : "UTC";
  return new Intl.DateTimeFormat("en-CA", { timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit" }).format(now);
}

async function analyzeStagingContent(text: string, qa: StagingQaModel): Promise<ContentAnalysis> {
  const providerMode = qa.providerMode ?? "own";
  let receivedResponse = false;
  const failure = (attempted: boolean, reason: "unavailable" | "timeout"): ContentAnalysis => ({
    ...failedProviders(providerMode, reason),
    attempted,
  });
  const now = Date.now();
  const deadline = stagingQaDeadline(qa, Infinity, now);
  if (deadline <= now) return failure(false, "timeout");
  try {
    const res = await fetch(qa.endpoint, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        text,
        trace_id: qa.traceId,
        include_provider_outcomes: true,
        consented_staging: true,
      }),
      redirect: "error",
      signal: AbortSignal.timeout(deadline - now),
    });
    receivedResponse = true;
    if (!res.ok) return failure(true, res.status === 408 || res.status === 504 ? "timeout" : "unavailable");
    const scored = await res.json();
    if (Date.now() >= deadline) return failure(true, "timeout");
    if (scored?.region !== "eu-north-1") return failure(true, "unavailable");
    const analysis = readProviderAnalysis(scored, providerMode, qa.traceId);
    return {
      ...analysis,
      attempted: true,
      model: readProviderModelSnapshot(scored, analysis.providers.own),
      ownScore: readOwnScanScoreReceipt(scored, analysis.providers.own),
      adultConfidence: Math.max(0, ...Object.values(analysis.providers).map((receipt) =>
        receipt.status === "scored" && receipt.flagged ? adultConfidence(receipt.categories) : 0,
      )),
    };
  } catch (err) {
    const name = (err as { name?: string } | null)?.name;
    const timedOut = name === "TimeoutError" || name === "AbortError";
    return failure(timedOut || receivedResponse, timedOut ? "timeout" : "unavailable");
  }
}

export async function analyzeContentCapture(params: {
  text: string;
  context: "search" | "web";
  childAge: number | undefined;
  familyId: string;
  timeZone: string;
  qa: StagingQaModel | null;
  log?: FastifyRequest["log"];
  rejectRedirects?: boolean;
}): Promise<ContentAnalysis> {
  const { text, context, childAge, familyId, timeZone, qa, log } = params;
  const now = new Date();
  const reservation = qa?.allChildren
    ? await reserveStagingAiCall(familyId, localDay(now, timeZone), now)
    : undefined;
  if (reservation?.log) {
    log?.warn(
      { reason: reservation.reason, familyCount: reservation.familyCount, globalCount: reservation.globalCount },
      "staging content AI daily cap reached",
    );
  }
  const stagingOrInvalidBroadFlag =
    process.env.OSRA_DEPLOYMENT_SCOPE === "staging" ||
    process.env.OSRA_STAGING_AI_ALL_CHILDREN === "1";
  if (qa && reservation?.allowed !== false) {
    return analyzeStagingContent(text, qa);
  }
  if (stagingOrInvalidBroadFlag) {
    return { verdict: null, attempted: false };
  }
  const result = await analyzeContentWithAi(text, context, childAge, params.rejectRedirects === true);
  return { ...result, attempted: Boolean(process.env.AI_ENGINE_URL) };
}
