import { prisma } from "../db.js";
import { callAndTextListOpen, chatCheckAvailability, type MarketSignals } from "./marketGate.js";

/**
 * The parent's switch for the list of calls and text messages in OSRA Kids Full, WhatsApp calls included. It lives in
 * the rules' `socialMonitoring` map. The parent is asked during setup and nothing is chosen beforehand, so a missing
 * key means "not answered yet", and that is off. The safety check of text messages has its own switch, `sms`.
 */
export const CALL_TEXT_LIST_KEY = "call_text_list";

export function callTextListOn(socialMonitoring: unknown): boolean {
  return typeof socialMonitoring === "object" && socialMonitoring !== null &&
    (socialMonitoring as Record<string, unknown>)[CALL_TEXT_LIST_KEY] === true;
}

/** Why no call and no text message is stored. Neutral codes, because the answer reaches the child's phone. */
export type CallTextListRefusal = "calls_and_texts_not_available" | "calls_and_texts_off";

/** The country first: there the switch has no meaning. A child, family or rules that cannot be read are closed. */
export function callTextListRefusal(
  child: { family?: MarketSignals | null; ruleSet?: { socialMonitoring?: unknown } | null } | null | undefined,
): CallTextListRefusal | null {
  if (!callAndTextListOpen(child?.family)) return "calls_and_texts_not_available";
  return callTextListOn(child?.ruleSet?.socialMonitoring) ? null : "calls_and_texts_off";
}

/** [callTextListRefusal] for a stored child. */
export async function callTextListRefusalFor(childId: string): Promise<CallTextListRefusal | null> {
  return callTextListRefusal(await prisma.child.findUnique({
    where: { id: childId },
    select: {
      family: { select: { region: true, timezone: true, timezoneSource: true } },
      ruleSet: { select: { socialMonitoring: true } },
    },
  }));
}

/**
 * For the Parent app: whether this family can have the list, and whether texts can be checked for signs of danger.
 * It shows the question and the row "Text messages" only then. A child or family that cannot be read has neither.
 */
export async function textFeaturesFor(childId: string): Promise<{ callTextList: boolean; textCheck: boolean }> {
  const child = await prisma.child.findUnique({
    where: { id: childId },
    select: { family: { select: { region: true, timezone: true, timezoneSource: true } } },
  });
  if (!child?.family) return { callTextList: false, textCheck: false };
  return { callTextList: callAndTextListOpen(child.family), textCheck: chatCheckAvailability(child.family).available };
}

/**
 * Whether an `unknown_contact` alert is about a call or text. The same alert also comes from a chat app that shows a
 * number instead of a name; the phone writes "via <app>" into that one, and it follows the app's own switch.
 */
export function isCallOrTextContactAlert(category: string, body: string | null | undefined): boolean {
  return category === "unknown_contact" && !/^Child contacted\/received from \d+ via \S/.test(body ?? "");
}
