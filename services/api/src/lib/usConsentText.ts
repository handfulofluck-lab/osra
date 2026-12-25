import { createHash } from "node:crypto";

/**
 * #1477: the two texts a parent of a US child under 13 gets, the notice before consent and the email after each charge.
 *
 * They are legal texts. `SIGNED` stays null until the lawyer has signed them, and production has no consent step
 * without it (`usConsentStepOn` in `marketGate.ts`). The placeholder says nothing about OSRA and only lets the step be
 * tested elsewhere. English only: a translation is a legal text of its own.
 */
export type NoticeBlock =
  | { type: "heading"; text: string }
  | { type: "paragraph"; text: string }
  | { type: "list"; ordered?: true; items: string[] }
  | { type: "table"; columns: string[]; rows: string[][] };

export interface UsConsentText {
  version: string;
  notice: { title: string; blocks: NoticeBlock[]; tick: string; agree: string; decline: string };
  /** `{parentName}`, `{amount}`, `{store}`, `{date}`, `{plan}`, `{period}`, `{renewalDate}` and `{orderNumber}` are filled in. */
  chargeEmail: { subject: string; blocks: NoticeBlock[] };
}

export const SIGNED_US_CONSENT_TEXT: UsConsentText | null = null;

export const PLACEHOLDER_US_CONSENT_TEXT: UsConsentText = {
  version: "placeholder-1",
  notice: {
    title: "TEST TEXT: notice to the parent",
    blocks: [
      { type: "paragraph", text: "This is a placeholder for testing. It is not the legal notice." },
      { type: "heading", text: "TEST TEXT: heading" },
      { type: "list", items: ["Test item one", "Test item two"] },
      { type: "table", columns: ["Information", "Why", "How long"], rows: [["Test information", "Test reason", "Test period"]] },
      { type: "list", ordered: true, items: ["Test step one", "Test step two"] },
    ],
    tick: "TEST TEXT: I am this child's parent and I agree.",
    agree: "TEST TEXT: agree and continue",
    decline: "TEST TEXT: don't agree",
  },
  chargeEmail: {
    subject: "TEST TEXT: payment of {amount}",
    blocks: [
      { type: "paragraph", text: "Hello {parentName}, {store} charged {amount} on {date}. This is a placeholder for testing." },
      { type: "list", items: ["Plan: {plan}, {period}", "Next renewal: {renewalDate}", "Order number: {orderNumber}"] },
    ],
  },
};

/** Proves which words a parent saw, and tells the app that they changed since. */
export function usConsentTextHash(text: UsConsentText): string {
  return createHash("sha256").update(JSON.stringify(text), "utf8").digest("hex");
}
