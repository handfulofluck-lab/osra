import { createHmac, randomInt, timingSafeEqual } from "node:crypto";
import { getRedis } from "../redis.js";
import { maskPhoneNumber, normalizeE164Phone } from "./sms/index.js";

/**
 * Parent phone verification & SMS 2FA domain logic (ADR-0052 / #1305 item 13).
 *
 * Security invariants:
 * - Raw 6-digit codes NEVER enter logs, responses, or the database.
 * - Stored `codeDigest` is a challenge-bound keyed HMAC-SHA256 digest using a server secret
 *   separate from the challenge DB (`SMS_CODE_HMAC_SECRET`, with domain-separated fallback for
 *   non-production/test when unset).
 * - Verification uses `crypto.timingSafeEqual`.
 * - Each challenge locks after `PHONE_CHALLENGE_MAX_ATTEMPTS` (5) wrong codes, AND an account-wide
 *   attempt budget across resends (`SMS_2FA_ACCOUNT_MAX_ATTEMPTS`, default 10 / 15 min) ensures
 *   replacing a code never replenishes login guesses (Codex #1305#7247653046).
 * - SMS-pumping defenses (Ahmed #1305#7247488442): E.164 country allow-list, 60s per-parent
 *   cooldown, per-parent daily send cap (counting link, change, AND login challenges), global daily
 *   send cap, and a 15-minute spike alert log without raw phone numbers or codes.
 * - During a Redis outage, local in-process fallback maps prune ONLY expired entries and fail closed
 *   at `PHONE_MFA_FALLBACK_MAX_ENTRIES` so unexpired caps/cooldowns/attempt budgets are never wiped.
 */

/**
 * `delete_account` is the web deletion page's own code (#2379), `change_authenticator` the one for a new authenticator
 * or new recovery codes (#894). Both sign nobody in and prove no phone.
 */
export type PhoneChallengePurpose = "link_phone" | "change_phone" | "login" | "delete_account" | "change_authenticator";

export const PHONE_CHALLENGE_MAX_ATTEMPTS = 5;
export const LINK_CHALLENGE_TTL_MS = 10 * 60 * 1000;
export const LOGIN_CHALLENGE_TTL_MS = 5 * 60 * 1000;
export const RESEND_COOLDOWN_SECONDS = 60;
export const ACCOUNT_ATTEMPT_WINDOW_SECONDS = 15 * 60;
export const SPIKE_WINDOW_SECONDS = 15 * 60;
export const PHONE_MFA_FALLBACK_MAX_ENTRIES = 1000;

const DEFAULT_PARENT_DAILY_CAP = 10;
const DEFAULT_PHONE_DAILY_CAP = 5;
const DEFAULT_GLOBAL_DAILY_CAP = 500;
const DEFAULT_SPIKE_THRESHOLD = 50;
const DEFAULT_ACCOUNT_MAX_ATTEMPTS = 10;

/** Country ISO code -> E.164 calling code prefix (no leading '+'). */
const COUNTRY_CALLING_CODES: Record<string, string> = {
  AE: "971",
  SA: "966",
  QA: "974",
  KW: "965",
  BH: "973",
  OM: "968",
  JO: "962",
  EG: "20",
  US: "1",
  CA: "1",
  GB: "44",
  DE: "49",
  FR: "33",
  NL: "31",
  IE: "353",
  ES: "34",
  IT: "39",
  SE: "46",
  AU: "61",
};

const DEFAULT_ALLOWED_COUNTRIES = "AE,SA,QA,KW,BH,OM,US,CA,GB,DE,FR,NL,IE,ES,IT,SE,AU";

export function allowedSmsCountries(env: NodeJS.ProcessEnv = process.env): string[] {
  const raw = (env.SMS_ALLOWED_COUNTRIES ?? DEFAULT_ALLOWED_COUNTRIES)
    .split(",")
    .map((s) => s.trim().toUpperCase())
    .filter((code) => code in COUNTRY_CALLING_CODES);
  return raw.length > 0 ? raw : DEFAULT_ALLOWED_COUNTRIES.split(",");
}

