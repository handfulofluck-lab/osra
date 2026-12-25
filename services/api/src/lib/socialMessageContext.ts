import { createHmac, timingSafeEqual } from "node:crypto";
import { z } from "zod";
import { CONSENT_PERIOD_MAX_CHARS } from "./consentPeriod.js";
import { normalizeSocialMonitoring } from "./ruleSync.js";
import { decryptSnippet, encryptSnippet } from "./snippetVault.js";

/**
 * #1305 item 7 (ADR-0053): bounded 3-before + 3-after conversation context around a flagged
 * social message, gated on an opaque, device-bound server receipt issued ONLY for accepted
 * concerning verdicts (Codex #1305 7254047937).
 *
 * Staging-only until legal clearance: production keeps `SOCIAL_MESSAGE_CONTEXT_ENABLED` unset
 * and `scripts/check-production-taskdef.mjs` forbids the variable outright (even as `"false"`).
 * When off, `/v1/social/scan` never issues a receipt and `POST /v1/social/context` refuses
 * writes with 403. Zero context is ever sent to `/v1/social/scan` or stored for benign traffic.
 */
export const MAX_CONTEXT_BEFORE = 3;
export const MAX_CONTEXT_AFTER = 3;
export const CONTEXT_LINE_MAX_CHARS = 240;

/** Post-context collection window (10 minutes) + small flush/retry grace on the API boundary. */
export const CONTEXT_POST_WINDOW_MS = 10 * 60 * 1000;
export const CONTEXT_POST_GRACE_MS = 60 * 1000;

export const ContextDirectionSchema = z.enum(["inbound", "outbound", "unknown"]);
export type ContextDirection = z.infer<typeof ContextDirectionSchema>;

export const ContextLineSchema = z.object({
  text: z.string().trim().min(1),
  direction: ContextDirectionSchema,
});

export type SocialContextLine = {
  text: string;
  direction: ContextDirection;
};

export type SocialContextPayload = {
  before: SocialContextLine[];
  after: SocialContextLine[];
};

export const SocialContextUploadSchema = z
  .object({
    deviceId: z.string().min(1),
    receipt: z.string().min(16).max(1024),
    /** ADR-0076 (#1981): needed only when the flagged event is a Play preview. */
    previewToken: z.string().max(128).optional(),
    before: z.array(ContextLineSchema).max(MAX_CONTEXT_BEFORE).optional(),
    after: z.array(ContextLineSchema).max(MAX_CONTEXT_AFTER).optional(),
    /** The settings period the lines were captured in, as the phone got it with its rules. */
    consentPeriod: z.string().max(CONSENT_PERIOD_MAX_CHARS).nullish(),
  })
  .refine((v) => (v.before && v.before.length > 0) || (v.after && v.after.length > 0), {
    message: "At least one context line (before or after) is required",
  });

/**
 * Staging-only dual gate: requires BOTH an explicit verified staging deployment scope
 * (`OSRA_DEPLOYMENT_SCOPE === "staging"`) AND `SOCIAL_MESSAGE_CONTEXT_ENABLED === "true"`.
 * Missing, unknown, or production deployment scope fails closed (default OFF everywhere).
 * Both variables are forbidden on production task definitions in `scripts/check-production-taskdef.mjs`.
 */
export function socialMessageContextEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.OSRA_DEPLOYMENT_SCOPE === "staging" && env.SOCIAL_MESSAGE_CONTEXT_ENABLED === "true";
}

/**
 * Server-side fail-closed check for whether social monitoring is currently enabled for `appName`.
 * Normalizes legacy `"x"` -> `"twitter"` (giving `"twitter"` precedence when both exist) and
 * case-folds keys. Missing, null, empty, or `false` entries deny context receipt issuance and writes.
 */
export function isSocialMonitoringAppEnabled(socialMonitoring: unknown, appName: string): boolean {
  const trimmed = appName.trim().toLowerCase();
  const normalizedKey = trimmed === "x" ? "twitter" : trimmed;
  if (!normalizedKey) return false;
  const rawMap = normalizeSocialMonitoring(socialMonitoring);
  const lowerMap: Record<string, boolean> = {};
  for (const [k, v] of Object.entries(rawMap)) {
    if (typeof v !== "boolean") continue;
    const ck = k.trim().toLowerCase();
    if (ck === "x") {
      if (!Object.hasOwn(lowerMap, "twitter")) lowerMap.twitter = v;
    } else {
      lowerMap[ck] = v;
    }
  }
  return Object.hasOwn(lowerMap, normalizedKey) && lowerMap[normalizedKey] === true;
}

