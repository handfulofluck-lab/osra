/**
 * The one client for the private AI engine's `/analyze` (ADR-0077 D2, D2a, D4; #1963), used by the social
 * scan and by the content path (search, YouTube, site assessment).
 *
 * Every capture gets an `aiStatus` that says whether OSRA's model answered. It is separate from `path`,
 * which says which layer decided the verdict: "the model said safe and a keyword caught it" is `inferred`.
 *
 * `OSRA_AI_ACCEPTED_CONFIG_SHA256` lists the serving configurations this API accepts, and production
 * requires it (`scripts/check-production-taskdef.mjs`). When it is set, an answer without that exact
 * identity has no verdict: the caller keeps its local protection and the result counts as degraded.
 */
export type Severity = "info" | "warning" | "critical";
export interface Verdict { flagged: boolean; severity: Severity; concernTypes: string[] }

export type ModelSnapshot = {
  modelVersion: string | null;
  lang: string | null;
  topCategory: string | null;
  topScore: number | null;
  cutoff: number | null;
  path: "own" | "hybrid_second_look" | "rules" | null;
};

export type DegradedReason = "timeout" | "unavailable" | "identity_mismatch" | "inference_error" | "engine_rules";
export type SkippedReason = "quota" | "off" | "language_not_determined";
export type AiStatus =
  | { aiStatus: "inferred"; route: string | null; modelVersion: string | null; servingConfigSha256: string | null }
  | { aiStatus: "degraded"; reason: DegradedReason; route: string | null }
  | { aiStatus: "skipped"; reason: SkippedReason };

export type EngineResult = {
  verdict: Verdict | null;
  attempted: boolean;
  status: AiStatus;
  model?: ModelSnapshot;
  adultConfidence?: number;
};

export type AiPath = "social" | "content";
type Log = { warn: (fields: object, msg: string) => void; info: (fields: object, msg: string) => void };

const AI_TIMEOUT_MS = 5000;
const SHA256 = /^[0-9a-f]{64}$/;
// The same grammar as the deployment check (`check-production-taskdef.mjs`): one digest, or two during an update.
const ACCEPTED_CONFIGS = /^[0-9a-f]{64}(,[0-9a-f]{64})?$/;
const OWN_MODEL = /^osra-own-[a-z0-9]+@[0-9a-f]{64}$/;
const LANGUAGES = new Set(["en", "ar", "fr", "id", "ms", "tr", "ur"]);

/** Logged once per capture the AI should have scored but did not (metric filter: ai_scoring_alarms.tf). */
export const AI_FALLBACK_LOG_MSG = "social AI scan fell back to rules";
export const CONTENT_AI_FALLBACK_LOG_MSG = "content AI check fell back to rules";
export const AI_RECOVERED_LOG_MSG = "AI scoring recovered";

function record(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value) ? value as Record<string, unknown> : {};
}

const text = (value: unknown): string | null => typeof value === "string" && value.length > 0 ? value : null;
const route = (value: unknown): string | null => typeof value === "string" && LANGUAGES.has(value) ? value : null;

/** The accepted configurations, or null when this API does not enforce an identity (development). */
function acceptedConfigs(): Set<string> | null {
  const raw = process.env.OSRA_AI_ACCEPTED_CONFIG_SHA256;
  if (raw === undefined) return null;
  // A list that is wrong anywhere accepts nothing. It never turns the check off.
  return new Set(ACCEPTED_CONFIGS.test(raw) ? raw.split(",") : []);
}

function harmfulScores(data: Record<string, unknown>): Array<[string, number]> {
  return Object.entries(record(data.categories))
    .filter((entry): entry is [string, number] =>
      entry[0] !== "safe" && typeof entry[1] === "number" && Number.isFinite(entry[1]))
    .sort((a, b) => b[1] - a[1]);
}