export function isAllowedSmsCountry(e164: string, env: NodeJS.ProcessEnv = process.env): boolean {
  const normalized = normalizeE164Phone(e164);
  if (!normalized) return false;
  const digits = normalized.slice(1);
  const prefixes = allowedSmsCountries(env)
    .map((iso) => COUNTRY_CALLING_CODES[iso])
    .filter(Boolean);
  return prefixes.some((prefix) => digits.startsWith(prefix));
}

export function smsParentDailyCap(env: NodeJS.ProcessEnv = process.env): number {
  const raw = Number(env.SMS_2FA_PARENT_DAILY_CAP);
  if (!Number.isFinite(raw)) return DEFAULT_PARENT_DAILY_CAP;
  return Math.max(1, Math.min(30, Math.floor(raw)));
}

/** Per-target-phone daily cap across all accounts (`OTP_PHONE_DAILY_CAP`, default 5). */
export function otpPhoneDailyCap(env: NodeJS.ProcessEnv = process.env): number {
  const raw = Number(env.OTP_PHONE_DAILY_CAP);
  if (!Number.isFinite(raw)) return DEFAULT_PHONE_DAILY_CAP;
  return Math.max(1, Math.min(30, Math.floor(raw)));
}

export function smsGlobalDailyCap(env: NodeJS.ProcessEnv = process.env): number {
  const raw = Number(env.SMS_2FA_GLOBAL_DAILY_CAP);
  if (!Number.isFinite(raw)) return DEFAULT_GLOBAL_DAILY_CAP;
  return Math.max(1, Math.min(10_000, Math.floor(raw)));
}

export function smsSpikeThreshold(env: NodeJS.ProcessEnv = process.env): number {
  const raw = Number(env.SMS_2FA_SPIKE_THRESHOLD);
  if (!Number.isFinite(raw)) return DEFAULT_SPIKE_THRESHOLD;
  return Math.max(5, Math.min(1_000, Math.floor(raw)));
}

export function smsAccountMaxAttempts(env: NodeJS.ProcessEnv = process.env): number {
  const raw = Number(env.SMS_2FA_ACCOUNT_MAX_ATTEMPTS);
  if (!Number.isFinite(raw)) return DEFAULT_ACCOUNT_MAX_ATTEMPTS;
  return Math.max(5, Math.min(30, Math.floor(raw)));
}

/** Generate a cryptographically random 6-digit numeric verification code. */
export function generateSixDigitCode(): string {
  return String(randomInt(0, 1_000_000)).padStart(6, "0");
}

function hmacSecretKey(env: NodeJS.ProcessEnv = process.env): Buffer {
  const explicit = env.SMS_CODE_HMAC_SECRET?.trim();
  if (explicit) return createHmac("sha256", explicit).update("osra:sms-code-digest:v1").digest();
  if (env.NODE_ENV === "production") {
    throw new Error("SMS_CODE_HMAC_SECRET is required in production");
  }
  // Domain-separated fallback key for local dev/test only (never shared with the challenge DB).
  const fallbackMaterial = env.VAULT_KEY ?? env.JWT_SECRET ?? "osra-dev-sms-hmac-key";
  return createHmac("sha256", fallbackMaterial).update("osra:sms-code-digest:dev-fallback:v1").digest();
}

/**
 * Keyed-HMAC phone identifier for per-number rate-limit buckets so raw phone numbers never enter
 * Redis keys or logs (#1645).
 */
export function phoneRateLimitHash(e164: string, env: NodeJS.ProcessEnv = process.env): string {
  const key = hmacSecretKey(env);
  return createHmac("sha256", key).update(`phone-rl:${e164}`).digest("hex").slice(0, 32);
}

/**
 * Challenge-bound keyed HMAC-SHA256 digest (64 hex chars). Binding challengeId, parentId, purpose,
 * and targetPhone guarantees a digest cannot be replayed across challenges, accounts, or numbers.
 */
export function computePhoneChallengeDigest(
  params: {
    challengeId: string;
    parentId: string;
    purpose: PhoneChallengePurpose;
    targetPhone: string;
    code: string;
  },
  env: NodeJS.ProcessEnv = process.env,
): string {
  const key = hmacSecretKey(env);
  const payload = `v1:${params.challengeId}:${params.parentId}:${params.purpose}:${params.targetPhone}:${params.code}`;
  return createHmac("sha256", key).update(payload).digest("hex");
}