function receiptSigningKey(env: NodeJS.ProcessEnv = process.env): Buffer {
  const baseSecret = env.VAULT_KEY || env.INTERNAL_HMAC_SECRET;
  if (baseSecret) {
    return createHmac("sha256", baseSecret).update("osra:social-context-receipt:v1").digest();
  }
  if (env.NODE_ENV === "production") {
    throw new Error("VAULT_KEY or INTERNAL_HMAC_SECRET is required in production");
  }
  return createHmac("sha256", env.JWT_SECRET ?? "dev-insecure-jwt-secret")
    .update("osra:social-context-receipt:v1")
    .digest();
}

export interface ContextReceiptClaims {
  eventId: string;
  childId: string;
  deviceId: string;
  expMs: number;
}

/**
 * Mints an opaque, device-bound, HMAC-SHA256-signed receipt for an accepted concerning verdict.
 * Format: `v1.<base64url(json)>.<hexmac>`. Scope keys stay on the device and are never included.
 */
export function issueContextReceipt(
  input: { eventId: string; childId: string; deviceId: string; nowMs?: number },
  env: NodeJS.ProcessEnv = process.env,
): string {
  const nowMs = input.nowMs ?? Date.now();
  const expMs = nowMs + CONTEXT_POST_WINDOW_MS + CONTEXT_POST_GRACE_MS;
  const payload = Buffer.from(
    JSON.stringify({ eid: input.eventId, cid: input.childId, did: input.deviceId, exp: expMs }),
    "utf8",
  ).toString("base64url");
  const sig = createHmac("sha256", receiptSigningKey(env)).update(`v1.${payload}`).digest("hex");
  return `v1.${payload}.${sig}`;
}

export type VerifyReceiptResult =
  | { ok: true; claims: ContextReceiptClaims }
  | { ok: false; reason: "invalid_context_receipt" | "context_receipt_expired" };

/** Verifies an opaque device-bound receipt using timing-safe MAC comparison and expiry check. */
export function verifyContextReceipt(
  receipt: string,
  nowMs: number = Date.now(),
  env: NodeJS.ProcessEnv = process.env,
): VerifyReceiptResult {
  const parts = receipt.split(".");
  if (parts.length !== 3 || parts[0] !== "v1" || !parts[1] || !/^[0-9a-f]{64}$/.test(parts[2])) {
    return { ok: false, reason: "invalid_context_receipt" };
  }
  const expected = createHmac("sha256", receiptSigningKey(env)).update(`v1.${parts[1]}`).digest("hex");
  const a = Buffer.from(parts[2], "utf8");
  const b = Buffer.from(expected, "utf8");
  if (a.length !== b.length || !timingSafeEqual(a, b)) {
    return { ok: false, reason: "invalid_context_receipt" };
  }
  try {
    const raw = JSON.parse(Buffer.from(parts[1], "base64url").toString("utf8")) as {
      eid?: unknown;
      cid?: unknown;
      did?: unknown;
      exp?: unknown;
    };
    if (
      typeof raw.eid !== "string" || !raw.eid ||
      typeof raw.cid !== "string" || !raw.cid ||
      typeof raw.did !== "string" || !raw.did ||
      typeof raw.exp !== "number" || !Number.isFinite(raw.exp)
    ) {
      return { ok: false, reason: "invalid_context_receipt" };
    }
    if (nowMs > raw.exp) {
      return { ok: false, reason: "context_receipt_expired" };
    }
    return { ok: true, claims: { eventId: raw.eid, childId: raw.cid, deviceId: raw.did, expMs: raw.exp } };
  } catch {
    return { ok: false, reason: "invalid_context_receipt" };
  }
}

function normalizeLine(raw: { text: string; direction: ContextDirection }): SocialContextLine | null {
  const trimmed = raw.text.trim();
  if (!trimmed) return null;
  const text = trimmed.slice(0, CONTEXT_LINE_MAX_CHARS);
  return { text, direction: raw.direction };
}

/**
 * Clamp and sanitize context lines. For `before` we keep the most recent lines (`keepTail = true`);
 * for `after` we keep the earliest following lines (`keepTail = false`).
 */
export function sanitizeContextLines(
  lines: ReadonlyArray<{ text: string; direction: ContextDirection }> | undefined,
  max: number,
  keepTail: boolean,
): SocialContextLine[] {
  if (!lines || lines.length === 0 || max <= 0) return [];
  const normalized: SocialContextLine[] = [];
  for (const line of lines) {
    const clean = normalizeLine(line);
    if (clean) normalized.push(clean);
  }
  if (normalized.length <= max) return normalized;
  return keepTail ? normalized.slice(normalized.length - max) : normalized.slice(0, max);
}

