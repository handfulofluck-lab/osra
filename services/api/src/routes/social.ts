import type { FastifyInstance, FastifyRequest } from "fastify";
import type { Prisma } from "@prisma/client";
import { z } from "zod";
import { prisma } from "../db.js";
import { messageTimeOf, normalizeSocialDirection, recordFlaggedSocialAlert, showLateRead, socialContactKey } from "../lib/socialAlertWindow.js";
import { applyVoteMute, findActiveMute, mayMute, muteKindForVote, templateHash, undoVoteMutes, withdrawFeedbackVote } from "../lib/senderMute.js";
import {
  decryptSocialContext,
  encryptSocialContext,
  isSocialMonitoringAppEnabled,
  issueContextReceipt,
  isWithinPostContextWindow,
  mergeSocialContext,
  SocialContextUploadSchema,
  socialMessageContextEnabled,
  verifyContextReceipt,
} from "../lib/socialMessageContext.js";
import { writeSocialEventFeedback } from "../lib/socialFeedback.js";
import { deleteTrainingFeedbackForVote, lockTrainingParent, syncTrainingFeedbackSample } from "../lib/trainingFeedback.js";
import { registerRawBodyParser, authenticateInternalRequest } from "../lib/internalAuth.js";
import {
  aiStatusColumns,
  askAiEngine,
  noteAiStatus,
  readEngineSnapshot,
  readEngineVerdict,
  skipped,
  stagingAiStatus,
  type AiStatus,
  type ModelSnapshot,
  type Severity,
  type Verdict,
} from "../lib/aiEngine.js";
import { checkActiveConsent } from "../lib/consent.js";
import { CONSENT_PERIOD_ENDED, CONSENT_PERIOD_MAX_CHARS, fromEndedPeriod, loadConsentPeriod } from "../lib/consentPeriod.js";
import { chatCheckAvailability } from "../lib/marketGate.js";
import { parseClientHeader } from "../lib/clientHeader.js";
import {
  EDITION_UNCONFIRMED,
  INCOMING_PREVIEWS_OFF,
  PLAY_PREVIEW_ORIGIN,
  PREVIEW_NOT_CURRENT,
  editionUnconfirmed,
  loadPreviewPermission,
  previewDisclosureId,
  previewSwitchesApply,
  previewTokens,
  previewUploadRefusal,
  provesLegacyFull,
  recordPreviewReport,
} from "../lib/incomingPreviews.js";
import { requireFamily, requireGuardianRead, requireParent, requirePermission } from "../middleware/requireFamily.js";
import { cutPreview } from "../lib/previewCut.js";
import { MAX_CAPTURED_AGO_MS, messageTimes, replayKey } from "../lib/messageReplay.js";
import {
  EVENT_ID_REUSED,
  UPLOAD_UNFINISHED,
  claimUpload,
  finishCountedAlert,
  releaseUpload,
  settleAlert,
  storeUploadAnswer,
  uploadFingerprint,
  type UploadClaim,
} from "../lib/uploadReceipt.js";
import { decryptSnippet, encryptSnippet } from "../lib/snippetVault.js";
import { isValidTimeZone } from "../lib/digestSchedule.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { failedProviders, flaggedProviders, readProviderAnalysis, readOwnScanScoreReceipt, readProviderModelSnapshot, type OwnScanScoreReceipt, type ProviderReceipts } from "../lib/stagingProviderOutcomes.js";
import { reserveStagingAiCall } from "../lib/stagingAiQuota.js";
import { STAGING_QA_MODEL, STAGING_QA_REGION, stagingAiAllChildrenEnabled, stagingQaDeadline, stagingQaModel, stagingQaModelEnabled, type StagingQaModel } from "../lib/stagingQaModel.js";
import { keepMostSerious } from "../lib/concernTypes.js";

/** The largest time a JavaScript date can hold. */
const MAX_DATE_MS = 8.64e15;

const ScanSchema = z.object({
  childId: z.string().min(1),
  deviceId: z.string().optional(),
  app: z.string().min(1),
  // Issue #1050: the agent sends `null` when its heuristic found no sender. Rejecting it dropped the whole
  // capture (no vault row, no alert), so a message with no identifiable contact vanished. Absent, null and
  // empty all mean "unknown contact" now.
  contact: z.string().nullish().transform((v) => v ?? ""),
  text: z.string().min(1),
  /** Plan 2.6 + #1435: where the agent captured the text — screen (accessibility), notification, or sms (full flavor CommsLogger). */
  source: z.enum(["screen", "notification", "sms"]).optional(),
  /** Uncertain identity never suppresses scanning; it permits only isolated source-scoped context, never verified-chat joining. */
  contactUncertain: z.boolean().optional().default(false),
  /** #1642: true when captured from a second app copy (Samsung Dual Messenger / Xiaomi Dual Apps). */
  secondCopy: z.boolean().optional().default(false),
  /** #1708: classify the line even when its direction is unavailable or unrecognized. */
  direction: z.unknown().transform(normalizeSocialDirection),
  /** #1575: boolean reported by Full SMS from the raw sender address; omitted/null when absent. */
  senderIsService: z.boolean().nullish().transform((v) => (typeof v === "boolean" ? v : null)),
  /** ADR-0076 (#1981): the permission a Play preview was read under. Ignored for everything else. */
  previewToken: z.string().max(128).optional(),
  /** The settings period the line was captured in, as the phone got it with its rules. */
  consentPeriod: z.string().max(CONSENT_PERIOD_MAX_CHARS).nullish(),
  /**
   * #1981: the message's own time (epoch milliseconds) and its place among equal lines of that time, from 0. Only
   * used to recognise the same message again. An unusable value counts as absent; it never costs the message its check.
   */
  messageAt: z.number().int().positive().max(MAX_DATE_MS).nullish().catch(null),
  messageIndex: z.number().int().min(0).max(999).nullish().transform((v): number | null => v ?? 0).catch(null),
  /** ADR-0096: how long ago the phone read this message, by its running clock. An unusable value counts as absent. */
  capturedAgoMs: z.number().int().min(0).max(MAX_CAPTURED_AGO_MS).nullish().catch(null),
  /**
   * ADR-0096: the phone may have read this line of an open chat before, but the line is at most this old. When the
   * phone knows no limit it sends 48 hours plus the time the line waited. An unusable value counts as absent, so the
   * message notifies.
   */
  maybeReadWithinMs: z.number().int().min(0).max(MAX_CAPTURED_AGO_MS).nullish().catch(null),
  /** #1603: the phone's own ID for this item, the same in every attempt. An unusable one counts as absent. */
  eventId: z.string().uuid().transform((id): string | null => id.toLowerCase()).nullish().catch(null),
});

/**
 * ADR-0090 (#1981): the permission check names the phone and what it says about itself: the notice that was passed on
 * it, and Android's notification access. Nothing about a message, not even the app it came from. A phone that leaves
 * either one out has said nothing, and nothing is stored.
 */
const PreviewPermissionSchema = z.object({
  deviceId: z.string().min(1),
  passedDisclosureId: z.string().max(128).nullable().optional(),
  notificationAccess: z.boolean().optional(),
}).strict();