/** Constant-time verification of a 6-digit candidate against a stored challenge-bound keyed digest. */
export function verifyPhoneChallengeDigest(
  expectedHex: string,
  params: {
    challengeId: string;
    parentId: string;
    purpose: PhoneChallengePurpose;
    targetPhone: string;
    code: string;
  },
  env: NodeJS.ProcessEnv = process.env,
): boolean {
  if (!/^[0-9a-f]{64}$/i.test(expectedHex)) return false;
  const actualHex = computePhoneChallengeDigest(params, env);
  const expectedBuf = Buffer.from(expectedHex.toLowerCase(), "hex");
  const actualBuf = Buffer.from(actualHex.toLowerCase(), "hex");
  if (expectedBuf.length !== actualBuf.length) return false;
  return timingSafeEqual(expectedBuf, actualBuf);
}

/** Bilingual verification SMS body (raw code is embedded ONLY in the outbound SMS, never logged). */
export function buildPhoneVerificationSmsBody(code: string, purpose: PhoneChallengePurpose): string {
  if (purpose === "login") {
    return `OSRA sign-in code: ${code}. Expires in 5 minutes. Never share this code. | رمز الدخول إلى تطبيق أسرة: ${code}. ينتهي خلال 5 دقائق. لا تشاركه مع أحد.`;
  }
  if (purpose === "delete_account") {
    return `OSRA code to DELETE your account: ${code}. Expires in 10 minutes. If you did not ask for this, never share it and change your password. | رمز حذف حسابك في تطبيق أسرة: ${code}. ينتهي خلال 10 دقائق. إذا لم تطلب ذلك، فلا تشاركه مع أحد وغيّر كلمة المرور.`;
  }
  if (purpose === "change_authenticator") {
    return `OSRA code to CHANGE your authenticator or recovery codes: ${code}. Expires in 10 minutes. If you did not ask for this, never share it and change your password. | رمز تغيير تطبيق المصادقة أو رموز الاسترداد في تطبيق أسرة: ${code}. ينتهي خلال 10 دقائق. إذا لم تطلب ذلك، فلا تشاركه مع أحد وغيّر كلمة المرور.`;
  }
  return `OSRA phone verification code: ${code}. Expires in 10 minutes. Never share this code. | رمز التحقق من رقم هاتفك في تطبيق أسرة: ${code}. ينتهي خلال 10 دقائق. لا تشاركه مع أحد.`;
}

/** Bilingual security notice sent to the OLD verified phone when a parent changes their phone number. */
export function buildPhoneChangedNoticeSmsBody(): string {
  return `OSRA security notice: Your account phone number was changed and other sessions were signed out. If this was not you, reset your password now. | تنبيه أمان من تطبيق أسرة: تم تغيير رقم الهاتف المرتبط بحسابك، وسُجّل الخروج من الجلسات الأخرى. إذا لم تكن أنت من أجرى هذا التغيير، فأعد تعيين كلمة المرور فورًا.`;
}

// --- Fail-closed in-process fallback stores during Redis outage ---

interface CounterEntry {
  count: number;
  expiresAtMs: number;
}

const fallbackCooldowns = new Map<string, number>();
const fallbackPhoneCooldownOwners = new Map<string, { owner: string; expiresAtMs: number }>();
const fallbackCounters = new Map<string, CounterEntry>();
const fallbackSpikeAlerted = new Map<string, number>();

export function resetPhoneMfaFallbackState(): void {
  fallbackCooldowns.clear();
  fallbackPhoneCooldownOwners.clear();
  fallbackCounters.clear();
  fallbackSpikeAlerted.clear();
}

function pruneExpiredPhoneOwners(nowMs: number): void {
  for (const [k, entry] of fallbackPhoneCooldownOwners) {
    if (entry.expiresAtMs <= nowMs) fallbackPhoneCooldownOwners.delete(k);
  }
}

