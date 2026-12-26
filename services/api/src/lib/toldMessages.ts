import { createHmac } from "node:crypto";
import type { getRedis } from "../redis.js";

/**
 * ADR-0091 (#1430): a parent is told once about a message, not again for the same words within ten minutes.
 *
 * The phone can read one message several times: from the notification, in the open chat, and once more when the name
 * of the chat is missing for a moment. The words alone don't prove that two reads are one message, because two people
 * can write the same. So a read is a repeat only when the name of the chat is the same, or when one of the two reads
 * has no name. Names are compared cleaned, confirmed or not. A read without a name stands for one message only: once a
 * named read has claimed it, another name with the same words is a message of its own.
 *
 * Kept in Redis for one window, per child, app and copy of the app, under a keyed digest: no words and no name. When
 * Redis can't answer, nothing is a repeat and the parent is notified.
 */

type Redis = ReturnType<typeof getRedis>;

export interface ToldMessage {
  /** The alert that carries the message. */
  alertId: string;
  /** The contact key of that alert. */
  contactKey: string;
  /** Digest of the chat name, or "" when the read had none. */
  nameKey: string;
  /** Rank of the severity the parent was told. */
  rank: number;
  /** Epoch milliseconds of the first read. */
  at: number;
}

export interface MessageRead {
  childId: string;
  appName: string;
  secondCopy: boolean;
  text: string;
  contact: string;
}

const digest = (salt: Buffer, ...parts: string[]) =>
  createHmac("sha256", salt).update(["told-message:v1", ...parts].join("\u0000")).digest("hex").slice(0, 32);

/** "(2 messages)" beside a chat name, as notifications write it, in the seven languages. A plain "(2)" can be part of a name. */
const MESSAGE_COUNT =
  /\((?=[^()]*\p{Nd})[^()]*(?:messages?|mesaj|pesan|mesej|رسالة|رسائل|پیغام|پیغامات|میسج)[^()]*\)|\(رسالتان[^()]*\)/giu;

/** The chat name for comparison only: without invisible marks, extra spaces and a count of messages. */
export const cleanName = (contact: string) =>
  contact.normalize("NFC").replace(/\p{Cf}/gu, "").replace(MESSAGE_COUNT, " ").replace(/\s+/g, " ").trim().toLowerCase();

const words = (text: string) => text.normalize("NFC").trim().replace(/\s+/g, " ");

/** Null when there are no words to compare. */
export function toldMessageKeys(read: MessageRead, salt: Buffer): { key: string; nameKey: string } | null {
  const text = words(read.text);
  if (!text) return null;
  const app = read.appName.trim().toLowerCase();
  const copy = read.secondCopy ? "2" : "1";
  const name = cleanName(read.contact);
  return {
    key: `social:told:${read.childId}:${app}:${copy}:${digest(salt, "text", read.childId, app, copy, text)}`,
    nameKey: name ? digest(salt, "name", read.childId, name) : "",
  };
}

/** The earlier read that this one repeats. The same name wins over a read without a name. */
export function findRepeated(entries: readonly ToldMessage[], nameKey: string): ToldMessage | null {
  const same = entries.find((entry) => entry.nameKey === nameKey);
  if (same) return same;
  if (nameKey === "") return entries.at(-1) ?? null;
  return entries.find((entry) => entry.nameKey === "") ?? null;
}

export async function readToldMessages(redis: Redis, key: string, nowMs: number, windowMs: number): Promise<ToldMessage[]> {
  try {
    const parsed: unknown = JSON.parse((await redis.get(key)) ?? "[]");
    if (!Array.isArray(parsed)) return [];
    return parsed.filter((entry): entry is ToldMessage =>
      typeof entry?.alertId === "string" && typeof entry.contactKey === "string" && typeof entry.nameKey === "string" &&
      typeof entry.rank === "number" && typeof entry.at === "number" && nowMs - entry.at < windowMs);
  } catch {
    return [];
  }
}

/** Written only after the alert was stored, so a try that broke off never silences the next one. */
export async function writeToldMessages(redis: Redis, key: string, entries: ToldMessage[], windowMs: number): Promise<void> {
  await redis.set(key, JSON.stringify(entries.slice(-20)), "EX", Math.ceil(windowMs / 1000)).catch(() => undefined);
}

/**
 * ADR-0091 §1 (Codex on #2239): what one person has used of the three places, over all alerts that show the same name.
 * A name read from a notification and the same name read in the open chat keep separate alerts (#1721), but they are one
 * person for the count. Kept in Redis until the ten minutes end. Null for a chat without a name: there each alert
 * counts for itself.
 */
export interface PersonNotices {
  used: number;
  /** Epoch milliseconds. The end of the ten minutes for all alerts of this person. */
  until: number;
  /** Highest severity rank the parent was told about this person. */
  rank: number;
}

export function personNoticesKey(
  person: { childId: string; appName: string; secondCopy: boolean; contact: string },
  salt: Buffer,
): string | null {
  const name = cleanName(person.contact);
  if (!name) return null;
  const app = person.appName.trim().toLowerCase();
  return `social:person:${person.childId}:${app}:${person.secondCopy ? "2" : "1"}:${digest(salt, "name", person.childId, name)}`;
}

/** Null when nothing is known, also when Redis can't answer: then the alert's own count decides. */
export async function readPersonNotices(redis: Redis, key: string | null, nowMs: number): Promise<PersonNotices | null> {
  if (!key) return null;
  try {
    const parsed = JSON.parse((await redis.get(key)) ?? "null") as Partial<PersonNotices> | null;
    if (!parsed || !Number.isSafeInteger(parsed.used) || !Number.isSafeInteger(parsed.rank) || typeof parsed.until !== "number") return null;
    return parsed.until > nowMs ? (parsed as PersonNotices) : null;
  } catch {
    return null;
  }
}

/** Written only after the alert was stored, like the words. */
export async function writePersonNotices(redis: Redis, key: string | null, person: PersonNotices, nowMs: number): Promise<void> {
  const seconds = Math.ceil((person.until - nowMs) / 1000);
  if (!key || !(seconds > 0)) return;
  await redis.set(key, JSON.stringify(person), "EX", seconds).catch(() => undefined);
}
