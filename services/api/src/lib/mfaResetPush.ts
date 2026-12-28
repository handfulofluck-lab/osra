import type { FastifyBaseLogger } from "fastify";
import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { mfaResetPushText, type Locale, type MfaResetPushAbout } from "./email/templates.js";
import { classifyPushError, getPushProviders } from "./push/notify.js";
import type { PushMessage } from "./push/types.js";

/**
 * ADR-0031 decision 4: the push messages of a reset. The server sends the finished text, not a wake: the parent it is
 * about is signed out at that moment, so their app can't fetch anything. The text is fixed and has no name, no address,
 * no link and no code, because a lost phone gets it too. The family's push mute doesn't apply: this is about the
 * account, not about a child.
 */

export interface PushTarget { id: string; token: string }

/** One key, so a later message about the same reset takes the place of the one before. */
const COLLAPSE_KEY = "osra-account";

export function resetPushMessage(about: MfaResetPushAbout, locale: Locale): PushMessage {
  return { ...mfaResetPushText(about, locale), data: {}, priority: "high", collapseKey: COLLAPSE_KEY, threadId: COLLAPSE_KEY };
}

/** This parent's phones that still have a valid session, inside the transaction that is about to end it. */
export async function pushTargetsOf(tx: Pick<Prisma.TransactionClient, "parent" | "parentPushToken">, parentId: string): Promise<PushTarget[]> {
  const parent = await tx.parent.findUnique({ where: { id: parentId }, select: { sessionVersion: true } });
  if (!parent) return [];
  return tx.parentPushToken.findMany({
    where: { parentId, sessionVersion: { gte: parent.sessionVersion ?? 0 } },
    select: { id: true, token: true },
  });
}

/** Send to these phones, once each and all at the same time. Never throws. Returns how many the provider took. */
export async function sendResetPush(targets: PushTarget[], message: PushMessage, log: Pick<FastifyBaseLogger, "error">): Promise<number> {
  // A parent's token is an FCM token on every platform (lib/push/notify.ts, providerFor).
  const provider = getPushProviders().get("android");
  if (!provider) return 0;
  const results = await Promise.all(targets.map(async (target) => {
    try {
      const result = await provider.send(target.token, message);
      if (result.ok) return true;
      log.error({ errorClass: classifyPushError(result) }, "[mfa-reset] push failed");
      if (result.invalidToken) await prisma.parentPushToken.deleteMany({ where: { id: target.id, token: target.token } });
    } catch {
      log.error({ errorClass: "threw" }, "[mfa-reset] push failed");
    }
    return false;
  }));
  return results.filter(Boolean).length;
}