function fallbackClaimPhoneOwner(
  key: string,
  owner: string,
  ttlSeconds: number,
  nowMs: number = Date.now(),
): { ok: boolean; claimed: boolean } {
  const existing = fallbackPhoneCooldownOwners.get(key);
  if (existing && existing.expiresAtMs > nowMs) {
    // Allow same parent (governed by per-parent cooldown); block cross-account phone bombing.
    return { ok: existing.owner === owner, claimed: false };
  }
  if (!existing && fallbackPhoneCooldownOwners.size >= PHONE_MFA_FALLBACK_MAX_ENTRIES) {
    pruneExpiredPhoneOwners(nowMs);
    if (fallbackPhoneCooldownOwners.size >= PHONE_MFA_FALLBACK_MAX_ENTRIES) {
      return { ok: false, claimed: false };
    }
  }
  fallbackPhoneCooldownOwners.set(key, { owner, expiresAtMs: nowMs + ttlSeconds * 1000 });
  return { ok: true, claimed: true };
}

function fallbackHasActiveCooldown(key: string, nowMs: number = Date.now()): boolean {
  const existing = fallbackCooldowns.get(key);
  return existing !== undefined && existing > nowMs;
}

function pruneExpiredTimestamps(map: Map<string, number>, nowMs: number): void {
  for (const [k, exp] of map) {
    if (exp <= nowMs) map.delete(k);
  }
}

function pruneExpiredCounters(map: Map<string, CounterEntry>, nowMs: number): void {
  for (const [k, entry] of map) {
    if (entry.expiresAtMs <= nowMs) map.delete(k);
  }
}

function fallbackClaimNx(key: string, ttlSeconds: number, nowMs: number = Date.now()): boolean {
  const existing = fallbackCooldowns.get(key);
  if (existing !== undefined && existing > nowMs) return false;
  if (existing === undefined && fallbackCooldowns.size >= PHONE_MFA_FALLBACK_MAX_ENTRIES) {
    pruneExpiredTimestamps(fallbackCooldowns, nowMs);
    if (fallbackCooldowns.size >= PHONE_MFA_FALLBACK_MAX_ENTRIES) return false;
  }
  fallbackCooldowns.set(key, nowMs + ttlSeconds * 1000);
  return true;
}

function fallbackIncr(key: string, ttlSeconds: number, nowMs: number = Date.now()): number | null {
  const existing = fallbackCounters.get(key);
  if (existing && existing.expiresAtMs > nowMs) {
    existing.count += 1;
    return existing.count;
  }
  if (!existing && fallbackCounters.size >= PHONE_MFA_FALLBACK_MAX_ENTRIES) {
    pruneExpiredCounters(fallbackCounters, nowMs);
    if (fallbackCounters.size >= PHONE_MFA_FALLBACK_MAX_ENTRIES) return null;
  }
  fallbackCounters.set(key, { count: 1, expiresAtMs: nowMs + ttlSeconds * 1000 });
  return 1;
}

function fallbackGetCount(key: string, nowMs: number = Date.now()): number {
  const existing = fallbackCounters.get(key);
  if (!existing || existing.expiresAtMs <= nowMs) return 0;
  return existing.count;
}

function utcDayKey(nowMs: number = Date.now()): string {
  return new Date(nowMs).toISOString().slice(0, 10);
}

function spikeBucketKey(nowMs: number = Date.now()): string {
  return String(Math.floor(nowMs / (SPIKE_WINDOW_SECONDS * 1000)));
}

export type SmsQuotaRejection =
  | "sms_cooldown_active"
  | "sms_daily_limit_reached"
  | "sms_global_limit_reached"
  | "sms_temporarily_unavailable"
  | "too_many_attempts";

/** Check if the account-wide failed-attempt budget across resends is already exhausted. */
export async function isAccountAttemptBudgetExhausted(
  parentId: string,
  env: NodeJS.ProcessEnv = process.env,
): Promise<boolean> {
  const limit = smsAccountMaxAttempts(env);
  const key = `sms:2fa:acct-attempts:${parentId}`;
  try {
    const raw = await getRedis().get(key);
    const count = raw ? Number(raw) : 0;
    return Number.isFinite(count) && count >= limit;
  } catch {
    return fallbackGetCount(key) >= limit;
  }
}

