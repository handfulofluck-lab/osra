import type { FastifyRequest } from "fastify";
import {
  askAiEngine,
  noteAiStatus,
  skipped,
  stagingAiStatus,
  type AiStatus,
  type ModelSnapshot,
  type Severity,
  type Verdict,
} from "./aiEngine.js";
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

export type { Severity, Verdict };
export type ContentAnalysis = {
  verdict: Verdict | null;
  attempted: boolean;
  providers?: ProviderReceipts;
  model?: ProviderModelSnapshot | ModelSnapshot;
  status: AiStatus;
  ownScore?: OwnScanScoreReceipt;
  adultConfidence?: number;
};

function adultConfidence(categories: Record<string, unknown>): number {
  const scores = [categories.sexual_content, categories.adult_content];
  return Math.max(0, ...scores.filter((score): score is number =>
    typeof score === "number" && Number.isFinite(score) && score >= 0 && score <= 1,
  ));
}

function localDay(now: Date, timeZone: string): string {
  const zone = isValidTimeZone(timeZone) ? timeZone : "UTC";
  return new Intl.DateTimeFormat("en-CA", { timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit" }).format(now);
}

async function analyzeStagingContent(text: string, qa: StagingQaModel): Promise<Omit<ContentAnalysis, "status">> {
  const providerMode = qa.providerMode ?? "own";
  let receivedResponse = false;
  const failure = (attempted: boolean, reason: "unavailable" | "timeout"): Omit<ContentAnalysis, "status"> => ({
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

type CaptureParams = {
  text: string;
  context: "search" | "web";
  childAge: number | undefined;
  familyId: string;
  timeZone: string;
  qa: StagingQaModel | null;
  log?: FastifyRequest["log"];
  rejectRedirects?: boolean;
};

export async function analyzeContentCapture(params: CaptureParams): Promise<ContentAnalysis> {
  const analysis = await analyzeCapture(params);
  noteAiStatus(params.log, "content", analysis.status, { attempted: analysis.attempted });
  return analysis;
}

async function analyzeCapture(params: CaptureParams): Promise<ContentAnalysis> {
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
    const staged = await analyzeStagingContent(text, qa);
    return { ...staged, status: stagingAiStatus(staged) };
  }
  if (stagingOrInvalidBroadFlag) {
    return skipped(qa ? "quota" : "off");
  }
  return askAiEngine({ text, context, childAge, rejectRedirects: params.rejectRedirects });
}