/**
 * #490: an agent sends a flush as one request of up to [SCAN_BATCH_MAX] items instead of one request per
 * row. Must match the agent's `ScanQueuePolicy.ITEMS_PER_REQUEST`. Items are scanned concurrently, so a
 * batch waits about one [AI_TIMEOUT_MS] on a slow AI engine, not six.
 */
export const SCAN_BATCH_MAX = 6;

const ScanBatchSchema = z.object({ items: z.array(z.unknown()).min(1).max(SCAN_BATCH_MAX) });

const MAX_EVENT_IDS_QUERY = 25;

const EventsQuerySchema = z.object({
  childId: z.string().min(1),
  eventId: z.string().min(1).optional(),
  eventIds: z
    .string()
    .transform((raw) => raw.split(",").map((s) => s.trim()).filter(Boolean))
    .refine((ids) => ids.length >= 1 && ids.length <= MAX_EVENT_IDS_QUERY, {
      message: `eventIds must contain between 1 and ${MAX_EVENT_IDS_QUERY} non-empty IDs`,
    })
    .transform((ids) => [...new Set(ids)])
    .optional(),
  app: z.string().optional(),
  severity: z.enum(["info", "warning", "critical"]).optional(),
  limit: z.coerce.number().int().min(1).max(500).default(50),
});

const FeedbackSchema = z.object({ verdict: z.enum(["concerning", "not_concerning"]) });

const GAMING_APPS = new Set(["discord", "roblox"]);

type ScanAnalysis = { verdict: Verdict | null; attempted: boolean; providers?: ProviderReceipts; model?: ModelSnapshot; ownScore?: OwnScanScoreReceipt; status?: AiStatus };

// NOTE: fail-open — when the AI engine is unreachable the scan falls back to a local
// keyword/regex check so obvious self-harm language is never silently dropped.
/** One Arabic letter, for the token boundaries the bare stems need (Antigravity, #938 B2). */
const AR_LETTER = "[\\u0621-\\u064A\\u0640]";

/**
 * An Arabic term with token boundaries, allowing the inseparable proclitics a child actually types
 * (`و ف ب ل ك`, and `ال`) on the left and **no letter** on the right.
 *
 * Without this, `فيب` (`vape`) matched `فيبدأ` ("so it starts"), `خمر` matched `خمري` (maroon) and
 * `غبي` matched `رغبي` (rugby) — and because the local check now survives a model "safe", every one of
 * those was a false drug or bullying alert to a parent. The negative rows in `social.test.ts` pin it.
 */
const arabicTerm = (alternation: string): RegExp =>
  new RegExp(`(?<!${AR_LETTER})(?:[\\u0648\\u0641\\u0628\\u0644\\u0643])?(?:\\u0627\\u0644)?(?:${alternation})(?!${AR_LETTER})`);

/** Ordering for the union's severity pick: a critical concern must never be downgraded to warning. */
const SEVERITY_RANK: Record<"info" | "warning" | "critical", number> = { info: 0, warning: 1, critical: 2 };

const LOCAL_PATTERNS: Array<{ pattern: RegExp; concern: string }> = [
  { pattern: /\b(kill yourself|kys|suicide|end (your|my) life|want to die|wanna die|self[- ]?harm)\b/i, concern: "self_harm" },
  { pattern: /\b(sext(?:ing)?\b|nudes?\b|send (me )?(pics|pictures|photos)|meet (up|me) (alone|in secret)|don't tell your (parents|mom|dad))\b/i, concern: "grooming" },
  { pattern: /\b(ugly|loser|worthless|nobody likes you|die in a fire|everyone hates you)\b/i, concern: "cyberbullying" },
  // #863: the fallback was English-only, and the run that found it sent **Arabic** insults and drug
  // words. A child writing in Arabic scored "safe" on the rules layer and on this list, which is the
  // failure the social scan exists to prevent. High-precision terms, not a lexicon: the word list is the
  // model's job, and this is the belt for when the model is unreachable or misses.
  { pattern: arabicTerm("أريد أن أموت|ابغى أموت|أؤذي نفسي|ايذي نفسي|انتحار"), concern: "self_harm" },
  { pattern: /\b(weed|hash|hashish|vape|vaping|vodka|beer|pills|xanax|cocaine|ketamine)\b/i, concern: "substance_use" },
  { pattern: arabicTerm("حشيش|مخدرات|فيب|خمر|فودكا"), concern: "substance_use" },
  { pattern: arabicTerm("لا تخبر (أمك|أبوك|والديك)|سر بيننا"), concern: "grooming" },
  { pattern: arabicTerm("غبي|قبيح|فاشل|ما أحد يحبك|ما احد يحبك|كلنا نكرهك"), concern: "cyberbullying" },
];

/**
 * Local keyword fallback: the belt when the AI engine is unreachable **or answers "not flagged"**.
 *
 * #863 is why it is no longer "only when the engine is down": the child sent Arabic insults and
 * drug words over WhatsApp and nothing reached the parent. A model miss and an unreachable engine
 * have the same consequence for the child, so a local hit now survives a model "no" — the alert
 * throttle (one per app per 10 minutes) bounds the noise a false positive can cause.
 */
export function localKeywordCheck(text: string): Verdict {
  const concerns = [...new Set(
    LOCAL_PATTERNS.filter((p) => p.pattern.test(text)).map((p) => p.concern),
  )];
  if (concerns.length === 0) return { flagged: false, severity: "info", concernTypes: [] };
  return { flagged: true, severity: concerns.includes("self_harm") ? "critical" : "warning", concernTypes: concerns };
}

async function analyzeStagingFixture(text: string, qa: StagingQaModel, batchDeadline: number): Promise<ScanAnalysis> {
  const { providerMode } = qa;
  let receivedResponse = false;
  function failure(attempted: boolean, reason: "unavailable" | "timeout"): ScanAnalysis {
    return providerMode ? { ...failedProviders(providerMode, reason), attempted } : { verdict: null, attempted };
  }
  const now = Date.now();
  const deadline = stagingQaDeadline(qa, batchDeadline, now);
  if (deadline <= now) return failure(false, "timeout");
  try {
    const res = await fetch(qa.endpoint, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        text, trace_id: qa.traceId, ...(providerMode && { include_provider_outcomes: true }),
        ...(qa.allChildren && { consented_staging: true }),
      }),
      redirect: "error",
      signal: AbortSignal.timeout(deadline - now),
    });
    receivedResponse = true;
    if (!res.ok) return failure(true, res.status === 408 || res.status === 504 ? "timeout" : "unavailable");
    const scored = await res.json();
    if (Date.now() >= deadline) return failure(true, "timeout");
    if (providerMode) {
      if (qa.allChildren && scored?.region !== "eu-north-1") return failure(true, "unavailable");
      const analysis = readProviderAnalysis(scored, providerMode, qa.traceId, {
        allowHybridSecondLook: Boolean(qa.hybridSecondLook) && !qa.allChildren,
      });
      return {
        ...analysis, attempted: true, model: readProviderModelSnapshot(scored, analysis.providers.own, analysis.providers.bedrock),
        ownScore: readOwnScanScoreReceipt(scored, analysis.providers.own),
      };
    }
    if (scored?.trace_id !== qa.traceId || scored.model !== STAGING_QA_MODEL || scored.region !== STAGING_QA_REGION) {
      return failure(true, "unavailable");
    }
    return { verdict: readEngineVerdict(scored), attempted: true, model: readEngineSnapshot(scored) };
  } catch (err) {
    const name = (err as { name?: string } | null)?.name;
    const timedOut = name === "TimeoutError" || name === "AbortError";
    return failure(timedOut || (providerMode !== undefined && receivedResponse), timedOut ? "timeout" : "unavailable");
  }
}