/** Increment the account-wide failed-attempt counter across resends; returns true if now exhausted. */
export async function recordAccountFailedAttempt(
  parentId: string,
  env: NodeJS.ProcessEnv = process.env,
): Promise<{ count: number; exhausted: boolean }> {
  const limit = smsAccountMaxAttempts(env);
  const key = `sms:2fa:acct-attempts:${parentId}`;
  try {
    const redis = getRedis();
    const count = await redis.incr(key);
    if (count === 1) {
      await redis.expire(key, ACCOUNT_ATTEMPT_WINDOW_SECONDS);
    }
    return { count, exhausted: count >= limit };
  } catch {
    const count = fallbackIncr(key, ACCOUNT_ATTEMPT_WINDOW_SECONDS);
    if (count === null) return { count: limit, exhausted: true };
    return { count, exhausted: count >= limit };
  }
}

/**
 * Enforce all outbound OTP-pumping guards before creating/sending a challenge:
 * 1. Account-wide failed-attempt budget (refuse issuing fresh codes while locked out).
 * 2. Per-parent 60 s resend cooldown.
 * 3. Per-parent daily send cap (counts the challenges of every purpose).
 * 4. Global daily send cap.
 * 5. Cross-account per-target-phone 60 s owner lock + daily cap (`link_phone` / `change_phone` ONLY,
 *    HMAC-keyed, #1645 / osra-security#137). Skipped on `login` and `delete_account` so third-party accounts cannot lock
 *    a parent out of signing in to their own verified number; released on any later refusal; cross-account
 *    lock answers with generic `sms_temporarily_unavailable`.
 * 6. Rolling 15-minute spike alert log (`[security:sms-spike]`, zero PII).
 */
