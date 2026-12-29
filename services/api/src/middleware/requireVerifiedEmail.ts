import type { FastifyReply, FastifyRequest } from "fastify";
import { prisma } from "../db.js";

/**
 * ADR-0051 §4: server-side enforcement of parent email verification. Hiding a control is not enforcement;
 * these answer `403 email_verification_required`.
 *
 * - `required` is `emailVerificationRequiredAt != null` (accounts created or changed after ADR-0051). Legacy
 *   accounts have null: they see the banner but are not cut off from children they already manage.
 * - `verified` is `emailVerifiedAt != null`.
 */
export type EmailVerificationState = { verified: boolean; required: boolean };

export const EMAIL_VERIFICATION_REQUIRED = { error: "email_verification_required" } as const;

type Cached = { emailVerification?: EmailVerificationState | null };

/** One read per request, shared by every guard on it. Null when the token names no parent row. */
export async function loadEmailVerificationState(req: FastifyRequest): Promise<EmailVerificationState | null> {
  const cache = req as unknown as Cached;
  if (cache.emailVerification !== undefined) return cache.emailVerification;
  const sub = (req.user as { sub?: string } | undefined)?.sub;
  const row = sub
    ? await prisma.parent.findUnique({
        where: { id: sub },
        select: { emailVerifiedAt: true, emailVerificationRequiredAt: true },
      })
    : null;
  const state = row
    ? { verified: row.emailVerifiedAt != null, required: row.emailVerificationRequiredAt != null }
    : null;
  cache.emailVerification = state;
  return state;
}

/** True when the account is subject to enforcement and has not confirmed its address. */
export const isRequiredUnverified = (state: EmailVerificationState | null): boolean =>
  state !== null && state.required && !state.verified;

/** preHandler (after requireParent): every account, legacy included, must have verified mail. Billing. */
export async function requireVerifiedEmail(req: FastifyRequest, reply: FastifyReply): Promise<void> {
  const state = await loadEmailVerificationState(req);
  if (!state) {
    await reply.code(401).send({ error: "unauthorized" });
    return;
  }
  if (!state.verified) await reply.code(403).send(EMAIL_VERIFICATION_REQUIRED);
}

/** preHandler (after requireParent): only accounts with `emailVerificationRequiredAt` must be verified. Pairing, Allow. */
export async function requireVerifiedEmailWhenRequired(req: FastifyRequest, reply: FastifyReply): Promise<void> {
  if (isRequiredUnverified(await loadEmailVerificationState(req))) {
    await reply.code(403).send(EMAIL_VERIFICATION_REQUIRED);
  }
}

/**
 * What a parent whose required address isn't confirmed can neither read nor change: everything about a child, a device
 * or an alert, the ticket for the live connection, and the push address, because pushes carry whole alerts. A new route
 * under one of these paths is covered without a line of its own. `/v1/family/me` isn't here on purpose: it stays the
 * bootstrap response and redacts its own child collections. Sign-in, confirming the address, invitations, and deleting
 * the account or the family stay open.
 */
export const CONFIRMED_ADDRESS_PATHS = [
  "/v1/alerts",
  "/v1/help-requests",
  "/v1/location",
  "/v1/reports",
  "/v1/digests",
  "/v1/social",
  "/v1/insights",
  "/v1/devices",
  "/v2/devices",
  "/v1/rules",
  "/v1/controls",
  "/v1/content",
  "/v1/family/children",
  "/v1/family/export",
  "/v1/ws-ticket",
] as const;

/** Taking something back stays possible: refusing a phone, withdrawing a consent, signing a phone off from pushes. */
export const ALWAYS_OPEN = new Set(["POST /v1/devices/pair/claims/:claimId/deny", "POST /v1/family/children/:id/consent/revoke"]);
export const ALSO_COVERED = new Set(["POST /v1/me/push-token"]);

/** `route` is the registered pattern of the route that will answer (`req.routeOptions.url`), not the request's address. */
export function needsConfirmedAddress(method: string, route: string | undefined): boolean {
  if (!route) return false;
  const name = `${method} ${route}`;
  if (ALWAYS_OPEN.has(name)) return false;
  return ALSO_COVERED.has(name) || CONFIRMED_ADDRESS_PATHS.some((path) => route === path || route.startsWith(`${path}/`));
}

/**
 * Global preHandler, registered after `sessionGuardHook` (which verified the JWT): a parent token on a required,
 * unverified account gets 403 there. Device tokens and unauthenticated requests are untouched.
 */
export async function emailVerificationGuard(req: FastifyRequest, reply: FastifyReply): Promise<void> {
  if (!needsConfirmedAddress(req.method, req.routeOptions.url)) return;
  const user = req.user as { role?: string; sub?: string } | undefined;
  if (user?.role !== "parent" || !user.sub) return;
  if (isRequiredUnverified(await loadEmailVerificationState(req))) {
    await reply.code(403).send(EMAIL_VERIFICATION_REQUIRED);
  }
}
