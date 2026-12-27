import { createHmac } from "node:crypto";
import { getContactKeySalt } from "./socialAlertWindow.js";

export interface ReplayKeyInput {
  childId: string;
  app: string;
  contact: string;
  contactUncertain?: boolean;
  secondCopy?: boolean;
  text: string;
  /** The message's own time in epoch milliseconds, as the messaging app wrote it. */
  messageAt?: number | null;
  /** Its place among lines of the same time, sender and words in what the phone read, from 0. */
  messageIndex?: number | null;
}

/** What waits on a phone is kept for 7 days (ADR-0094), and a line is compared with the 48 hours before it (ADR-0096). */
export const MAX_CAPTURED_AGO_MS = 10 * 24 * 60 * 60_000;

/** An app that gives an older time for a message that was just read is not believed. */
const WRITTEN_BACK_MS = 7 * 24 * 60 * 60_000;

/**
 * When the phone read a message, and when the message was written, by its app. A time of writing that lies after the
 * reading or long before it can't be right (a wrong clock), so it is left out and the parent sees the time of reading.
 */
export function messageTimes(messageAt?: number | null, capturedAgoMs?: number | null, now = Date.now()): { capturedAt?: Date; writtenAt?: Date } {
  const known = typeof capturedAgoMs === "number";
  const readAt = now - (known ? capturedAgoMs : 0);
  const believable = typeof messageAt === "number" && messageAt <= readAt && messageAt >= readAt - WRITTEN_BACK_MS;
  return { ...(known ? { capturedAt: new Date(readAt) } : {}), ...(believable ? { writtenAt: new Date(messageAt) } : {}) };
}

/**
 * The mark of one message (#1981). A phone forgets which messages it has checked when it restarts, so it sends an
 * unread one again. Same child, app, copy of the app, sender, words, time and place means the same message.
 *
 * The device is left out on purpose: the message stays the same after "Remove device" and a new pairing.
 * Null when the phone sent no time: then the message is stored and told as before, because a doubled alert is better
 * than a lost one.
 *
 * An uncertain chat gets a mark too. Every message preview comes with one, because a notification never proves who
 * wrote. Same words at the same millisecond in the same app is the same message, whoever wrote it. "Uncertain" is its
 * own part, so such a message never stands for one from a confirmed chat.
 *
 * A keyed digest, and only flagged messages get one, like `templateHash` (S1).
 */
export function replayKey(input: ReplayKeyInput, env: NodeJS.ProcessEnv = process.env): string | null {
  const contact = input.contact.trim();
  if (input.messageAt == null || input.messageIndex == null) return null;
  return createHmac("sha256", getContactKeySalt(env))
    .update(JSON.stringify([
      "osra:message-replay:v1", input.childId, input.app.trim().toLowerCase(), input.secondCopy === true,
      input.contactUncertain === true || contact.length === 0, contact, input.text, input.messageAt, input.messageIndex,
    ]))
    .digest("hex");
}