export async function claimSmsSendQuotas(
  parentId: string,
  purpose: PhoneChallengePurpose,
  env: NodeJS.ProcessEnv = process.env,
  targetPhone?: string,
): Promise<{ ok: true; spikeAlerted: boolean } | { ok: false; reason: SmsQuotaRejection }> {
  if (await isAccountAttemptBudgetExhausted(parentId, env)) {
    return { ok: false, reason: "too_many_attempts" };
  }

  const nowMs = Date.now();
  const day = utcDayKey(nowMs);
  const cooldownKey = `sms:2fa:cooldown:${parentId}:${purpose}`;
  const parentDayKey = `sms:2fa:parent-day:${parentId}:${day}`;
  const globalDayKey = `sms:2fa:global-day:${day}`;
  const bucket = spikeBucketKey(nowMs);
  const spikeCountKey = `sms:2fa:spike:${bucket}`;
  const spikeWarnedKey = `sms:2fa:spike-warned:${bucket}`;

  const parentCap = smsParentDailyCap(env);
  const phoneCap = otpPhoneDailyCap(env);
  const globalCap = smsGlobalDailyCap(env);
  const spikeThreshold = smsSpikeThreshold(env);
  const dayTtlSeconds = 26 * 3600;
  const normalizedTarget = targetPhone ? normalizeE164Phone(targetPhone) : null;
  const applyCrossAccountPhoneLimits = Boolean(normalizedTarget) && purpose !== "login" && purpose !== "delete_account";
  const phoneHash = applyCrossAccountPhoneLimits && normalizedTarget ? phoneRateLimitHash(normalizedTarget, env) : null;
  const phoneOwnerKey = phoneHash ? `otp:phone-owner:${phoneHash}` : null;
  const phoneDayKey = phoneHash ? `otp:phone-day:${phoneHash}:${day}` : null;

  const readCount = async (key: string): Promise<number> => {
    try {
      const raw = await getRedis().get(key);
      const n = raw ? Number(raw) : 0;
      return Number.isFinite(n) ? n : 0;
    } catch {
      return fallbackGetCount(key, nowMs);
    }
  };

  // Phase 1: read-only pre-checks so a refused caller never locks a target number or burns another bucket.
  let callerCooldownActive = false;
  try {
    callerCooldownActive = (await getRedis().get(cooldownKey)) !== null;
  } catch {
    callerCooldownActive = fallbackHasActiveCooldown(cooldownKey, nowMs);
  }
  if (callerCooldownActive) return { ok: false, reason: "sms_cooldown_active" };

  if ((await readCount(parentDayKey)) >= parentCap) {
    return { ok: false, reason: "sms_daily_limit_reached" };
  }
  if ((await readCount(globalDayKey)) >= globalCap) {
    return { ok: false, reason: "sms_global_limit_reached" };
  }
  if (phoneDayKey && (await readCount(phoneDayKey)) >= phoneCap) {
    return { ok: false, reason: "sms_daily_limit_reached" };
  }

  // Phase 2: atomic claims. Cross-account phone owner lock is rolled back if any later atomic check fails.
  let claimedPhoneOwner = false;
  if (phoneOwnerKey) {
    let phoneOwnerOk = false;
    try {
      const redis = getRedis();
      const setRes = await redis.set(phoneOwnerKey, parentId, "EX", RESEND_COOLDOWN_SECONDS, "NX");
      if (setRes === "OK") {
        phoneOwnerOk = true;
        claimedPhoneOwner = true;
      } else {
        const existingOwner = await redis.get(phoneOwnerKey);
        phoneOwnerOk = existingOwner === parentId;
      }
    } catch {
      const fb = fallbackClaimPhoneOwner(phoneOwnerKey, parentId, RESEND_COOLDOWN_SECONDS, nowMs);
      phoneOwnerOk = fb.ok;
      claimedPhoneOwner = fb.claimed;
    }
    if (!phoneOwnerOk) return { ok: false, reason: "sms_temporarily_unavailable" };
  }

  const rollbackPhoneOwner = async (): Promise<void> => {
    if (!claimedPhoneOwner || !phoneOwnerKey) return;
    try {
      const redis = getRedis();
      const existing = await redis.get(phoneOwnerKey);
      if (existing === parentId) await redis.del(phoneOwnerKey);
    } catch {
      const entry = fallbackPhoneCooldownOwners.get(phoneOwnerKey);
      if (entry?.owner === parentId) fallbackPhoneCooldownOwners.delete(phoneOwnerKey);
    }
  };

  // Per-parent cooldown claim (60s NX)
  let cooldownOk = false;
  try {
    const res = await getRedis().set(cooldownKey, "1", "EX", RESEND_COOLDOWN_SECONDS, "NX");
    cooldownOk = res === "OK";
  } catch {
    cooldownOk = fallbackClaimNx(cooldownKey, RESEND_COOLDOWN_SECONDS, nowMs);
  }
  if (!cooldownOk) {
    await rollbackPhoneOwner();
    return { ok: false, reason: "sms_cooldown_active" };
  }

  // Per-parent daily cap
  let parentCount: number | null = null;
  try {
    const redis = getRedis();
    parentCount = await redis.incr(parentDayKey);
    if (parentCount === 1) await redis.expire(parentDayKey, dayTtlSeconds);
  } catch {
    parentCount = fallbackIncr(parentDayKey, dayTtlSeconds, nowMs);
  }
  if (parentCount === null || parentCount > parentCap) {
    await rollbackPhoneOwner();
    return { ok: false, reason: "sms_daily_limit_reached" };
  }

  // Global daily cap (checked BEFORE incrementing per-number daily cap so a global cap refusal never spends it)
  let globalCount: number | null = null;
  try {
    const redis = getRedis();
    globalCount = await redis.incr(globalDayKey);
    if (globalCount === 1) await redis.expire(globalDayKey, dayTtlSeconds);
  } catch {
    globalCount = fallbackIncr(globalDayKey, dayTtlSeconds, nowMs);
  }
  if (globalCount === null || globalCount > globalCap) {
    await rollbackPhoneOwner();
    return { ok: false, reason: "sms_global_limit_reached" };
  }

  // Per-target-phone daily cap across accounts (`link_phone` / `change_phone` only, HMAC-keyed)
  if (phoneDayKey) {
    let phoneCount: number | null = null;
    try {
      const redis = getRedis();
      phoneCount = await redis.incr(phoneDayKey);
      if (phoneCount === 1) await redis.expire(phoneDayKey, dayTtlSeconds);
    } catch {
      phoneCount = fallbackIncr(phoneDayKey, dayTtlSeconds, nowMs);
    }
    if (phoneCount === null || phoneCount > phoneCap) {
      await rollbackPhoneOwner();
      return { ok: false, reason: "sms_daily_limit_reached" };
    }
  }

  // 4. Rolling 15-minute spike alert (best-effort single warning per bucket; zero phone/code PII)
  let spikeAlerted = false;
  try {
    const redis = getRedis();
    const spikeCount = await redis.incr(spikeCountKey);
    if (spikeCount === 1) await redis.expire(spikeCountKey, SPIKE_WINDOW_SECONDS * 2);
    if (spikeCount >= spikeThreshold) {
      const firstWarn = await redis.set(spikeWarnedKey, "1", "EX", SPIKE_WINDOW_SECONDS * 2, "NX");
      if (firstWarn === "OK") {
        spikeAlerted = true;
        console.warn(`[security:sms-spike] window=${bucket} count=${spikeCount} threshold=${spikeThreshold}`);
      }
    }
  } catch {
    const spikeCount = fallbackIncr(spikeCountKey, SPIKE_WINDOW_SECONDS * 2, nowMs);
    if (spikeCount !== null && spikeCount >= spikeThreshold) {
      const firstWarn = !fallbackSpikeAlerted.has(spikeWarnedKey) || (fallbackSpikeAlerted.get(spikeWarnedKey)! <= nowMs);
      if (firstWarn) {
        pruneExpiredTimestamps(fallbackSpikeAlerted, nowMs);
        if (fallbackSpikeAlerted.size < PHONE_MFA_FALLBACK_MAX_ENTRIES) {
          fallbackSpikeAlerted.set(spikeWarnedKey, nowMs + SPIKE_WINDOW_SECONDS * 2000);
        }
        spikeAlerted = true;
        console.warn(`[security:sms-spike] window=${bucket} count=${spikeCount} threshold=${spikeThreshold}`);
      }
    }
  }

  return { ok: true, spikeAlerted };
}