function sameContextLine(a: SocialContextLine, b: SocialContextLine): boolean {
  return a.text === b.text && a.direction === b.direction;
}

/**
 * Merge an existing list of context lines with an incoming list idempotently (supports both
 * cumulative snapshots `[a1]`, `[a1, a2]`, `[a1, a2, a3]` and incremental appends `[a2]`, `[a3]`)
 * without duplicating overlapping prefixes/suffixes or exceeding `max`.
 */
function mergeOrderedLines(
  existing: SocialContextLine[],
  incoming: SocialContextLine[],
  max: number,
  keepTail: boolean,
): SocialContextLine[] {
  if (incoming.length === 0) return existing.slice(0, max);
  if (existing.length === 0) return sanitizeContextLines(incoming, max, keepTail);

  const maxOverlap = Math.min(existing.length, incoming.length);
  let overlap = 0;
  for (let len = maxOverlap; len >= 1; len -= 1) {
    let matches = true;
    for (let i = 0; i < len; i += 1) {
      if (!sameContextLine(existing[existing.length - len + i], incoming[i])) {
        matches = false;
        break;
      }
    }
    if (matches) {
      overlap = len;
      break;
    }
  }
  const combined = [...existing, ...incoming.slice(overlap)];
  if (combined.length <= max) return combined;
  return keepTail ? combined.slice(combined.length - max) : combined.slice(0, max);
}

export function mergeSocialContext(
  existing: SocialContextPayload,
  incoming: { before?: SocialContextLine[]; after?: SocialContextLine[] },
): SocialContextPayload {
  const before = incoming.before && incoming.before.length > 0
    ? mergeOrderedLines(existing.before, sanitizeContextLines(incoming.before, MAX_CONTEXT_BEFORE, true), MAX_CONTEXT_BEFORE, true)
    : existing.before.slice(0, MAX_CONTEXT_BEFORE);
  const after = incoming.after && incoming.after.length > 0
    ? mergeOrderedLines(existing.after, sanitizeContextLines(incoming.after, MAX_CONTEXT_AFTER, false), MAX_CONTEXT_AFTER, false)
    : existing.after.slice(0, MAX_CONTEXT_AFTER);
  return { before, after };
}

/** Encrypts a context payload for `SocialEvent.contextCipher`. Returns null when both sides are empty. */
export function encryptSocialContext(payload: SocialContextPayload): string | null {
  const before = sanitizeContextLines(payload.before, MAX_CONTEXT_BEFORE, true);
  const after = sanitizeContextLines(payload.after, MAX_CONTEXT_AFTER, false);
  if (before.length === 0 && after.length === 0) return null;
  return encryptSnippet(JSON.stringify({ v: 1, before, after }));
}

/** Decrypts `SocialEvent.contextCipher`; returns empty arrays when null, blank, or corrupted. */
export function decryptSocialContext(cipher: string | null | undefined): SocialContextPayload {
  if (!cipher) return { before: [], after: [] };
  const plain = decryptSnippet(cipher);
  if (!plain) return { before: [], after: [] };
  try {
    const parsed = JSON.parse(plain) as { before?: unknown; after?: unknown };
    const readSide = (raw: unknown, max: number, keepTail: boolean): SocialContextLine[] => {
      if (!Array.isArray(raw)) return [];
      const valid: SocialContextLine[] = [];
      for (const entry of raw) {
        if (!entry || typeof entry !== "object") continue;
        const item = entry as { text?: unknown; direction?: unknown };
        if (typeof item.text !== "string") continue;
        if (item.direction !== "inbound" && item.direction !== "outbound" && item.direction !== "unknown") continue;
        const clean = normalizeLine({ text: item.text, direction: item.direction });
        if (clean) valid.push(clean);
      }
      return sanitizeContextLines(valid, max, keepTail);
    };
    return {
      before: readSide(parsed.before, MAX_CONTEXT_BEFORE, true),
      after: readSide(parsed.after, MAX_CONTEXT_AFTER, false),
    };
  } catch {
    return { before: [], after: [] };
  }
}

/** Whether a post-context attachment is still inside the 10-minute window (+ flush grace). */
export function isWithinPostContextWindow(createdAt: Date | string, nowMs: number = Date.now()): boolean {
  const ts = typeof createdAt === "string" ? Date.parse(createdAt) : createdAt.getTime();
  if (!Number.isFinite(ts)) return false;
  return nowMs - ts <= CONTEXT_POST_WINDOW_MS + CONTEXT_POST_GRACE_MS;
}