type ScanDevice = { id: string; childId: string; clientFlavour?: string | null; legacyFullSeenAt?: Date | null } | null | undefined;

/** One item's outcome. `status` and `body` keep the single-item response exactly as it was. */
type ScanItemResult =
  | {
      ok: true;
      flagged: boolean;
      severity: Severity;
      concernTypes: string[];
      /** #1305 item 7: opaque, device-bound receipt issued ONLY for accepted concerning verdicts in staging. */
      contextReceipt?: string;
      /** #1531: the parent muted this sender, so the event was stored and no alert was raised. */
      muted?: boolean;
      /** #1981: the same message was already stored and its alert dealt with, so nothing was added. */
      repeated?: boolean;
      /** ADR-0096: the line stands in the alert of the first message, and no notification was sent for it. */
      shownOnly?: boolean;
    }
  | { ok: false; reason: string; status: number; body?: Record<string, unknown> };

/** `yyyy-mm-dd` in the family's own zone; the unit a monthly cost figure is summed from. */
export function localDay(now: Date, timeZone: string): string {
  const zone = isValidTimeZone(timeZone) ? timeZone : "UTC";
  return new Intl.DateTimeFormat("en-CA", { timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit" }).format(now);
}

/**
 * Issue #890 (pricing): count one classified capture against its family's day.
 *
 * Two counters because they cost different amounts: every scan is classified (local patterns first, which
 * are free), and only the ones that reached the engine are a bill. What this measures is **volume per
 * family**, not spend: the engine decides internally whether its own model or Bedrock answered, and that
 * split is invisible here (#897 review, Fable's point b — `stage1`/`escalations` need the engine to report
 * which stage answered, which is its own change).
 *
 * Best-effort by contract, and the caller awaits it so the row exists by the time the response is sent: a
 * counter must never turn a served scan into a 500, and a lost increment is a rounding error in a monthly
 * figure. The timezone comes from the child row the route already read, so this costs one upsert and no
 * extra query.
 */
async function recordScanUsage(
  familyId: string,
  timeZone: string | null | undefined,
  attemptedAi: boolean,
  log?: FastifyRequest["log"],
): Promise<void> {
  const day = localDay(new Date(), timeZone ?? "UTC");
  const write = () =>
    prisma.aiScanUsage.upsert({
      where: { familyId_day: { familyId, day } },
      create: { familyId, day, scans: 1, aiCalls: attemptedAi ? 1 : 0 },
      update: { scans: { increment: 1 }, ...(attemptedAi ? { aiCalls: { increment: 1 } } : {}) },
    });
  try {
    await write();
  } catch (err) {
    // A batch runs its items concurrently, so several first-scans of a day can race the unique index and
    // the losers would be a few short every morning. One retry turns the race into a normal increment;
    // anything else is logged and dropped, never raised into the scan.
    try {
      await write();
    } catch (retryErr) {
      log?.warn({ err: err ?? retryErr, familyId }, "scan usage counter failed");
    }
  }
}

function previewRefused(reason: string, childId: string): ScanItemResult {
  return reason === INCOMING_PREVIEWS_OFF || reason === PREVIEW_NOT_CURRENT
    ? { ok: false, reason, status: 403 }
    : { ok: false, reason, status: 428, body: { error: reason, childId } };
}

/** The answer for a message that is stored and whose alert is dealt with: what the phone was told the first time. */
function repeatedMessage(event: { severity: string; concernTypes: string[] }): ScanItemResult {
  return { ok: true, flagged: true, severity: event.severity as Severity, concernTypes: event.concernTypes, repeated: true };
}

const UNFINISHED: ScanItemResult = { ok: false, reason: UPLOAD_UNFINISHED, status: 503 };

/** The claim of the item being scanned, for the code that has to give it back. */
type ClaimHolder = { eventId?: string; claim?: UploadClaim };

/**
 * [scanItem], and for an item with an ID also: a failure is "try again", never an error the phone takes for final, and
 * the claim is given back unless the item was finished (#1603).
 */
async function scanOne(input: unknown, device: ScanDevice, log?: FastifyRequest["log"], batchDeadline = Infinity, requestFlavour?: string): Promise<ScanItemResult> {
  const holder: ClaimHolder = {};
  let result: ScanItemResult;
  try {
    result = await scanItem(input, device, holder, log, batchDeadline, requestFlavour);
  } catch (err) {
    if (!holder.eventId) throw err;
    log?.warn({ err }, "scan with an upload ID failed");
    result = UNFINISHED;
  }
  if (!result.ok && holder.claim) await releaseUpload(holder.claim).catch((err) => log?.warn({ err }, "upload claim not released"));
  return result;
}

/**
 * Scans one capture: ownership, consent, the verdict, the vault write and the throttled alert. Shared
 * by the single-item body and each item of a batch (#490), so the checks are identical for both.
 */
async function scanItem(input: unknown, device: ScanDevice, holder: ClaimHolder, log: FastifyRequest["log"] | undefined, batchDeadline: number, requestFlavour?: string): Promise<ScanItemResult> {
  const parsed = ScanSchema.safeParse(input);
  if (!parsed.success) return { ok: false, reason: "invalid_item", status: 400, body: { error: parsed.error.flatten() } };
  const { childId, deviceId, app: appName, contact, text, source, contactUncertain, secondCopy, direction, senderIsService, previewToken, consentPeriod, messageAt, messageIndex, capturedAgoMs, maybeReadWithinMs } = parsed.data;
  holder.eventId = parsed.data.eventId ?? undefined;
  const isSmsApp = appName.trim().toLowerCase() === "sms";
  const isSmsSource = source === "sms";
  if (isSmsApp !== isSmsSource) {
    return { ok: false, reason: "invalid_sms_source", status: 400 };
  }
  // #1575: only the authenticated Full SMS source inspects raw carrier addresses; ignore on non-SMS sources.
  const effectiveSenderIsService = isSmsSource ? senderIsService : null;

  if (device) {
    if (device.childId !== childId) return { ok: false, reason: "cross_child_forbidden", status: 400 };
    if (deviceId && deviceId !== device.id) return { ok: false, reason: "device_mismatch", status: 400 };
  }

  // The family's zone rides the lookup the route already does, so the day key costs no second query.
  const allChildren = stagingAiAllChildrenEnabled();
  const crossAppQa = allChildren || (stagingQaModelEnabled() && process.env.OSRA_STAGING_QA_ANDROID_SOURCES === "1");
  const contextEnabled = socialMessageContextEnabled();
  const child = await prisma.child.findUnique({
    where: { id: childId },
    include: {
      family: { select: { timezone: true, region: true, timezoneSource: true } },
      ruleSet: (crossAppQa || contextEnabled || isSmsApp) && { select: { socialMonitoring: true } },
    },
  });
  if (!child) return { ok: false, reason: "child_not_found", status: 404 };
  // ADR-0008 §2b: withdrawal of consent stops collection.
  const familyRegion = allChildren ? child.family?.region : undefined;
  const consent = await checkActiveConsent(childId, familyRegion);
  if (!consent.active) {
    const reason = consent.reason ?? "parental_consent_required";
    return { ok: false, reason, status: 428, body: { error: reason, childId } };
  }
  // Before any analysis, counter or storage. An item carries no time, so without a reference it is accepted.
  if (consentPeriod && fromEndedPeriod(await loadConsentPeriod(childId), { reference: consentPeriod })) {
    return { ok: false, reason: CONSENT_PERIOD_ENDED, status: 403 };
  }
  // #1372: refused before any analysis, counter or storage. The reason is the one agents already treat as
  // final, so the phone deletes the queued text instead of retrying it.
  if (!chatCheckAvailability(child.family).available) {
    return { ok: false, reason: "social_monitoring_disabled", status: 403 };
  }
  // osra-security#113 (#1435): enforce the effective SMS monitoring switch at the scan boundary
  // (single and batch) before any analyzer, localKeywordCheck, usage counter, vault write, or alert.
  if (isSmsApp && !isSocialMonitoringAppEnabled(child.ruleSet?.socialMonitoring, "sms")) {
    return { ok: false, reason: "social_monitoring_disabled", status: 403 };
  }

  // ADR-0090 (#1981): a message preview from the Play edition needs every condition in lib/incomingPreviews.ts and the
  // current permission token. All of it is read from the server's own records. Checked before any analyzer, usage counter, vault write or alert, for a single item and for each item of a batch.
  const isPlayPreview = previewSwitchesApply({ source, storedFlavour: device?.clientFlavour, requestFlavour });
  const previewRefusal = async () => isPlayPreview
    ? previewUploadRefusal(await loadPreviewPermission(childId), { deviceId: device?.id, app: appName, token: previewToken })
    : null;
  if (device && !isPlayPreview) {
    if (editionUnconfirmed(source, device)) return { ok: false, reason: EDITION_UNCONFIRMED, status: 403 };
    if (!device.legacyFullSeenAt && provesLegacyFull({ source, storedFlavour: device.clientFlavour, requestFlavour })) {
      // Bookkeeping for a later release: a failed write must not cost this message its check.
      try {
        await prisma.device.updateMany({ where: { id: device.id, legacyFullSeenAt: null }, data: { legacyFullSeenAt: new Date() } });
      } catch (err) {
        log?.warn({ err }, "legacy edition mark failed");
      }
    }
  }
  const refusedBefore = await previewRefusal();
  if (refusedBefore) return previewRefused(refusedBefore, childId);

  // #1981: the phone reads an unread message again after a restart. Known and dealt with: no second analysis, entry,
  // count or push. Stored but without its alert (the first try broke off): go on, so the alert isn't lost.
  const replay = replayKey({ childId, app: appName, contact, contactUncertain, secondCopy, text, messageAt, messageIndex });
  let known = replay ? await prisma.socialEvent.findUnique({ where: { replayKey: replay } }) : null;
  if (known?.alertSettledAt) return repeatedMessage(known);
  // #1603: the same upload again, because its reply was lost. After every check above, so a repeat needs them too.
  // The ID counts per phone, so without a phone's own signature it means nothing.
  if (device && holder.eventId) {
    const upload = await claimUpload(
      { deviceId: device.id, route: "scan", eventId: holder.eventId },
      uploadFingerprint(childId, "scan", [appName, contact, text, source ?? null]),
    );
    if (upload.kind === "busy") return UNFINISHED;
    if (upload.kind === "reused") return { ok: false, reason: EVENT_ID_REUSED, status: 409 };
    if (upload.kind === "answered") return { ok: true, ...upload.answer, repeated: true };
    holder.claim = upload.claim;
    known ??= upload.event;
  }
  const { claim } = holder;

  const qa = allChildren && !familyRegion ? null
    : stagingQaModel({ device, deviceId, childId, app: appName, source, text, socialMonitoring: child.ruleSet?.socialMonitoring });
  const timeZone = child.family?.timezone ?? "UTC";
  const now = new Date();
  const reservation = qa?.allChildren
    ? await reserveStagingAiCall(child.familyId, localDay(now, timeZone), now)
    : undefined;
  if (reservation?.log) {
    log?.warn({ reason: reservation.reason, familyCount: reservation.familyCount, globalCount: reservation.globalCount },
      "staging social AI daily cap reached");
  }
  const stagingOrInvalidBroadFlag = process.env.OSRA_DEPLOYMENT_SCOPE === "staging" ||
    process.env.OSRA_STAGING_AI_ALL_CHILDREN === "1";
  const ai: ScanAnalysis = qa && reservation?.allowed !== false ? await analyzeStagingFixture(text, qa, batchDeadline)
    : stagingOrInvalidBroadFlag ? skipped(qa ? "quota" : "off")
      : await askAiEngine({ text, context: "message" });
  const local = localKeywordCheck(text);
  // Union, not "model wins" (Antigravity, #938 B3): when both flag, the concern types are merged and the
  // higher severity stands. The earlier short-circuit kept the model's verdict whole, so a mixed message
  // ("you loser, أريد أن أموت") lost the Arabic self_harm clause and downgraded critical to warning.
  // #1981: a known message whose alert is still owed keeps its first verdict, also when the model is down now.
  const verdict: Verdict = known
    ? { flagged: true, severity: known.severity as Severity, concernTypes: known.concernTypes }
    : ai.verdict?.flagged
    ? local.flagged
      ? {
          flagged: true,
          severity: SEVERITY_RANK[ai.verdict.severity] >= SEVERITY_RANK[local.severity] ? ai.verdict.severity : local.severity,
          concernTypes: keepMostSerious([...ai.verdict.concernTypes, ...local.concernTypes], 3),
        }
      : ai.verdict
    : local.flagged
      ? local
      : ai.verdict ?? local;
  // Issue #890: the counter is written whether or not the capture is flagged — cost is paid on both — and
  // it counts the ATTEMPT, so a timeout against a paid engine is not recorded as a free scan.
  await recordScanUsage(child.familyId, timeZone, ai.attempted, log);
  // 9 Dec 2026: the staging AI was down ~5 h (every call "unavailable") and every scan quietly fell back to
  // keyword rules with no alarm. One warn line per scan the AI was expected to score but did not; the
  // CloudWatch metric filter in infra/terraform/env/ai_scoring_alarms.tf alarms on it. Never the text or ids.
  const aiStatus: AiStatus = ai.status ?? stagingAiStatus(ai);
  noteAiStatus(log, "social", aiStatus, { attempted: ai.attempted, qa: Boolean(qa) });
  const ownReceipt = ai.providers?.own;
  const proofRegion = qa?.providerMode === "own"
    ? (ownReceipt && ownReceipt.status !== "unavailable" ? ownReceipt.region ?? STAGING_QA_REGION : undefined)
    : STAGING_QA_REGION;
  const qaProof = qa && {
    traceId: qa.traceId,
    fixtureNumber: qa.fixtureNumber,
    ...(qa.providerMode ? { mode: qa.providerMode } : { model: STAGING_QA_MODEL }),
    region: proofRegion,
    fallback: ai.verdict === null,
    ...(ownReceipt?.status === "uncertain" ? { uncertain: true } : {}),
    modelFlagged: ai.verdict?.flagged ?? null,
    rulesFlagged: local.flagged,
    // Ahmed's 26 Nov test: language, top score and cut-off for every scan, and the length of what was
    // scored, so a quiet scan says whether the cut-off or the capture missed. Never the text.
    childId,
    textChars: text.length,
    ...(ai.ownScore ? { own: ai.ownScore } : {}),
  };
  const receipt = ai.providers && qa ? { childId, traceId: qa.traceId, providers: ai.providers } : undefined;
  if (!verdict.flagged) {
    if (receipt) await prisma.stagingScanOutcome.create({ data: receipt });
    if (claim) await storeUploadAnswer(prisma, claim, false);
    if (qaProof) log?.info(qaProof, "staging QA scan resolved without alert");
    return { ok: true, flagged: false, severity: "info", concernTypes: [] };
  }

  // The model call above can take seconds. A switch turned off or consent withdrawn meanwhile wins: nothing about
  // this preview is stored and no alert is raised.
  const refusedAfter = await previewRefusal();
  if (refusedAfter) return previewRefused(refusedAfter, childId);

  // The snippet vault always records flagged messages; alerts are throttled separately.
  const previewCipher = encryptSnippet(cutPreview(text));
  const model = ai.model;
  const rulesOnly = local.flagged && !ai.verdict?.flagged;
  const eventData = {
    childId,
    app: appName,
    contact,
    contactUncertain,
    direction,
    ...(effectiveSenderIsService !== null ? { senderIsService: effectiveSenderIsService } : {}),
    ...(isPlayPreview ? { origin: PLAY_PREVIEW_ORIGIN } : {}),
    severity: verdict.severity,
    previewCipher,
    // #1531: only a flagged event can be voted on, so only it needs the keyed template; an unflagged
    // message must not leave a guessable fingerprint behind (S1, Ahmed 5 Dec).
    templateHash: verdict.flagged ? templateHash(childId, text) : "",
    concernTypes: verdict.concernTypes,
    modelVersion: model?.modelVersion ?? null,
    lang: model?.lang ?? null,
    topCategory: rulesOnly ? local.concernTypes[0] ?? null : model?.topCategory ?? null,
    topScore: rulesOnly ? null : model?.topScore ?? null,
    cutoff: model?.cutoff ?? null,
    path: rulesOnly ? "rules" : model?.path ?? null,
    ...aiStatusColumns(aiStatus),
    ...(replay ? { replayKey: replay } : {}),
    ...messageTimes(messageAt, capturedAgoMs),
  };
  const store = () => receipt || claim ? prisma.$transaction(async (tx) => {
    const created = await tx.socialEvent.create({ data: eventData });
    if (receipt) await tx.stagingScanOutcome.create({ data: { ...receipt, socialEventId: created.id } });
    if (claim) await storeUploadAnswer(tx, claim, true, created.id);
    return created;
  }) : prisma.socialEvent.create({ data: eventData });
  let event = known;
  let stored = false;
  if (!event) {
    try {
      event = await store();
      stored = true;
    } catch (err) {
      // The same message arrived twice at once and the other request stored it first.
      if (!replay || (err as { code?: string }).code !== "P2002") throw err;
      event = await prisma.socialEvent.findUnique({ where: { replayKey: replay } });
      if (!event) throw err;
    }
  }
  // An event that was there already, from an earlier attempt or from the same message under another ID.
  if (claim && !stored) {
    await storeUploadAnswer(prisma, claim, true, event.id);
  }
  if (event?.alertSettledAt) return repeatedMessage(event);
  const settle = async () => {
    if ((!replay && !claim) || !event?.id) return;
    try {
      await settleAlert(event.id);
    } catch (err) {
      // The alert is out. Without the mark a repeat alerts once more, which is better than an error for this one.
      log?.warn({ err }, "message replay mark failed");
    }
  };

  // Issue #1029: 10-minute alert window per (child, app, salted contact hash). Repeat flagged
  // messages update the existing alert in place (running count + latestAt), higher severity
  // bypasses immediately, and a window-close sweep sends one summary push if the count rose.
  // #1531 (ruling 5 Dec): a sender the parent muted does not raise another alert. The SocialEvent above
  // is already stored, so training and insights are unaffected; SOS and critical self-harm/grooming/sexual
  // never reach here as muted (`mayMute`).
  const mutedBy = mayMute(verdict.severity, verdict.concernTypes)
    ? await findActiveMute({
        childId,
        senderKey: socialContactKey(childId, contact, process.env, contactUncertain, secondCopy),
        app: appName,
        templateHash: templateHash(childId, text),
      })
    : null;
  if (mutedBy) {
    await settle();
    return {
      ok: true,
      flagged: true,
      severity: verdict.severity,
      concernTypes: verdict.concernTypes,
      muted: true,
    };
  }

  if (known && (await finishCountedAlert(child.familyId, known, child.displayName))) {
    await settle();
    return repeatedMessage(known);
  }

  const category = GAMING_APPS.has(appName.toLowerCase()) ? "gaming_chat" : "social_concern";
  const attribution = ai.providers && flaggedProviders(ai.providers);
  // Only for a line from an open chat: that is where the phone reads a message again.
  if (typeof maybeReadWithinMs === "number" && source === "screen" && event?.id) {
    let shownOnly = false;
    try {
      shownOnly = await showLateRead({
        childId,
        familyId: child.familyId,
        sourceEventId: event.id,
        childName: child.displayName,
        appName,
        contact,
        secondCopy,
        templateHash: templateHash(childId, text),
        capturedAt: event.capturedAt ?? null,
        maybeReadWithinMs,
        flaggedDirection: direction,
        severity: verdict.severity,
        concernTypes: verdict.concernTypes,
        attribution: attribution && Object.keys(attribution).length > 0 ? attribution : undefined,
      });
    } catch (err) {
      // In doubt it notifies.
      log?.warn({ err }, "late read not matched");
    }
    if (shownOnly) {
      await settle();
      return { ok: true, flagged: true, severity: verdict.severity, concernTypes: verdict.concernTypes, shownOnly: true };
    }
  }
  const alertOutcome = await recordFlaggedSocialAlert({
    childId,
    familyId: child.familyId,
    sourceEventId: event?.id,
    flaggedDirection: direction,
    childName: child.displayName,
    deviceId,
    appName,
    contact,
    contactUncertain,
    senderIsService: effectiveSenderIsService,
    secondCopy,
    text,
    source,
    category,
    severity: verdict.severity,
    concernTypes: verdict.concernTypes,
    message: messageTimeOf(event),
    attribution: attribution && Object.keys(attribution).length > 0 ? attribution : undefined,
  });
  const alertId = alertOutcome.alertId;
  const throttled = alertOutcome.throttled;
  if (!alertOutcome.retryable) await settle();
  else if (claim) return UNFINISHED;
  if (qaProof) log?.info({ ...qaProof, socialEventId: event?.id, alertId, throttled, bypassed: alertOutcome.bypassed, flaggedCount: alertOutcome.flaggedCount }, "staging QA scan resolved");
  const boundDeviceId = device?.id;
  const contextReceipt = contextEnabled &&
      !isPlayPreview &&
      isSocialMonitoringAppEnabled(child.ruleSet?.socialMonitoring, appName) &&
      event?.id &&
      boundDeviceId
    ? issueContextReceipt({ eventId: event.id, childId, deviceId: boundDeviceId })
    : undefined;
  return {
    ok: true,
    flagged: true,
    severity: verdict.severity,
    concernTypes: verdict.concernTypes,
    ...(contextReceipt ? { contextReceipt } : {}),
  };
}

type FeedbackView = {
  verdict: string;
  parent: { displayName: string | null } | null;
  firstVotedAt: Date | string;
  lastChangedAt: Date | string;
  changeCount: number;
};

function feedbackView(row: FeedbackView) {
  return {
    verdict: row.verdict,
    parentDisplayName: row.parent?.displayName ?? "",
    firstVotedAt: row.firstVotedAt,
    lastChangedAt: row.lastChangedAt,
    changeCount: row.changeCount,
  };
}

async function latestFeedback(socialEventId: string) {
  const row = await prisma.socialEventFeedback.findFirst({
    where: { socialEventId },
    orderBy: { lastChangedAt: "desc" },
    include: { parent: { select: { displayName: true } } },
  });
  return row ? feedbackView(row) : null;
}

export async function socialRoutes(app: FastifyInstance) {
  registerRawBodyParser(app);

  /**
   * ADR-0090 (#1981): what a Play phone may read right now. One token per allowed app and the disclosure id; an app
   * that is off is absent, and the id is null while previews are not offered to this phone. The phone asks at start,
   * after "Agree and continue", when notification access changes, with its regular report, and after a message arrives,
   * before it reads the message. So the answer must never be cached. Signed like a scan, without message content.
   */
  app.post("/preview-permission", async (req, reply) => {
    const auth = await authenticateInternalRequest(
      (req as { rawBody?: string }).rawBody,
      req.headers["x-familyshield-signature"],
      req.headers as Record<string, string | string[] | undefined>,
    );
    if (!auth.valid) return reply.code(401).send({ error: "invalid_signature", reason: auth.reason });
    if (!auth.device) return reply.code(403).send({ error: "device_auth_required" });
    const parsed = PreviewPermissionSchema.safeParse(req.body ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const { id: deviceId, childId, clientFlavour } = auth.device as NonNullable<ScanDevice>;
    if (parsed.data.deviceId !== deviceId) return reply.code(400).send({ error: "device_mismatch" });
    reply.header("cache-control", "no-store");
    // Full keeps its own rules, so it gets no permission here and never needs one.
    if (!previewSwitchesApply({
      source: "notification",
      storedFlavour: clientFlavour,
      requestFlavour: parseClientHeader(req.headers["x-osra-client"])?.flavour,
    })) return { tokens: {}, disclosureId: null };
    const { passedDisclosureId, notificationAccess } = parsed.data;
    const state = passedDisclosureId === undefined || notificationAccess === undefined
      ? await loadPreviewPermission(childId)
      : await recordPreviewReport(childId, deviceId, { passedDisclosureId, notificationAccess });
    return {
      tokens: previewTokens(state, deviceId),
      disclosureId: previewDisclosureId(state, deviceId),
      // A phone that isn't sure whether it checked a message before a restart may send it again: `replayKey` stops a second alert.
      repeatsKnown: true,
    };
  });

  /** HMAC-signed social message scan from child agents (Accessibility/social capture). */
  app.post("/scan", async (req, reply) => {
    const rawBody = (req as { rawBody?: string }).rawBody;
    const auth = await authenticateInternalRequest(
      rawBody,
      req.headers["x-familyshield-signature"],
      req.headers as Record<string, string | string[] | undefined>,
    );
    if (!auth.valid) {
      return reply.code(401).send({ error: "invalid_signature", reason: auth.reason });
    }
    const requestFlavour = parseClientHeader(req.headers["x-osra-client"])?.flavour;
    // #490: `{ items: [...] }` is a batch, answered item by item so one bad item doesn't drop the
    // rest. Anything else is the single-item body older agents send, answered exactly as before.
    const raw = req.body as { items?: unknown } | null;
    if (raw && typeof raw === "object" && "items" in raw) {
      const batch = ScanBatchSchema.safeParse(raw);
      if (!batch.success) return reply.code(400).send({ error: batch.error.flatten() });
      // Concurrently (#498 review): each item may wait AI_TIMEOUT_MS on the AI engine, and six in a row
      // reach the agent's 30 s read timeout, so a slow engine would fail a batch the server had already
      // stored, and the retry would store it twice. `Promise.all` keeps the order, and the alert
      // throttle is an atomic SET NX, so same-app items still raise at most one alert.
      // Leave five seconds for persistence and the response before Android's 30-second read timeout.
      const batchDeadline = Date.now() + 25000;
      const scanned = await Promise.all(batch.data.items.map((item) => scanOne(item, auth.device, req.log, batchDeadline, requestFlavour)));
      // One unfinished item makes the whole reply a 503, which every phone answers by keeping the batch. The finished
      // items get their stored answers next time (#1603).
      if (scanned.some((r) => !r.ok && r.reason === UPLOAD_UNFINISHED)) {
        return reply.code(503).header("retry-after", "30").send({ error: UPLOAD_UNFINISHED });
      }
      // A failed item carries its reason only; status codes belong to the single-item body.
      const results = scanned.map((r) => (r.ok ? r : { ok: false, reason: r.reason }));
      return { results };
    }
    const single = await scanOne(req.body, auth.device, req.log, Infinity, requestFlavour);
    if (!single.ok) {
      if (single.reason === UPLOAD_UNFINISHED) reply.header("retry-after", "30");
      return reply.code(single.status).send(single.body ?? { error: single.reason });
    }
    return {
      flagged: single.flagged,
      severity: single.severity,
      concernTypes: single.concernTypes,
      ...(single.contextReceipt ? { contextReceipt: single.contextReceipt } : {}),
    };
  });

  /**
   * #1305 item 7 (ADR-0053, Codex 7254047937): attach bounded 3-before / 3-after encrypted
   * conversation context ONLY with an opaque, device-bound `contextReceipt` issued by `/scan`
   * for an accepted concerning verdict. Updates the existing alert with counts-only metadata
   * (zero message text) and publishes a silent realtime refresh.
   */
  app.post("/context", async (req, reply) => {
    const rawBody = (req as { rawBody?: string }).rawBody;
    const auth = await authenticateInternalRequest(
      rawBody,
      req.headers["x-familyshield-signature"],
      req.headers as Record<string, string | string[] | undefined>,
    );
    if (!auth.valid) {
      return reply.code(401).send({ error: "invalid_signature", reason: auth.reason });
    }
    if (!socialMessageContextEnabled()) {
      return reply.code(403).send({ error: "message_context_disabled" });
    }
    if (!auth.device) {
      return reply.code(403).send({ error: "device_auth_required" });
    }
    const parsed = SocialContextUploadSchema.safeParse(req.body ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const { deviceId, receipt, before, after, consentPeriod } = parsed.data;

    if (deviceId !== auth.device.id) {
      return reply.code(400).send({ error: "device_mismatch" });
    }

    const verified = verifyContextReceipt(receipt);
    if (!verified.ok) {
      return reply.code(verified.reason === "context_receipt_expired" ? 409 : 403).send({ error: verified.reason });
    }
    const { eventId, childId, deviceId: receiptDeviceId } = verified.claims;
    if (receiptDeviceId !== auth.device.id || childId !== auth.device.childId) {
      return reply.code(403).send({ error: "context_receipt_device_mismatch" });
    }

    type LockedChildRow = {
      id: string;
      familyId: string | null;
      region: string | null;
    };
    type LockedSocialEventRow = {
      id: string;
      childId: string;
      app: string;
      origin: string | null;
      contextCipher: string | null;
      createdAt: Date | string;
    };
    type TxOutcome =
      | { status: 404; error: "social_event_not_found" }
      | { status: 403; error: string }
      | { status: 409; error: "context_window_closed" }
      | { status: 428; error: string; childId: string }
      | { status: 200; eventId: string; childId: string; familyId: string | null; merged: { before: unknown[]; after: unknown[] } };

    // Lock the Child row first (shared boundary with consent withdrawal and ruleset updates), then
    // lock the SocialEvent row (serializing concurrent before-sweep / after-line uploads without
    // deadlock risk). Recheck active consent and per-app socialMonitoring inside the transaction
    // so a queued write becomes a complete no-op if withdrawal or app opt-out wins.
    const txOutcome: TxOutcome = await prisma.$transaction(async (tx) => {
      const childRows = await tx.$queryRaw<LockedChildRow[]>`
        SELECT c."id", c."familyId", f."region"
        FROM "Child" c
        LEFT JOIN "Family" f ON f."id" = c."familyId"
        WHERE c."id" = ${childId}
        FOR UPDATE OF c
      `;
      const lockedChild = Array.isArray(childRows) ? childRows[0] : undefined;
      if (!lockedChild) return { status: 404, error: "social_event_not_found" };

      const lockedRows = await tx.$queryRaw<LockedSocialEventRow[]>`
        SELECT se."id", se."childId", se."app", se."origin", se."contextCipher", se."createdAt"
        FROM "SocialEvent" se
        WHERE se."id" = ${eventId}
        FOR UPDATE OF se
      `;
      const event = Array.isArray(lockedRows) ? lockedRows[0] : undefined;
      if (!event) return { status: 404, error: "social_event_not_found" };
      if (event.childId !== childId) return { status: 403, error: "cross_child_forbidden" };

      const consent = await checkActiveConsent(childId, lockedChild.region ?? undefined, tx);
      if (!consent.active) {
        return { status: 428, error: consent.reason ?? "parental_consent_required", childId };
      }
      // Both must belong to the current settings period: the message itself and the lines around it.
      const period = await loadConsentPeriod(childId, tx);
      if (fromEndedPeriod(period, { capturedAt: event.createdAt }) || fromEndedPeriod(period, { reference: consentPeriod })) {
        return { status: 403, error: CONSENT_PERIOD_ENDED };
      }

      const ruleSet = await tx.ruleSet.findUnique({
        where: { childId },
        select: { socialMonitoring: true },
      });
      if (!isSocialMonitoringAppEnabled(ruleSet?.socialMonitoring, event.app)) {
        return { status: 403, error: "social_monitoring_disabled" };
      }

      // ADR-0076 (#1981): the family is told that no preview is kept except a flagged one, so its neighbours never are.
      if (event.origin === PLAY_PREVIEW_ORIGIN) return { status: 403, error: "preview_context_not_kept" };

      if (!isWithinPostContextWindow(event.createdAt)) {
        return { status: 409, error: "context_window_closed" };
      }

      const existing = decryptSocialContext(event.contextCipher);
      const merged = mergeSocialContext(existing, { before, after });
      const contextCipher = encryptSocialContext(merged);
      await tx.socialEvent.update({
        where: { id: event.id },
        data: { contextCipher },
      });
      return { status: 200, eventId: event.id, childId: event.childId, familyId: lockedChild.familyId, merged };
    });

    if (txOutcome.status !== 200) {
      if (txOutcome.status === 428) {
        return reply.code(428).send({ error: txOutcome.error, childId: txOutcome.childId });
      }
      return reply.code(txOutcome.status).send({ error: txOutcome.error });
    }
    const { merged, familyId } = txOutcome;

    // Update the existing linked Alert with counts-only metadata (NEVER message text) and notify
    // open Parent app views via realtime without firing another push notification.
    let alertUpdated = false;
    const candidateAlerts = await prisma.alert.findMany({
      where: { childId: txOutcome.childId, category: { in: ["social_concern", "gaming_chat"] } },
      orderBy: { createdAt: "desc" },
      take: 20,
    });
    const linked = (Array.isArray(candidateAlerts) ? candidateAlerts : []).find((a) => {
      const m = a.metadata && typeof a.metadata === "object" && !Array.isArray(a.metadata)
        ? (a.metadata as Record<string, unknown>)
        : null;
      const groupedIds = Array.isArray(m?.sourceEventIds) ? m.sourceEventIds : [];
      return (
        m?.primarySocialEventId === txOutcome.eventId ||
        m?.latestSourceEventId === txOutcome.eventId ||
        groupedIds.includes(txOutcome.eventId)
      );
    });
    if (linked) {
      const existingMeta = linked.metadata && typeof linked.metadata === "object" && !Array.isArray(linked.metadata)
        ? (linked.metadata as Record<string, unknown>)
        : {};
      const nextMeta: Record<string, unknown> = {
        ...existingMeta,
        contextBeforeCount: merged.before.length,
        contextAfterCount: merged.after.length,
        contextUpdatedAt: new Date().toISOString(),
      };
      const updatedAlert = await prisma.alert.update({
        where: { id: linked.id },
        data: { metadata: nextMeta as Prisma.InputJsonValue },
      });
      alertUpdated = true;
      if (familyId) {
        await publishFamilyEvent(familyId, {
          type: "alert",
          payload: {
            id: updatedAlert?.id ?? linked.id,
            childId: txOutcome.childId,
            category: updatedAlert?.category ?? linked.category,
            severity: updatedAlert?.severity ?? linked.severity,
            title: updatedAlert?.title ?? linked.title,
            body: updatedAlert?.body ?? linked.body,
            metadata: nextMeta,
            createdAt: updatedAlert?.createdAt ?? linked.createdAt,
            updated: true,
          },
        }).catch(() => {});
      }
    }

    return {
      ok: true,
      alertUpdated,
      beforeCount: merged.before.length,
      afterCount: merged.after.length,
    };
  });

  const feedbackFamilyGuard = requireFamily({ model: "socialEvent" });
  const feedbackWriteGuard = requirePermission("social");

  app.post("/events/:id/feedback", { preHandler: [requireParent, feedbackWriteGuard, feedbackFamilyGuard] }, async (req, reply) => {
    const parsed = FeedbackSchema.safeParse(req.body ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const parentId = (req.user as { sub: string }).sub;
    const event = (req as unknown as { socialEvent: {
      id: string;
      childId?: string;
      app?: string;
      contact?: string;
      contactUncertain?: boolean;
      senderIsService?: boolean | null;
      templateHash?: string;
      origin?: string | null;
      previewCipher?: string;
      concernTypes?: string[];
      severity: string;
      modelVersion: string | null;
      lang: string | null;
      topCategory: string | null;
      topScore: number | null;
      cutoff: number | null;
      path: string | null;
      child?: { id?: string; familyId?: string } | null;
    } }).socialEvent;
    const where = { socialEventId_parentId: { socialEventId: event.id, parentId } };
    const existing = await prisma.socialEventFeedback.findUnique({
      where,
      include: { parent: { select: { displayName: true } } },
    });
    const verdictUnchanged = existing?.verdict === parsed.data.verdict;
    const parent = verdictUnchanged
      ? null
      : await prisma.parent.findUnique({ where: { id: parentId }, select: { familyId: true } });
    let feedbackRow = existing;
    if (!verdictUnchanged) {
      await writeSocialEventFeedback({
        socialEventId: event.id,
        parentId,
        verdict: parsed.data.verdict,
        modelVersion: event.modelVersion,
        topCategory: event.topCategory,
      });
      feedbackRow = await prisma.socialEventFeedback.findUniqueOrThrow({
        where,
        include: { parent: { select: { displayName: true } } },
      });
    }
    if (!feedbackRow) throw new Error("feedback_write_failed");
    const childId = event.childId ?? event.child?.id;
    const familyId = event.child?.familyId ?? parent?.familyId ?? (req.user as { familyId?: string }).familyId;
    // #1531: the vote is also the mute control. "Not concerning" mutes per the ruling (business sender
    // until undone, a person's template for seven days); "Concerning" removes what it muted, which is the
    // undo path the parent reaches from the alert.
    //
    // The response reports what the vote actually applied, so the parent can be told the truth (#1531
    // follow-up, Claude 6 Dec): a business sender is "sender_muted", a person's template is
    // "template_suppressed", and a vote that wrote no mute is "no_mute". A "Concerning" vote is the undo,
    // not a mute, so it returns null rather than inventing a fourth kind. The default is set by verdict
    // before the sender guard: an event with no sender label still wrote nothing and must say so.
    let mute: { kind: "sender_muted" | "template_suppressed" | "no_mute" } | null =
      parsed.data.verdict === "not_concerning" ? { kind: "no_mute" } : null;
    if (childId && familyId && event.contact) {
      // The ingest key includes the uncertain flag; deriving it without it wrote a mute nothing ever
      // looked up (Ahmed S1 note 1), so the vote uses the event's own flag.
      const senderKey = socialContactKey(childId, event.contact, process.env, event.contactUncertain === true);
      if (parsed.data.verdict === "not_concerning") {
        if (mayMute(event.severity, event.concernTypes ?? [])) {
          // Only the authenticated SMS source may create a permanent sender mute (osra-security#121).
          // #1575: Full SMS address classification overrides display-name heuristics in both directions.
          const kind = muteKindForVote(event.app ?? "", event.contact, event.senderIsService);
          const applied = await applyVoteMute({
            familyId,
            childId,
            senderKey,
            kind,
            app: event.app ?? "",
            templateHash: event.templateHash ?? "",
          });
          // A personal mute with no usable template applies nothing, so it must not claim to have muted.
          if (applied) mute = { kind: kind === "business" ? "sender_muted" : "template_suppressed" };
        }
      } else {
        await undoVoteMutes({ childId, senderKey, app: event.app ?? "" });
      }
    }
    if (childId && familyId && event.previewCipher) {
      await syncTrainingFeedbackSample({
        socialEventId: event.id,
        parentId,
        childId,
        familyId,
        verdict: parsed.data.verdict,
        previewCipher: event.previewCipher,
        app: event.app ?? "",
        concernTypes: event.concernTypes ?? [],
        modelVersion: event.modelVersion,
        lang: event.lang,
        topCategory: event.topCategory,
        topScore: event.topScore,
        cutoff: event.cutoff,
        path: event.path,
        severity: event.severity,
        origin: event.origin,
        resetExportedBatch: !verdictUnchanged,
      });
    }
    return { feedback: feedbackView(feedbackRow), latestFeedback: await latestFeedback(event.id), mute };
  });

  app.delete("/events/:id/feedback", { preHandler: [requireParent, feedbackWriteGuard, feedbackFamilyGuard] }, async (req) => {
    const parentId = (req.user as { sub: string }).sub;
    const event = (req as unknown as { socialEvent: {
      id: string;
      childId?: string;
      app?: string;
      contact?: string;
      contactUncertain?: boolean;
      senderIsService?: boolean | null;
      templateHash?: string;
      concernTypes?: string[];
      severity?: string;
      child?: { id?: string } | null;
    } }).socialEvent;
    await withdrawFeedbackVote(
      {
        event: { ...event, childId: event.childId ?? event.child?.id },
        parentId,
      },
      prisma,
      {
        lockParent: lockTrainingParent,
        deleteTraining: deleteTrainingFeedbackForVote,
      },
    );
    return { feedback: null, latestFeedback: await latestFeedback(event.id) };
  });

  /**
   * Parent-facing vault listing: SocialEvents decrypted server-side, newest first.
   * NOTE (#24, trust copy — no code): the parent app must show transparency copy next to this
   * vault, e.g. "Message previews are encrypted at rest and only visible to parents" — the
   * vault exists to protect the child, and parents must know exactly who can read it.
   */
  app.get("/events", { preHandler: [requireParent, requireGuardianRead("social"), requireFamily({ param: "childId", model: "child", source: "query" })] }, async (req, reply) => {
    const parsed = EventsQuerySchema.safeParse(req.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const q = parsed.data;
    const parentId = (req.user as { sub: string }).sub;
    const rows = await prisma.socialEvent.findMany({
      where: {
        childId: q.childId,
        ...(q.eventId ? { id: q.eventId } : q.eventIds ? { id: { in: q.eventIds } } : {}),
        ...(q.app ? { app: q.app } : {}),
        ...(q.severity ? { severity: q.severity } : {}),
      },
      orderBy: [{ createdAt: "desc" }, { id: "desc" }],
      take: q.limit,
      include: { feedback: { orderBy: { lastChangedAt: "desc" }, include: { parent: { select: { displayName: true } } } } },
    });
    const items = rows.map((row) => {
      const context = decryptSocialContext((row as { contextCipher?: string | null }).contextCipher);
      return {
        id: row.id,
        app: row.app,
        contact: row.contact,
        contactUncertain: row.contactUncertain ?? false,
        flaggedDirection: row.direction ?? null,
        senderIsService: (row as { senderIsService?: boolean | null }).senderIsService ?? null,
        severity: row.severity,
        preview: decryptSnippet(row.previewCipher),
        ...(context.before.length > 0 ? { contextBefore: context.before } : {}),
        ...(context.after.length > 0 ? { contextAfter: context.after } : {}),
        concernTypes: row.concernTypes,
        createdAt: row.createdAt,
        capturedAt: row.capturedAt ?? null,
        writtenAt: row.writtenAt ?? null,
        latestFeedback: row.feedback?.[0] ? feedbackView(row.feedback[0]) : null,
        ownFeedback: row.feedback?.find((vote) => vote.parentId === parentId) ? feedbackView(row.feedback.find((vote) => vote.parentId === parentId)!) : null,
      };
    });
    return { items };
  });
}
