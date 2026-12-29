import type { NoticeBlock, UsConsentText } from "../usConsentText.js";
import type { EmailMessage } from "./index.js";
import { esc, interpolateText } from "./templates.js";

/**
 * #1477: the two emails of the US consent step. The words come from `usConsentText.ts` as signed, in English only, so
 * they are not in the translated files. Values are filled in after the line breaks are set and always escaped.
 */
export interface ChargeFacts {
  parentName: string;
  amount: string;
  store: string;
  date: string;
  plan: string;
  period: string;
  /** Null when the plan does not renew. The line that names it is then left out. */
  renewalDate: string | null;
  orderNumber: string;
}

const P = 'style="margin:0 0 12px;line-height:1.5"';
const CELL = 'style="border:1px solid #cfd3dc;padding:6px;text-align:left;vertical-align:top"';

function html(block: NoticeBlock): string {
  switch (block.type) {
    case "heading":
      return `<h3 style="margin:20px 0 8px;font-size:16px">${esc(block.text)}</h3>`;
    case "paragraph":
      return `<p ${P}>${esc(block.text)}</p>`;
    case "list": {
      const tag = block.ordered ? "ol" : "ul";
      return `<${tag} style="margin:0 0 12px;line-height:1.5">${block.items.map((item) => `<li>${esc(item)}</li>`).join("")}</${tag}>`;
    }
    case "table": {
      const row = (cells: string[], tag: string) => `<tr>${cells.map((cell) => `<${tag} ${CELL}>${esc(cell)}</${tag}>`).join("")}</tr>`;
      return `<table style="border-collapse:collapse;margin:0 0 12px;font-size:14px">${row(block.columns, "th")}${block.rows.map((cells) => row(cells, "td")).join("")}</table>`;
    }
  }
}

function plain(block: NoticeBlock): string {
  switch (block.type) {
    case "heading":
    case "paragraph":
      return block.text;
    case "list":
      return block.items.map((item, i) => `${block.ordered ? `${i + 1}.` : "-"} ${item}`).join("\n");
    case "table":
      return block.rows.map((cells) => cells.map((cell, i) => `${block.columns[i]}: ${cell}`).join("\n")).join("\n\n");
  }
}

function message(to: string, subject: string, title: string | null, blocks: NoticeBlock[]): EmailMessage {
  const heading = title ? `<h2 style="margin:0 0 12px;font-size:20px">${esc(title)}</h2>` : "";
  return {
    to,
    subject,
    html: `<div dir="ltr" lang="en" style="font-family:-apple-system,Segoe UI,Roboto,Arial,sans-serif;max-width:640px;margin:0 auto;padding:24px;color:#1f2430">${heading}${blocks.map(html).join("")}</div>`,
    text: [...(title ? [title] : []), ...blocks.map(plain)].join("\n\n"),
  };
}

/** The whole notice, as shown in the app. */
export function usConsentNoticeEmail(to: string, text: UsConsentText): EmailMessage {
  return message(to, text.notice.title, text.notice.title, [...text.notice.blocks, { type: "paragraph", text: text.notice.tick }]);
}

/** What the store charged. Sent after every charge. */
export function usChargeEmail(to: string, text: UsConsentText, facts: ChargeFacts): EmailMessage {
  const values = Object.fromEntries(
    // One line each, so a name can't add lines of its own.
    Object.entries(facts).filter(([, value]) => value !== null).map(([key, value]) => [key, String(value).replace(/\s+/g, " ").trim()]),
  );
  const fill = (line: string) => {
    const filled = interpolateText(line, values);
    // Only the renewal date may be missing. Any other gap is a mistake in the text, and must not reach a parent.
    const open = /\{([a-zA-Z0-9_]+)\}/.exec(line.replace(/\{([a-zA-Z0-9_]+)\}/g, (token, key: string) => (key in values || key === "renewalDate" ? "" : token)));
    if (open) throw new Error(`us charge email: nothing to fill ${open[0]} with`);
    return filled;
  };
  const lines = (items: string[]) => items.filter((item) => facts.renewalDate !== null || !item.includes("{renewalDate}")).map(fill);
  const blocks = text.chargeEmail.blocks.map((block): NoticeBlock => {
    if (block.type === "list") return { ...block, items: lines(block.items) };
    if (block.type === "table") return { ...block, rows: block.rows.map((cells) => cells.map(fill)) };
    return { ...block, text: fill(block.text) };
  });
  return message(to, fill(text.chargeEmail.subject), null, blocks);
}