/**
 * Release the 60s resend cooldown when an outbound send fails transiently so the parent can retry.
 * When `refundPhoneDailyCap` is true (transient provider failures only, never permanent failures),
 * also refunds 1 slot of the cross-account per-number daily counter so a provider outage cannot lock
 * a number out for 26 hours (#1649 F2).
 */
export async function releaseSmsCooldown(
  parentId: string,
  purpose: PhoneChallengePurpose,
  targetPhone?: string,
  env: NodeJS.ProcessEnv = process.env,
  options?: { refundPhoneDailyCap?: boolean },
): Promise<void> {
  const cooldownKey = `sms:2fa:cooldown:${parentId}:${purpose}`;
  try {
    await getRedis().del(cooldownKey);
  } catch {
    fallbackCooldowns.delete(cooldownKey);
  }
  const normalizedTarget = purpose !== "login" && purpose !== "delete_account" && targetPhone ? normalizeE164Phone(targetPhone) : null;
  if (normalizedTarget) {
    const phoneHash = phoneRateLimitHash(normalizedTarget, env);
    const phoneOwnerKey = `otp:phone-owner:${phoneHash}`;
    try {
      const redis = getRedis();
      const existing = await redis.get(phoneOwnerKey);
      if (existing === parentId) await redis.del(phoneOwnerKey);
    } catch {
      const entry = fallbackPhoneCooldownOwners.get(phoneOwnerKey);
      if (entry?.owner === parentId) fallbackPhoneCooldownOwners.delete(phoneOwnerKey);
    }
    if (options?.refundPhoneDailyCap) {
      const nowMs = Date.now();
      const phoneDayKey = `otp:phone-day:${phoneHash}:${utcDayKey(nowMs)}`;
      try {
        const redis = getRedis();
        const raw = await redis.get(phoneDayKey);
        const cur = raw ? Number(raw) : 0;
        if (Number.isFinite(cur) && cur > 0) {
          await redis.incrby(phoneDayKey, -1);
        }
      } catch {
        const entry = fallbackCounters.get(phoneDayKey);
        if (entry && entry.expiresAtMs > nowMs && entry.count > 0) {
          entry.count -= 1;
        }
      }
    }
  }
}

export function safeMaskedPhone(phone: string | null | undefined): string | null {
  if (!phone) return null;
  const masked = maskPhoneNumber(phone);
  return masked === "***" ? null : masked;
}
