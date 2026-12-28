import { prisma } from "../db.js";
import { raiseAlertOnce } from "./alerts.js";
import { getEmailSender, type EmailResult } from "./email/index.js";
import { afterRestoreEmail, normalizeEmailLocale } from "./email/templates.js";

/**
 * After a restore from a backup, by hand once the server is open again (`scripts/restore-message.ts`): one email to every
 * parent and one notice in the app per family. `DigestSend` remembers who got the email, and the notice carries the restore
 * and the family in its key, so a second run only goes on where the first stopped.
 */
const KIND = "after_restore";
const PAGE = 200;
const TRIES = 3;

interface Restore { id: string; to: Date; everybody: boolean; notifications: ReadonlySet<string>; datesOfBirth: ReadonlySet<string> }

/** The last restore of this database, with the children `restore-replay` noted for a second look. */
async function lastRestore(restoreId: string, from: Date): Promise<Restore> {
  const state = await prisma.restoreRecordState.findUniqueOrThrow({ where: { id: 1 } });
  if (!restoreId || state.restoreId !== restoreId || !state.lostAt) throw new Error("restore message: the replay for this RESTORE_ID isn't finished");
  if (!state.openedAt) throw new Error("restore message: no server has opened since the restore, so the parents couldn't look at anything");
  if (from >= state.lostAt) throw new Error(`restore message: the backup must be from before the loss at ${state.lostAt.toISOString()}`);
  const noted = state.lookAgain as Record<string, unknown>;
  const children = (kind: string) => (Array.isArray(noted[kind]) ? noted[kind].map(String) : []);
  return {
    id: restoreId, to: state.lostAt, everybody: noted.everybody !== false,
    notifications: new Set([...children("contacts_changed"), ...children("mutes_changed")]), datesOfBirth: new Set(children("birth_date_changed")),
  };
}

/** A provider's answer can carry the parent's address, and logs are kept for months. */
const withoutAddress = (reason: string) => reason.replace(/[^\s<>"',;:]+@[^\s<>"',;:]+/g, "<address>");

const period = (restore: Restore, parentId: string) => `${restore.id}:${parentId}`;

/** The parents who haven't got the message yet, a page of families at a time. */
async function* waitingParents(restore: Restore) {
  for (let after = ""; ;) {
    const families = await prisma.family.findMany({
      where: { id: { gt: after } }, orderBy: { id: "asc" }, take: PAGE,
      select: {
        id: true, timezone: true, children: { select: { id: true } },
        // Whoever signed up after the restore has lost nothing.
        parents: { where: { createdAt: { lt: restore.to } }, orderBy: { id: "asc" }, select: { id: true, email: true, language: true } },
      },
    });
    if (families.length === 0) return;
    after = families.at(-1)!.id;
    const familyId = { in: families.map((f) => f.id) };
    const sent = new Set((await prisma.digestSend.findMany({ where: { familyId, kind: KIND } })).map((s) => s.period));
    // The replay emptied these families' digest lists.
    const noList = new Set((await prisma.digestPrefs.findMany({ where: { familyId, recipientsUnknown: true } })).map((p) => p.familyId));
    for (const { parents, children, ...family } of families) {
      const about = (noted: ReadonlySet<string>) => restore.everybody || children.some((c) => noted.has(c.id));
      const lines = { notifications: about(restore.notifications) || noList.has(family.id), datesOfBirth: about(restore.datesOfBirth) };
      for (const parent of parents) if (!sent.has(period(restore, parent.id))) yield { family, parent, lines };
    }
  }
}

/**
 * The same words in the app. An app that doesn't know the category yet shows this English text, under "Alert" in the other
 * languages. As `tamper` it would say "Protection tampered with" there.
 */
async function raiseNotice(restore: Restore, from: Date, family: { id: string; timezone: string }, lines: { notifications: boolean; datesOfBirth: boolean }) {
  const { subject, text } = afterRestoreEmail("", { from, to: restore.to, timeZone: family.timezone, ...lines }, "en");
  await raiseAlertOnce({
    childId: null, familyId: family.id, severity: "warning", category: KIND, title: subject,
    body: text.slice(text.indexOf(subject) + subject.length).trim(),
    bodyKey: "alertBodyAfterRestoreCheckSettings",
    params: { from: from.toISOString(), to: restore.to.toISOString(), timeZone: family.timezone, ...lines },
    dedupeKey: `${KIND}:${period(restore, family.id)}`,
  });
}

export interface RestoreMessageOptions {
  restoreId: string;
  /** The moment the backup was taken: changes after it may be missing. */
  from: Date;
}

export async function countRestoreMessages(opts: RestoreMessageOptions): Promise<number> {
  let count = 0;
  for await (const _ of waitingParents(await lastRestore(opts.restoreId, opts.from))) count += 1;
  return count;
}

export async function sendRestoreMessages(
  opts: RestoreMessageOptions & { parents: number; log?: (line: string) => void; pauseMs?: number },
): Promise<{ sent: number; refused: number; failed: number }> {
  const restore = await lastRestore(opts.restoreId, opts.from);
  const waiting = await countRestoreMessages(opts);
  if (waiting !== opts.parents) throw new Error(`restore message: ${waiting} parents are waiting, not ${opts.parents}. Run "check" again`);
  const result = { sent: 0, refused: 0, failed: 0 };
  let noticed = "";
  for await (const { family, parent, lines } of waitingParents(restore)) {
    if (noticed !== family.id) await raiseNotice(restore, opts.from, family, lines);
    noticed = family.id;
    const message = {
      ...afterRestoreEmail(parent.email, { from: opts.from, to: restore.to, timeZone: family.timezone, ...lines }, normalizeEmailLocale(parent.language)),
      idempotencyKey: `${KIND}:${period(restore, parent.id)}`,
    };
    let answer: EmailResult = { ok: false, reason: "not tried", retryable: true };
    for (let i = 0; i < TRIES && !answer.ok && answer.retryable; i++) {
      if (i > 0) await new Promise((resolve) => { setTimeout(resolve, (opts.pauseMs ?? 2_000) * i); });
      answer = await getEmailSender().send(message).catch((err: unknown) => ({ ok: false, reason: String(err), retryable: true }));
    }
    if (answer.ok && answer.delivered === false) throw new Error("restore message: no email provider is set here, so nothing goes out");
    if (!answer.ok && answer.retryable) {
      result.failed += 1; // no row, so the next run tries again
      opts.log?.(`parent ${parent.id}: ${withoutAddress(answer.reason)}`);
      continue;
    }
    await prisma.digestSend.create({
      data: { familyId: family.id, kind: KIND, period: period(restore, parent.id), ...(answer.ok ? {} : { failedReason: answer.reason }) },
    });
    if (answer.ok) result.sent += 1;
    else {
      result.refused += 1;
      opts.log?.(`parent ${parent.id}: refused for good: ${withoutAddress(answer.reason)}`);
    }
    if ((result.sent + result.refused) % 500 === 0) opts.log?.(`${result.sent + result.refused} of ${waiting}`);
  }
  return result;
}