/** Normalize the engine's answer into a verdict; null when the payload is unusable. */
export function readEngineVerdict(value: unknown): Verdict | null {
  const data = record(value);
  if (typeof data.flagged !== "boolean") return null;
  const severity: Severity = data.severity === "info" || data.severity === "warning" || data.severity === "critical"
    ? data.severity
    : "warning";
  // OSRA's own models have a cut-off per language and category, so their flags name the concerns. Only an
  // answer without them is read at 0.5.
  const flags = Array.isArray(data.flagged_categories) ? new Set(data.flagged_categories) : null;
  const concernTypes = harmfulScores(data)
    .filter(([category, score]) => flags ? flags.has(category) : score >= 0.5)
    .slice(0, 3)
    .map(([category]) => category);
  if (data.flagged && concernTypes.length === 0) concernTypes.push("ai_concern");
  return { flagged: data.flagged, severity, concernTypes };
}

export function readEngineSnapshot(value: unknown): ModelSnapshot {
  const data = record(value);
  const top = harmfulScores(data)[0];
  return {
    modelVersion: text(data.model_version),
    lang: text(data.language),
    topCategory: top?.[0] ?? null,
    topScore: top?.[1] ?? null,
    cutoff: typeof data.cutoff === "number" && Number.isFinite(data.cutoff) ? data.cutoff : null,
    path: data.path === "own" || data.path === "hybrid_second_look" || data.path === "rules" ? data.path : null,
  };
}

function adultConfidence(data: Record<string, unknown>): number {
  const categories = record(data.categories);
  return Math.max(0, ...[categories.sexual_content, categories.adult_content].filter((score): score is number =>
    typeof score === "number" && Number.isFinite(score) && score >= 0 && score <= 1));
}

const degraded = (reason: DegradedReason, attempted: boolean, lang: string | null = null): EngineResult =>
  ({ verdict: null, attempted, status: { aiStatus: "degraded", reason, route: lang } });

export const skipped = (reason: SkippedReason): EngineResult =>
  ({ verdict: null, attempted: false, status: { aiStatus: "skipped", reason } });

/** The staging analyzer has its own receipts. This reads them into the same status. */
export function stagingAiStatus(ai: {
  verdict: Verdict | null;
  model?: ModelSnapshot;
  providers?: { own?: { status: string; reason?: string } };
}): AiStatus {
  const own = ai.providers?.own;
  if (own?.status === "uncertain") return { aiStatus: "skipped", reason: "language_not_determined" };
  if (ai.verdict === null) {
    return { aiStatus: "degraded", reason: own?.reason === "timeout" ? "timeout" : "unavailable", route: null };
  }
  return { aiStatus: "inferred", route: route(ai.model?.lang), modelVersion: ai.model?.modelVersion ?? null, servingConfigSha256: null };
}

function refusal(data: Record<string, unknown>): EngineResult {
  // Digits, emoji or a script OSRA has no model for. No model was expected to answer.
  if (data.reason === "language_not_determined") {
    return { verdict: null, attempted: true, status: { aiStatus: "skipped", reason: "language_not_determined" } };
  }
  const reason = data.reason === "timeout" || data.reason === "inference_error" || data.reason === "identity_mismatch" ? data.reason : "unavailable";
  return degraded(reason, true, route(data.route));
}

/**
 * Ask the engine once, with a 5 s timeout. Never throws: `verdict` is null on any failure.
 *
 * `attempted` is whether a request left this process, not whether it was answered (#897 review, Fable's
 * point a): a call that reached the engine and timed out was still paid for, and for a cost floor
 * under-counting is the unsafe direction.
 */
