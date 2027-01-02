import { createHmac, randomUUID } from "node:crypto";
import type { Alert, Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { type AlertStore, isUniqueViolation, raiseAlertOnce, storeAlertOnce } from "./alerts.js";
import { domainMatches, normalizeDomain } from "./appDomains.js";
import { notifyParentsOfAlert } from "./push/notify.js";
import { hostOf } from "./siteNames.js";
import {
  nextPushDelivery,
  SOCIAL_PENDING_RELEASE_SCRIPT,
  socialAlertWindowMs,
  socialAlertWindowSeconds,
  takeSocialPushBudget,
} from "./socialAlertWindow.js";

/**
 * #1222 (Karim, 26 Nov 22:56 UAE): blocked-site and blocked-app attempts follow the #1139 rule already
 * live for flagged messages. The first N attempts (`SOCIAL_ALERT_FIRST_PUSHES`, default 3) each push; after
 * that they are grouped and summarised every window (`SOCIAL_ALERT_SUMMARY_MINUTES`, default 10).
 *
 * One row covers one run of attempts: the row stays open while attempts keep arriving less than one window
 * apart, on the same family-local day. A quiet window or a new day starts a new row. This replaces the
 * producer's per-UTC-day key, under which every attempt of a day folded silently into the first one (#227),
 * and the day rolled over at 03:00 in Doha. The row carries the count and the latest time (`latestAt`, which
 * the parent app already sorts and labels by), so the folded row moves to the top.
 */
export type BlockedKind = "web" | "app";

export const BLOCKED_GROUP_CATEGORIES = ["web_threat", "app_blocked"] as const;

export function blockedKindFor(category: string): BlockedKind | null {
  if (category === "web_threat") return "web";
  if (category === "app_blocked") return "app";
  return null;
}

/** The (child, kind) push budget shares the #1139 slots under its own app name. */
export function blockedBudgetName(kind: BlockedKind): string {
  return `blocked-${kind}`;
}

const BLOCKED_DOMAIN_REASON_PREFIX = "blocked_domain:";

function validRuleDomain(raw: string): string {
  const normalized = normalizeDomain(hostOf(raw) || raw);
  // Refuse dotless rules (e.g. "com") so a broken/overbroad rule can never collapse unrelated sites.
  if (!normalized || !normalized.includes(".")) return "";
  return normalized.slice(0, 120);
}

function queriedWebHost(metadata: Record<string, unknown>, siteNames: boolean): string {
  if (!siteNames) return "";
  const raw =
    typeof metadata.domain === "string" && metadata.domain.trim()
      ? metadata.domain
      : typeof metadata.host === "string"
        ? metadata.host
        : "";
  return hostOf(raw).slice(0, 120);
}

/**
 * #2519: canonical blocked-site subject for a `web_threat` alert.
 * 1. Longest matching entry from the child's active `RuleSet.blockedDomains` (dot required).
 * 2. Fallback to `metadata.reason` (`blocked_domain:<entry>`) only when the rule has a dot and
 *    suffix-matches the queried host (covers app-derived blocked domains and rules removed in flight).
 * 3. Otherwise the queried host itself.
 */
export function canonicalWebSubject(
  metadata: Record<string, unknown>,
  siteNames: boolean,
  blockedDomains?: readonly string[],
): string {
  const queried = queriedWebHost(metadata, siteNames);
  if (!queried) return "";

  let best = "";
  if (Array.isArray(blockedDomains)) {
    for (const entry of blockedDomains) {
      if (typeof entry !== "string") continue;
      const rule = validRuleDomain(entry);
      if (!rule || !domainMatches(queried, rule)) continue;
      if (rule.length > best.length) best = rule;
    }
  }
  if (best) return best;

  const reason = typeof metadata.reason === "string" ? metadata.reason.trim() : "";
  if (reason.startsWith(BLOCKED_DOMAIN_REASON_PREFIX)) {
    const rule = validRuleDomain(reason.slice(BLOCKED_DOMAIN_REASON_PREFIX.length));
    if (rule && domainMatches(queried, rule)) return rule;
  }

  return queried;
}

/**
 * What a run is about. With site names off every blocked site is one subject (the parent sees a count with
 * no host); with names on, the canonical blocked site (#2519). An app is its package. Anything unusable
 * becomes the empty subject, so an attempt is never dropped for a missing field.
 */
export function blockedSubject(
  kind: BlockedKind,
  metadata: Record<string, unknown>,
  siteNames: boolean,
  blockedDomains?: readonly string[],
): string {
  if (kind === "web") {
    return canonicalWebSubject(metadata, siteNames, blockedDomains);
  }
  const pkg = typeof metadata.packageId === "string" ? metadata.packageId.trim().toLowerCase() : "";
  // As long as the app list allows (255), and with the hyphen Apple's identifiers may hold (#628). Never a colon: it
  // separates the parts of the group's name.
  return /^[a-z0-9_.-]{1,255}$/.test(pkg) ? pkg : "";
}

/** `yyyy-mm-dd` in the family's zone; UTC when the zone is missing or not one Intl knows. */
export function familyLocalDay(at: Date, timeZone: string | null | undefined): string {
  const fmt = (zone: string) =>
    new Intl.DateTimeFormat("en-CA", { timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit" }).format(at);
  try {
    return fmt(timeZone || "UTC");
  } catch {
    return fmt("UTC");
  }
}

export function blockedGroupPrefix(kind: BlockedKind, subject: string, day: string): string {
  return `grp:${kind}:${subject}:${day}:`;
}

const CHILD_REQUEST_UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function accessRequestId(metadata: Record<string, unknown>): string | null {
  if (metadata.requestType !== "access" || typeof metadata.requestId !== "string") return null;
  const id = metadata.requestId;
  return CHILD_REQUEST_UUID.test(id) ? id.toLowerCase() : null;
}

function blockedRequestPrefix(childId: string, kind: BlockedKind, subject: string, requestId: string): string {
  return `request:${childId}:${kind}:${subject}:${requestId}:`;
}

/**
 * #1432 (Ahmed, review 7378405280): a more-time request is sent as `requestType: "time"` with no requestId
 * (BlockExplainPolicy / BlockActivity on the child). It is a question too, so it gets its own row and push
 * like an access request, keyed by child + subject since there is no id. Rows stay one per child and app
 * while unanswered and less than a window apart; a fresh row starts once the parent answers.
 */
function isTimeRequest(metadata: Record<string, unknown>): boolean {
  return metadata.requestType === "time";
}

function blockedTimeRequestPrefix(childId: string, kind: BlockedKind, subject: string): string {
  return `request:${childId}:${kind}:${subject}:time:`;
}

function blockedAccessNoIdPrefix(childId: string, kind: BlockedKind, subject: string): string {
  return `request:${childId}:${kind}:${subject}:access:`;
}

/**
 * One accepted attempt in a group (#1222, lead 00:35 UAE: "each attempt still listed"). Newest first, capped at
 * BLOCKED_ATTEMPTS_CAP; the full total stays in alert.attemptCount. `site` only when site names are on; `app` is the
 * phone's app label, else the package id. Contract for the parent app: #1228 comment 7203909801.
 */
export interface BlockedAttemptEntry {
  at: string;
  site?: string;
  app?: string;
}

export const BLOCKED_ATTEMPTS_CAP = 50;

export interface BlockedGroupState {
  kind: BlockedKind;
  day: string;
  firstAt: string;
  latestAt: string;
  pushedCount: number;
  lastPushAt?: string;
  summaryPending: boolean;
  summaryDueAt?: string;
  summaryPushedAt?: string;
  attempts?: BlockedAttemptEntry[];
}

function parseAttempts(raw: unknown): BlockedAttemptEntry[] | undefined {
  if (!Array.isArray(raw)) return undefined;
  const out: BlockedAttemptEntry[] = [];
  for (const item of raw) {
    if (!item || typeof item !== "object" || Array.isArray(item)) continue;
    const e = item as Record<string, unknown>;
    if (typeof e.at !== "string" || !Number.isFinite(Date.parse(e.at))) continue;
    out.push({
      at: e.at,
      ...(typeof e.site === "string" && e.site ? { site: e.site } : {}),
      ...(typeof e.app === "string" && e.app ? { app: e.app } : {}),
    });
  }
  return out;
}

/** Insert one entry by time (newest first) and keep the newest BLOCKED_ATTEMPTS_CAP. */
export function withAttempt(list: BlockedAttemptEntry[] | undefined, entry: BlockedAttemptEntry): BlockedAttemptEntry[] {
  const next = [...(list ?? []), entry];
  next.sort((a, b) => Date.parse(b.at) - Date.parse(a.at));
  return next.slice(0, BLOCKED_ATTEMPTS_CAP);
}

/** What one attempt shows in the parent's list: the site with names on, the app's label or package. */
export function attemptEntry(kind: BlockedKind, subject: string, metadata: Record<string, unknown>, at: string): BlockedAttemptEntry {
  if (kind === "web") return subject ? { at, site: subject } : { at };
  const label = typeof metadata.appName === "string" ? metadata.appName.replace(/\s+/g, " ").trim().slice(0, 80) : "";
  const app = label || subject;
  return app ? { at, app } : { at };
}

export function parseBlockedGroup(raw: unknown): BlockedGroupState | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const g = (raw as Record<string, unknown>).blockGroup;
  if (!g || typeof g !== "object" || Array.isArray(g)) return null;
  const m = g as Record<string, unknown>;
  if ((m.kind !== "web" && m.kind !== "app") || typeof m.latestAt !== "string" || typeof m.day !== "string") return null;
  return {
    kind: m.kind,
    day: m.day,
    firstAt: typeof m.firstAt === "string" ? m.firstAt : m.latestAt,
    latestAt: m.latestAt,
    pushedCount: typeof m.pushedCount === "number" && Number.isSafeInteger(m.pushedCount) && m.pushedCount >= 0 ? m.pushedCount : 0,
    ...(typeof m.lastPushAt === "string" ? { lastPushAt: m.lastPushAt } : {}),
    summaryPending: m.summaryPending === true,
    ...(typeof m.summaryDueAt === "string" ? { summaryDueAt: m.summaryDueAt } : {}),
    ...(typeof m.summaryPushedAt === "string" ? { summaryPushedAt: m.summaryPushedAt } : {}),
    ...(Array.isArray(m.attempts) ? { attempts: parseAttempts(m.attempts) } : {}),
  };
}

/**
 * osra-security#88: the producer key can carry a site or app name (for example a host), and receipt keys outlive
 * the alert. Receipt keys therefore hold only a keyed, domain-separated fingerprint of the producer key, never the
 * key itself, so a Redis dump shows no site even while site names are off. Same secrets as the social contact key.
 */
function blockedReceiptSalt(env: NodeJS.ProcessEnv = process.env): Buffer {
  const baseSecret = env.VAULT_KEY || env.INTERNAL_HMAC_SECRET;
  if (baseSecret) return createHmac("sha256", baseSecret).update("osra:blocked-receipt:v1").digest();
  if (env.NODE_ENV === "production") throw new Error("VAULT_KEY or INTERNAL_HMAC_SECRET is required in production");
  return Buffer.from("dev-blocked-receipt-salt", "utf8");
}

export function blockedProducerFingerprint(
  deviceId: string,
  category: string,
  producerKey: string,
  env: NodeJS.ProcessEnv = process.env,
): string {
  return createHmac("sha256", blockedReceiptSalt(env))
    .update(`${deviceId}\u0000${category}\u0000${producerKey}`)
    .digest("hex")
    .slice(0, 32);
}

/** Device retries: the phone's own per-day count, remembered per (device, category, producer key fingerprint). */
export function blockedSeenKey(deviceId: string, category: string, producerKey: string, env: NodeJS.ProcessEnv = process.env): string {
  return `blocked:seen:${deviceId}:${category}:${blockedProducerFingerprint(deviceId, category, producerKey, env)}`;
}

export const BLOCKED_SEEN_TTL_SECONDS = 2 * 24 * 60 * 60;

export interface RecordBlockedAttemptInput {
  childId: string;
  familyId: string;
  childName?: string | null;
  deviceId?: string | null;
  timeZone?: string | null;
  category: (typeof BLOCKED_GROUP_CATEGORIES)[number];
  severity: "info" | "warning" | "critical";
  title: string;
  body: string;
  metadata: Record<string, unknown>;
  siteNames: boolean;
  /** Child's active `RuleSet.blockedDomains`, used to canonicalize `web_threat` subjects (#2519). */
  blockedDomains?: readonly string[];
  /** The producer's own key and running count, used only to recognise a lost-response retry. */
  producerKey?: string | null;
  producerAttemptCount?: number | null;
  now?: Date;
  env?: NodeJS.ProcessEnv;
}

export interface RecordBlockedAttemptResult {
  alert: Alert;
  created: boolean;
  pushed: boolean;
  retry: boolean;
}

/**
 * Codex (#1228 finding 1): two in-flight copies of one attempt could both pass the seen-count read before either
 * wrote it, counting and pushing twice. The attempt identity (device, category, producer key, producer count) is
 * now claimed with SET NX before anything is counted or pushed; a copy that loses the claim is a retry. If the
 * write then fails, the claim is released so the phone's normal retry still records the attempt.
 * Codex (#1228 [Sat] point 2): the kept claim (two days) is also the retry test, by exact identity. A distinct
 * attempt with a lower producer count that arrives after a higher one (reconnect, reordering) is new and counted;
 * only the very same (key, count) is a retry.
 */
export function blockedClaimKey(
  deviceId: string,
  category: string,
  producerKey: string,
  count: number,
  env: NodeJS.ProcessEnv = process.env,
): string {
  return `blocked:claim:${deviceId}:${category}:${blockedProducerFingerprint(deviceId, category, producerKey, env)}:${count}`;
}

type Claim = { key: string } | null | "lost";

async function claimAttempt(redis: ReturnType<typeof getRedis>, input: RecordBlockedAttemptInput): Promise<Claim> {
  if (!input.deviceId || !input.producerKey || !input.producerAttemptCount) return null;
  const key = blockedClaimKey(input.deviceId, input.category, input.producerKey, input.producerAttemptCount, input.env ?? process.env);
  try {
    const ok = await redis.set(key, "1", "EX", BLOCKED_SEEN_TTL_SECONDS, "NX");
    return ok === "OK" ? { key } : "lost";
  } catch {
    return null; // Redis down: record the attempt rather than drop it, as before.
  }
}

async function releaseClaim(redis: ReturnType<typeof getRedis>, claim: Claim): Promise<void> {
  if (claim && claim !== "lost") await redis.del(claim.key).catch(() => undefined);
}

/**
 * #1432: a request pushes outside the social push budget. An access request takes one slot per requestId (24h);
 * a more-time request has no id, so it takes a short cooldown per child + app (Ahmed's note 2: a child tapping
 * "Ask" repeatedly cannot flood the parent). Redis down pushes rather than drops. A slot taken by a call that
 * then did not push is released, so the retry still pushes.
 */
const ACCESS_REQUEST_PUSH_PREFIX = "push:access-request:";
const TIME_REQUEST_PUSH_PREFIX = "push:time-request:";
export const TIME_REQUEST_PUSH_COOLDOWN_SECONDS = 60;

export function accessRequestPushKey(childId: string, requestId: string): string {
  return `${ACCESS_REQUEST_PUSH_PREFIX}${childId}:${requestId}`;
}

export function timeRequestPushKey(childId: string, kind: BlockedKind, subject: string): string {
  return `${TIME_REQUEST_PUSH_PREFIX}${childId}:${kind}:${subject}`;
}

/**
 * Takes the request push slot. Returns the owner token when this call holds the slot, `"fail-open"` when Redis is
 * unreachable (push anyway, hold nothing, release nothing), or `null` when another call holds it (#1488 review:
 * a delayed write's cleanup must never delete a replacement reservation taken after this one expired).
 */
async function takeRequestPushSlot(
  redis: ReturnType<typeof getRedis>,
  key: string,
  ttlSeconds: number,
): Promise<string | "fail-open" | null> {
  const token = randomUUID();
  try {
    return (await redis.set(key, token, "EX", ttlSeconds, "NX")) === "OK" ? token : null;
  } catch {
    return "fail-open";
  }
}

async function rememberSeen(redis: ReturnType<typeof getRedis>, input: RecordBlockedAttemptInput): Promise<void> {
  if (!input.deviceId || !input.producerKey || !input.producerAttemptCount) return;
  await redis
    .set(blockedSeenKey(input.deviceId, input.category, input.producerKey, input.env ?? process.env), String(input.producerAttemptCount), "EX", BLOCKED_SEEN_TTL_SECONDS)
    .catch(() => undefined);
}

// #2519 (Codex 8187210027): serialize only ordinary web day card creation per (family, child,
// local day, canonical site) with both an in-process mutex and a Postgres advisory transaction lock
// so two devices hitting the same blocked site simultaneously create one card and fold cleanly.
const webDayCreateChains = new Map<string, Promise<void>>();

async function withWebDayCreateMutex<T>(key: string, fn: () => Promise<T>): Promise<T> {
  const prev = webDayCreateChains.get(key) ?? Promise.resolve();
  let release!: () => void;
  const gate = new Promise<void>((resolve) => {
    release = resolve;
  });
  const next = prev.then(() => gate);
  webDayCreateChains.set(key, next);
  await prev;
  try {
    return await fn();
  } finally {
    release();
    if (webDayCreateChains.get(key) === next) {
      webDayCreateChains.delete(key);
    }
  }
}

async function openRow(
  childId: string,
  category: string,
  prefix: string,
  request: boolean,
  exactFirst = false,
  db: AlertStore = prisma,
) {
  if (exactFirst && !request) {
    const exact = await db.alert.findFirst({
      where: {
        childId,
        category,
        dedupeKey: prefix,
        heldDuringSetup: false,
      },
      orderBy: { createdAt: "desc" },
    });
    if (exact) return exact;
  }
  return db.alert.findFirst({
    where: {
      childId,
      category,
      dedupeKey: { startsWith: prefix },
      heldDuringSetup: false,
      ...(request ? { acknowledged: false } : {}),
    },
    orderBy: { createdAt: "desc" },
  });
}

function isStoredRequestRow(alert: Alert, meta: Record<string, unknown>): boolean {
  if (meta.requestType === "access" || meta.requestType === "time") return true;
  const withRes = alert as Alert & {
    accessRequestResolution?: unknown;
    timeRequestResolution?: unknown;
  };
  return Boolean(withRes.accessRequestResolution || withRes.timeRequestResolution);
}

function isUsableWebDayRow(alert: Alert, day: string): boolean {
  const meta = (alert.metadata && typeof alert.metadata === "object" && !Array.isArray(alert.metadata)
    ? alert.metadata
    : {}) as Record<string, unknown>;
  const group = parseBlockedGroup(meta);
  if (!group || group.day !== day) return false;
  if (!Number.isFinite(Date.parse(group.latestAt))) return false;
  return !isStoredRequestRow(alert, meta);
}

async function findFallbackWebDayRow(
  childId: string,
  category: string,
  prefix: string,
  day: string,
  db: AlertStore = prisma,
): Promise<Alert | null> {
  const rows = await db.alert.findMany({
    where: {
      childId,
      category,
      dedupeKey: { startsWith: prefix },
      heldDuringSetup: false,
    },
    orderBy: { createdAt: "desc" },
  });
  if (!Array.isArray(rows)) return null;
  for (const row of rows) {
    if (row.childId !== childId || row.category !== category || row.heldDuringSetup) continue;
    if (!row.dedupeKey?.startsWith(prefix)) continue;
    if (isUsableWebDayRow(row, day)) return row;
  }
  return null;
}

/** Records one blocked attempt against its run, pushing only inside the (child, kind) budget. */
export async function recordBlockedAttempt(input: RecordBlockedAttemptInput): Promise<RecordBlockedAttemptResult> {
  const env = input.env ?? process.env;
  const now = input.now ?? new Date();
  const nowMs = now.getTime();
  const nowIso = now.toISOString();
  const windowMs = socialAlertWindowMs(env);
  const kind = blockedKindFor(input.category) as BlockedKind;
  const day = familyLocalDay(now, input.timeZone);
  // #2519 (Codex 8181848396, Ahmed 8182138295): classify requests on the original metadata FIRST
  // and limit canonical rule grouping to ordinary web attempts. Access/time requests keep the exact
  // queried subdomain so accessRequests.ts matches and resolves the subdomain the parent allows.
  const requestId = accessRequestId(input.metadata);
  const timeRequest = requestId === null && isTimeRequest(input.metadata);
  // #2519 (Ahmed 8181525170): a web_threat access request without a usable requestId must never
  // land on the day's plain card and poison its fixed key; give it its own request row.
  const webAccessNoId = kind === "web" && requestId === null && input.metadata.requestType === "access";
  const isRequest = requestId !== null || timeRequest || webAccessNoId;
  const isWebDayCard = kind === "web" && !isRequest;
  const subject =
    kind === "web" && isRequest
      ? queriedWebHost(input.metadata, input.siteNames)
      : blockedSubject(kind, input.metadata, input.siteNames, input.blockedDomains);
  const canonicalMetadata: Record<string, unknown> =
    isWebDayCard && input.siteNames && subject
      ? {
          ...input.metadata,
          domain: subject,
          ...(typeof input.metadata.host === "string" ? { host: subject } : {}),
        }
      : input.metadata;
  const normalizedInput = canonicalMetadata === input.metadata ? input : { ...input, metadata: canonicalMetadata };
  const prefix = requestId
    ? blockedRequestPrefix(input.childId, kind, subject, requestId)
    : timeRequest
      ? blockedTimeRequestPrefix(input.childId, kind, subject)
      : webAccessNoId
        ? blockedAccessNoIdPrefix(input.childId, kind, subject)
        : blockedGroupPrefix(kind, subject, day);
  const redis = getRedis();

  const retryResult = async (): Promise<RecordBlockedAttemptResult | null> => {
    const existing = await openRow(input.childId, input.category, prefix, isRequest, isWebDayCard);
    return existing ? { alert: existing, created: false, pushed: false, retry: true } : null;
  };
  const claim = await claimAttempt(redis, normalizedInput);
  if (claim === "lost") {
    const existing = await retryResult();
    if (existing) return existing;
    // The winning copy has not written its row yet: answer with nothing new rather than count it twice.
    throw Object.assign(new Error("blocked attempt already in flight"), { statusCode: 409 });
  }
  try {
    return await recordClaimed(normalizedInput, { env, now, nowMs, nowIso, windowMs, kind, subject, day, prefix, requestId, timeRequest, webAccessNoId, redis });
  } catch (err) {
    await releaseClaim(redis, claim);
    throw err;
  }
}

interface AttemptContext {
  env: NodeJS.ProcessEnv;
  now: Date;
  nowMs: number;
  nowIso: string;
  windowMs: number;
  kind: BlockedKind;
  subject: string;
  day: string;
  prefix: string;
  requestId: string | null;
  timeRequest: boolean;
  webAccessNoId: boolean;
  redis: ReturnType<typeof getRedis>;
}

async function recordClaimed(input: RecordBlockedAttemptInput, ctx: AttemptContext): Promise<RecordBlockedAttemptResult> {
  const { env, kind, subject, requestId, timeRequest, webAccessNoId, redis } = ctx;
  // #1432: a child's request (access or more time) is a question, not an attempt. It pushes outside the
  // #1222 blocked-attempt budget, so the attempts that usually precede it cannot spend the notification it
  // needs, and it never spends that budget itself. Plain attempts keep the budget.
  const slotKey = requestId
    ? accessRequestPushKey(input.childId, requestId)
    : timeRequest || webAccessNoId
      ? timeRequestPushKey(input.childId, kind, subject)
      : null;
  const slot = slotKey
    ? await takeRequestPushSlot(redis, slotKey, requestId ? 24 * 60 * 60 : TIME_REQUEST_PUSH_COOLDOWN_SECONDS)
    : null;
  const pushNow = slotKey ? slot !== null : await takeSocialPushBudget(redis, input.childId, blockedBudgetName(kind), env);
  // A slot taken by a call that then did not push (the write threw, or every compare-and-set lost) is given
  // back, so the phone's retry of the same request still reaches the parent. Only the owner token is released
  // (atomic compare-and-delete), so a write that outlasts its reservation cannot delete a later call's slot.
  const releaseSlot = async () => {
    if (!slotKey || slot === null || slot === "fail-open") return;
    await redis.eval(SOCIAL_PENDING_RELEASE_SCRIPT, 1, slotKey, slot).catch(() => undefined);
  };
  let result: RecordBlockedAttemptResult;
  try {
    result = await writeAttempt(input, ctx, pushNow);
  } catch (err) {
    await releaseSlot();
    throw err;
  }
  if (!result.pushed) await releaseSlot();
  return result;
}

async function writeAttempt(input: RecordBlockedAttemptInput, ctx: AttemptContext, pushNow: boolean): Promise<RecordBlockedAttemptResult> {
  const { nowMs, nowIso, windowMs, kind, subject, day, prefix, requestId, timeRequest, webAccessNoId, redis } = ctx;
  const entry = attemptEntry(kind, subject, input.metadata, nowIso);
  const isRequest = requestId !== null || timeRequest || webAccessNoId;
  // #2519: plain blocked-site alerts stay one card per canonical site and family-local day (including
  // one hostless card per day when site names are off). Blocked apps keep their 10-minute row window.
  const isWebDayCard = kind === "web" && !isRequest;
  let useFallbackKey = false;

  for (let attempt = 0; attempt < 6; attempt += 1) {
    let open = await openRow(input.childId, input.category, prefix, isRequest, isWebDayCard);
    if (isWebDayCard && open && !isUsableWebDayRow(open, day)) {
      // #2519 (Ahmed 8181525170): the fixed day key is held by an unusable row (e.g. a legacy request
      // or malformed metadata). Look for an existing usable fallback card under the same day prefix,
      // and if none exists yet, create one with a non-colliding key instead of dropping later tries.
      const fallback = await findFallbackWebDayRow(input.childId, input.category, prefix, day);
      if (fallback) {
        open = fallback;
      } else {
        if (open.dedupeKey === prefix) useFallbackKey = true;
        open = null;
      }
    }
    const group = open ? parseBlockedGroup(open.metadata) : null;
    const latestMs = group ? Date.parse(group.latestAt) : Number.NaN;
    const prevMeta = (open?.metadata && typeof open.metadata === "object" && !Array.isArray(open.metadata)
      ? open.metadata
      : {}) as Record<string, unknown>;
    const canFold = Boolean(
      open &&
        group &&
        Number.isFinite(latestMs) &&
        (isWebDayCard
          ? group.day === day && !isStoredRequestRow(open, prevMeta)
          : nowMs - latestMs < windowMs),
    );
    if (open && group && canFold) {
      const prevCount = open.attemptCount ?? 1;
      const nextCount = prevCount + 1;
      // #1432: a request row is never rolled into the 10-minute summary — the parent either got the
      // question when it was asked, or the child is still waiting; a second update only folds into the row.
      // #2519: on a day card whose last push was more than one window ago, wait a full window from now
      // rather than making the summary due immediately at `lastPushAt + windowMs`.
      const lastPushMs = Date.parse(group.lastPushAt ?? group.firstAt);
      const summaryDueAt = pushNow || isRequest
        ? undefined
        : group.summaryPending && group.summaryDueAt
          ? group.summaryDueAt
          : new Date(
              Number.isFinite(lastPushMs) && nowMs - lastPushMs < windowMs
                ? lastPushMs + windowMs
                : nowMs + windowMs,
            ).toISOString();
      // Codex (#1228 finding 2): an attempt received earlier can finish later; the group never moves backwards.
      const latestIso = nowMs > latestMs ? nowIso : group.latestAt;
      const nextGroup: BlockedGroupState = {
        ...group,
        firstAt: Date.parse(group.firstAt) > nowMs ? nowIso : group.firstAt,
        latestAt: latestIso,
        attempts: withAttempt(group.attempts, entry),
        pushedCount: pushNow ? nextCount : group.pushedCount,
        ...(pushNow ? { lastPushAt: nowIso } : {}),
        summaryPending: pushNow ? false : isRequest ? group.summaryPending : true,
        ...(summaryDueAt ? { summaryDueAt } : {}),
      };
      if (pushNow) delete nextGroup.summaryDueAt;
      const clearsInheritedAccess = prevMeta.requestType === "access" && input.metadata.requestType !== "access";
      const { bodyKey: _producerBodyKey, bodyParams: _producerBodyParams, ...producerMetadata } = input.metadata;
      const bodyKey = input.category === "web_threat" ? "alertBodyWebThreat" : "alertBodyAppBlocked";
      const nextMetadata: Record<string, unknown> = {
        ...prevMeta,
        ...producerMetadata,
        bodyKey,
        bodyParams: {},
        latestAt: latestIso,
        blockGroup: nextGroup,
        ...(pushNow ? nextPushDelivery(prevMeta, nowIso) : {}),
      };
      if (clearsInheritedAccess) {
        delete nextMetadata.requestId;
        if (input.metadata.requestType === undefined) delete nextMetadata.requestType;
      }
      const ordinaryCopy = clearsInheritedAccess && input.metadata.requestType === undefined
        ? { title: input.title, body: input.body }
        : {};
      const res = await prisma.alert.updateMany({
        where: { id: open.id, attemptCount: prevCount },
        data: {
          ...ordinaryCopy,
          attemptCount: nextCount,
          acknowledged: false,
          lastActivityAt: new Date(latestIso),
          metadata: nextMetadata as Prisma.InputJsonValue,
        },
      });
      if (res.count !== 1) continue;
      const updated = (await prisma.alert.findUnique({ where: { id: open.id } })) ?? {
        ...open,
        ...ordinaryCopy,
        attemptCount: nextCount,
        acknowledged: false,
        metadata: nextMetadata as Prisma.JsonValue,
      };
      await publishFamilyEvent(input.familyId, { type: "alert", payload: updated, ts: nowIso });
      if (pushNow) await notifyParentsOfAlert(input.familyId, updated, input.childName ?? undefined);
      await rememberSeen(redis, input);
      return { alert: updated, created: false, pushed: pushNow, retry: false };
    }

    const newGroup: BlockedGroupState = {
      kind,
      day,
      firstAt: nowIso,
      latestAt: nowIso,
      attempts: [entry],
      pushedCount: pushNow ? 1 : 0,
      ...(pushNow ? { lastPushAt: nowIso } : { summaryDueAt: new Date(nowMs + windowMs).toISOString() }),
      summaryPending: !pushNow,
    };
    const newMetadata = {
      ...input.metadata,
      latestAt: nowIso,
      blockGroup: newGroup,
      // A silent row carries sequence 0, so the parent app shows nothing for it until its summary.
      ...(pushNow ? nextPushDelivery(undefined, nowIso) : { pushDeliverySeq: 0 }),
    };

    if (isWebDayCard) {
      // #2519 (Codex 8187210027): serialize ordinary web day card creation by (family, child,
      // local day, canonical site) with a fresh lookup inside the transaction so two devices
      // making the first visit at the same time never create two rows under different deviceIds.
      const lockKey = `blocked-web-day:${input.familyId}:${input.childId}:${day}:${subject}`;
      const outcome = await withWebDayCreateMutex(lockKey, async () => {
        try {
          return await prisma.$transaction(async (tx) => {
            await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${lockKey}))`;
            const fresh = await openRow(input.childId, input.category, prefix, false, true, tx);
            let txUseFallback = useFallbackKey;
            if (fresh) {
              if (isUsableWebDayRow(fresh, day)) {
                return { kind: "existing" as const };
              }
              const fallback = await findFallbackWebDayRow(input.childId, input.category, prefix, day, tx);
              if (fallback) {
                return { kind: "existing" as const };
              }
              if (fresh.dedupeKey === prefix) txUseFallback = true;
            }
            const stored = await storeAlertOnce(
              {
                childId: input.childId,
                familyId: input.familyId,
                deviceId: input.deviceId,
                severity: input.severity,
                category: input.category,
                title: input.title,
                body: input.body,
                metadata: newMetadata,
                dedupeKey: !txUseFallback ? prefix : `${prefix}${nowMs}`,
                childName: input.childName ?? undefined,
                skipPush: !pushNow,
              },
              tx,
            );
            return { kind: "stored" as const, stored };
          });
        } catch (err) {
          if (isUniqueViolation(err)) {
            return { kind: "unique_conflict" as const };
          }
          throw err;
        }
      });
      if (outcome.kind === "existing") continue;
      if (outcome.kind === "unique_conflict") {
        const current = await openRow(input.childId, input.category, prefix, false, true);
        if (current && !isUsableWebDayRow(current, day)) useFallbackKey = true;
        continue;
      }
      if (outcome.stored.deduplicated) {
        if (!isUsableWebDayRow(outcome.stored.alert, day)) useFallbackKey = true;
        continue;
      }
      await outcome.stored.dispatch();
      await rememberSeen(redis, input);
      return { alert: outcome.stored.alert, created: true, pushed: pushNow, retry: false };
    }

    const { alert, deduplicated } = await raiseAlertOnce({
      childId: input.childId,
      familyId: input.familyId,
      deviceId: input.deviceId,
      severity: input.severity,
      category: input.category,
      title: input.title,
      body: input.body,
      metadata: newMetadata,
      dedupeKey: requestId ? prefix : `${prefix}${nowMs}`,
      attemptCount: 1,
      childName: input.childName ?? undefined,
      skipPush: !pushNow,
    });
    if (deduplicated) {
      if (requestId) return { alert, created: false, pushed: false, retry: true };
      continue;
    }
    await rememberSeen(redis, input);
    return { alert, created: true, pushed: pushNow, retry: false };
  }

  // Every compare-and-set lost to a concurrent attempt: report the newest row rather than fail the device.
  let latest = await openRow(input.childId, input.category, prefix, isRequest, isWebDayCard);
  if (isWebDayCard && latest && !isUsableWebDayRow(latest, day)) {
    latest = (await findFallbackWebDayRow(input.childId, input.category, prefix, day)) ?? latest;
  }
  if (!latest) throw new Error("blocked attempt could not be recorded");
  return { alert: latest, created: false, pushed: false, retry: false };
}

export { socialAlertWindowSeconds as blockedWindowSeconds };
