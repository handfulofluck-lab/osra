import { createHash } from "node:crypto";

/**
 * ADR-0043 D3/D4: the sign-up consent copy, served by the API so the wording and the version that is
 * recorded against it live in one place. The app renders what this returns; it carries no legal text of
 * its own, which is what makes `textHash` mean something (#846 part A).
 *
 * **Box 1 by default.** Counsel's 16 Nov amendment (A2, A8/C19) removed the marketing purpose and parks the
 * training one until its evidence exists, so a copy that offered more boxes would describe choices the server
 * refuses. ADR-0043 box 2 (`ai_improvement`, #1305 F1) is a second entry with its own key and its own hash,
 * served **only** while `CONSENT_AI_IMPROVEMENT_VISIBLE=true` (off unless set; production leaves it unset).
 * Box 1's text, hash and `textVersion` are unchanged by it: the version names the sign-up copy, each row's
 * `textHash` names the exact wording of its own box, and bumping the version would send every existing parent
 * back to the re-accept screen for a box whose words did not change.
 *
 * The texts are the ones issued by counsel (A1, ADR-0043 `signup-v1`) and the Arabic Language Bureau
 * (#846 comment 6923432616), byte for byte. The two Arabic URLs are the Arabic pages the Bureau's link
 * labels point at, the same pair the parent app's tests already pin.
 */
export const CONSENT_TEXT_VERSION = "signup-v1";

type CopyLocale = "en" | "ar";

interface CopyEntry {
  text: string;
  links: { terms: string; privacy: string };
}

const COPY: Record<CopyLocale, CopyEntry> = {
  en: {
    text:
      "I am an adult and the parent, legal guardian or other person legally allowed to care for each child I add to OSRA. I accept the OSRA [Terms of Use](https://osratech.com/terms) and I have read the [Privacy Policy](https://osratech.com/privacy).",
    links: { terms: "https://osratech.com/terms", privacy: "https://osratech.com/privacy" },
  },
  ar: {
    text:
      "أُقرّ بأنني بلغت سن الرشد، وبأنني أحد والدَي كل طفل أضيفه إلى تطبيق أسرة أو وصيّه القانوني أو شخص آخر مخوّل قانونًا برعايته. وأقبل [شروط استخدام تطبيق أسرة](https://osratech.com/terms)، وقد قرأت [سياسة الخصوصية](https://osratech.com/privacy).",
    links: { terms: "https://osratech.com/terms", privacy: "https://osratech.com/privacy" },
  },
};

/**
 * ADR-0043 box 2, the AI-training opt-in, sign-up variant from the legal pack (#1305 F1), byte for byte.
 * The Arabic text is the Arabic Language Bureau's approved translation (#1322, comment 7259775795), not
 * counsel-approved legal copy; any English change requires a fresh Bureau translation before serving Arabic.
 */
const AI_IMPROVEMENT_TEXT_EN =
  "Help make OSRA's safety alerts better. OSRA may keep short parts of your children's chats, at most 240 characters each, with names and other personal details replaced, for up to 24 months, to train OSRA's own safety model. The parts kept are still personal data. We keep only lines your children wrote, never what friends wrote, and never anything sexual, any image, voice note or video. We use nothing from before today. This is optional. Saying no changes nothing else in OSRA. You can switch it off at any time in Settings, and we then delete what we kept within 30 days.";

const AI_IMPROVEMENT_TEXT_AR =
  "المساعدة في تحسين تنبيهات السلامة. قد يحتفظ تطبيق أسرة بأجزاء قصيرة من محادثات أطفالك، لا يتجاوز كل جزء منها 240 حرفًا، بعد استبدال الأسماء وغيرها من البيانات الشخصية فيها، لمدة تصل إلى 24 شهرًا، لتدريب نموذج السلامة الخاص بتطبيق أسرة. وتظل الأجزاء المحفوظة بيانات شخصية. ولا نحتفظ إلا بالأسطر التي كتبها أطفالك أنفسهم، ولا نحتفظ أبدًا بما كتبه أصدقاؤهم، ولا بأي محتوى جنسي أو صورة أو رسالة صوتية أو فيديو. ولا نستخدم شيئًا يعود إلى ما قبل اليوم. هذا اختياري، ورفضك لا يغيّر أي شيء آخر في تطبيق أسرة. ويمكنك إيقافه في أي وقت من «الإعدادات»، وعندها نحذف ما احتفظنا به خلال 30 يومًا.";

const AI_IMPROVEMENT_COPY: Partial<Record<CopyLocale, string>> = {
  en: AI_IMPROVEMENT_TEXT_EN,
  ar: AI_IMPROVEMENT_TEXT_AR,
};

/**
 * The server switch for box 2 (#1305 F1). Off unless `CONSENT_AI_IMPROVEMENT_VISIBLE=true`, read on every call
 * so the copy, the sign-up check and the write check can never disagree within one process. While it is off,
 * `ai_improvement` is a parked purpose exactly as before: not served, and refused by name if sent.
 */
export function aiImprovementVisible(env: NodeJS.ProcessEnv = process.env): boolean {
  return String(env.CONSENT_AI_IMPROVEMENT_VISIBLE ?? "").trim().toLowerCase() === "true";
}

/** SHA-256 of the exact text served, lowercase hex — the value a consent row records (ADR-0043 D1). */
export function consentTextHash(text: string): string {
  return createHash("sha256").update(text, "utf8").digest("hex");
}

export interface TermsPurposeCopy {
  key: "terms_privacy";
  required: true;
  text: string;
  textHash: string;
  links: { terms: string; privacy: string };
}

export interface AiImprovementPurposeCopy {
  key: "ai_improvement";
  required: false;
  /** The locale of this box's text, which can differ from the copy's while a translation is missing. */
  locale: CopyLocale;
  text: string;
  textHash: string;
}

export type PurposeCopy = TermsPurposeCopy | AiImprovementPurposeCopy;

export interface ConsentCopy {
  textVersion: string;
  /** The locale actually served: an unsupported request falls back to English, and says so. */
  locale: CopyLocale;
  /** Box 1 always comes first; box 2 follows only while its switch is on. */
  purposes: [TermsPurposeCopy, ...AiImprovementPurposeCopy[]];
}

/**
 * The copy for one requested locale. Only the two locales the app ships are served; a request for any
 * other language gets English and `locale: "en"`, rather than an error — a sign-up page that cannot read
 * the terms is worse than one that shows them in the default language (ADR-0042 adds locales here).
 */
export function consentCopyFor(requested: string | undefined, env: NodeJS.ProcessEnv = process.env): ConsentCopy {
  const locale: CopyLocale = (requested ?? "").trim().toLowerCase().startsWith("ar") ? "ar" : "en";
  const entry = COPY[locale];
  const purposes: ConsentCopy["purposes"] = [
    {
      key: "terms_privacy",
      required: true,
      text: entry.text,
      textHash: consentTextHash(entry.text),
      links: entry.links,
    },
  ];
  if (aiImprovementVisible(env)) {
    const aiLocale: CopyLocale = AI_IMPROVEMENT_COPY[locale] !== undefined ? locale : "en";
    const text = AI_IMPROVEMENT_COPY[aiLocale] ?? AI_IMPROVEMENT_TEXT_EN;
    purposes.push({ key: "ai_improvement", required: false, locale: aiLocale, text, textHash: consentTextHash(text) });
  }
  return { textVersion: CONSENT_TEXT_VERSION, locale, purposes };
}