export async function askAiEngine(input: {
  text: string;
  context: "message" | "search" | "web";
  childAge?: number;
  rejectRedirects?: boolean;
}): Promise<EngineResult> {
  const base = process.env.AI_ENGINE_URL;
  if (!base) return degraded("unavailable", false);
  const accepted = acceptedConfigs();
  try {
    const res = await fetch(`${base.replace(/\/$/, "")}/analyze`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        text: input.text,
        context: input.context,
        // OSRA's own engine does not use the age, so production does not send it (Ahmed, #1985).
        ...(!accepted && input.childAge !== undefined ? { child_age: input.childAge } : {}),
      }),
      ...(input.rejectRedirects || accepted ? { redirect: "error" as const } : {}),
      signal: AbortSignal.timeout(AI_TIMEOUT_MS),
    });
    if (!res.ok) return refusal(record(await res.json().catch(() => null)));
    const data = record(await res.json());
    const model = readEngineSnapshot(data);
    const lang = route(data.language);
    const servingConfigSha256 = text(data.serving_config_sha256);
    if (accepted) {
      if (model.path === "rules") return degraded("engine_rules", true, lang);
      if (model.path !== "own" || !lang || !OWN_MODEL.test(model.modelVersion ?? "") ||
          !servingConfigSha256 || !accepted.has(servingConfigSha256)) {
        return degraded("identity_mismatch", true, lang);
      }
    }
    const verdict = readEngineVerdict(data);
    if (!verdict) return { ...degraded("inference_error", true, lang), model };
    return {
      verdict,
      attempted: true,
      model,
      adultConfidence: verdict.flagged ? adultConfidence(data) : 0,
      status: model.path === "rules"
        ? { aiStatus: "degraded", reason: "engine_rules", route: lang }
        : { aiStatus: "inferred", route: lang, modelVersion: model.modelVersion, servingConfigSha256 },
    };
  } catch (err) {
    // A connection that never opened (refused, DNS) cost nothing; one that opened and then ran past the
    // timeout was paid for. `AbortSignal.timeout` surfaces as TimeoutError, an aborted read as AbortError.
    const name = (err as { name?: string } | null)?.name;
    const timedOut = name === "TimeoutError" || name === "AbortError";
    return degraded(timedOut ? "timeout" : "unavailable", timedOut);
  }
}

/** Degraded routes of this process, as `path:language`. `*` is a failure whose language is unknown. */
const degradedRoutes = new Set<string>();

/**
 * Count a failure and report a recovery once. No line carries text, a contact or an id.
 *
 * A failure on one language clears only on a success for that language. A failure with no language (the
 * engine did not answer at all) clears on any success on the same path. A skipped call changes nothing.
 */
export function noteAiStatus(log: Log | undefined, path: AiPath, status: AiStatus, extra: object = {}): void {
  if (status.aiStatus === "skipped") return;
  if (status.aiStatus === "degraded") {
    degradedRoutes.add(`${path}:${status.route ?? "*"}`);
    log?.warn({ aiFallback: true, aiPath: path, reason: status.reason, route: status.route, ...extra },
      path === "social" ? AI_FALLBACK_LOG_MSG : CONTENT_AI_FALLBACK_LOG_MSG);
    return;
  }
  const cleared = ["*", ...(status.route ? [status.route] : [])].filter((key) => degradedRoutes.delete(`${path}:${key}`));
  if (cleared.length > 0) {
    // Without an accepted list (development) the engine's answer is not checked, so only a real identity is logged.
    const { modelVersion, servingConfigSha256 } = status;
    log?.info({ aiRecovered: true, aiPath: path, route: status.route,
      modelVersion: OWN_MODEL.test(modelVersion ?? "") ? modelVersion : null,
      servingConfigSha256: SHA256.test(servingConfigSha256 ?? "") ? servingConfigSha256 : null }, AI_RECOVERED_LOG_MSG);
  }
}

/** The two stored columns. Quality accounting reads these, never `path` alone (D4). */
export function aiStatusColumns(status: AiStatus): { aiStatus: AiStatus["aiStatus"]; aiReason: string | null } {
  return { aiStatus: status.aiStatus, aiReason: status.aiStatus === "inferred" ? null : status.reason };
}

export function resetAiStatusForTests(): void {
  degradedRoutes.clear();
}
