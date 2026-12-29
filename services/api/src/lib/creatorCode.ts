import type { Prisma } from "@prisma/client";

/**
 * #2484 part 9 (Karim, 28 December 2026, #617): a parent may enter a code they heard from a YouTuber, and we remember
 * which one the family used. It gives no discount and changes nothing about the family's protection or plan.
 *
 * `CREATOR_CODES` lists the codes the team has given out, separated by commas. Empty: no field in the app, and nothing is
 * saved. Only a code on that list is ever stored, so nobody can write a name or anything else into it. Production refuses
 * the setting until the privacy text that names these codes is signed and online.
 */
const SHAPE = /^[A-Z0-9]{3,20}$/;

const asWritten = (raw: string): string => raw.replace(/[\s-]/g, "").toUpperCase();

function givenOut(): Set<string> {
  return new Set((process.env.CREATOR_CODES ?? "").split(",").map(asWritten).filter((code) => SHAPE.test(code)));
}

export const creatorCodesOpen = (): boolean => givenOut().size > 0;

/** The code as we gave it out, however the parent typed it, or null when it isn't one of ours. */
export function knownCreatorCode(raw: string): string | null {
  const code = asWritten(raw);
  return givenOut().has(code) ? code : null;
}

/** The first code counts, also when two requests arrive together. Answers whether this one was saved. */
export async function saveCreatorCode(db: Prisma.TransactionClient, familyId: string, code: string): Promise<boolean> {
  const { count } = await db.family.updateMany({ where: { id: familyId, creatorCode: null }, data: { creatorCode: code, creatorCodeAt: new Date() } });
  return count > 0;
}
