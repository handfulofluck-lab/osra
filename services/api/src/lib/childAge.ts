import { z } from "zod";
import { isValidTimeZone } from "./digestSchedule.js";

/**
 * #1372: a child's age from the date of birth. The date itself stays in this file, the child's row and the parent's
 * own screens; everything else gets an age group or a yes/no.
 */

const DAY = /^(\d{4})-(\d{2})-(\d{2})$/;

/** `YYYY-MM-DD` as the UTC midnight Prisma stores in a DATE column, or null when no such day exists. */
export function parseBirthDate(value: string): Date | null {
  if (!DAY.test(value)) return null;
  const date = new Date(`${value}T00:00:00.000Z`);
  return !Number.isNaN(date.getTime()) && date.toISOString().slice(0, 10) === value ? date : null;
}

/** A real day from 1900 up to today, where today is the latest date anywhere on Earth. */
export const BirthDateSchema = z.string().transform((value, ctx) => {
  const date = parseBirthDate(value);
  if (!date || date.getUTCFullYear() < 1900 || value > dayAtOffset(new Date(), 14)) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, message: "invalid_birth_date" });
    return z.NEVER;
  }
  return date;
});

function dayAtOffset(now: Date, hours: number): string {
  return new Date(now.getTime() + hours * 3_600_000).toISOString().slice(0, 10);
}

function dayInZone(now: Date, timeZone: string): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" }).format(now);
}

/** Full years between two `YYYY-MM-DD` days. A child born on 29 February has the birthday on 1 March in other years. */
function yearsBetween(birth: string, today: string): number {
  return Number(today.slice(0, 4)) - Number(birth.slice(0, 4)) - (today.slice(5) < birth.slice(5) ? 1 : 0);
}

export interface AgeBounds { youngest: number; oldest: number }

/**
 * The child's age today in the family's [timeZone]. Without a usable zone the day can differ by place, so the ages in
 * the last and the first place on Earth are both returned, and each rule uses the one that keeps it safe. Null when
 * there is no usable date.
 */
export function ageBounds(birthDate: Date | null | undefined, timeZone: string | null, now: Date = new Date()): AgeBounds | null {
  if (!(birthDate instanceof Date) || Number.isNaN(birthDate.getTime())) return null;
  const birth = birthDate.toISOString().slice(0, 10);
  if (timeZone && isValidTimeZone(timeZone)) {
    const age = yearsBetween(birth, dayInZone(now, timeZone));
    return { youngest: age, oldest: age };
  }
  return { youngest: yearsBetween(birth, dayAtOffset(now, -12)), oldest: yearsBetween(birth, dayAtOffset(now, 14)) };
}

export const AGE_GROUPS = ["under_13", "13_to_17"] as const;
export type AgeGroup = (typeof AGE_GROUPS)[number];

/**
 * Legal pack Schedule 3.6: the age group on the day of consent, so the record proves the rule used without the date.
 * Where the day is uncertain the younger group stands. Null for an unknown date or an adult.
 */
export function ageGroup(birthDate: Date | null | undefined, timeZone: string | null, now: Date = new Date()): AgeGroup | null {
  const age = ageBounds(birthDate, timeZone, now)?.youngest;
  if (age === undefined || age < 0 || age >= 18) return null;
  return age < 13 ? "under_13" : "13_to_17";
}
