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
 * **Approval 1 (FINAL-2026-11-29, #1371):** behind `CONSENT_APPROVAL1_ENABLED=true` (default off until
 * Bureau-approved Approval 1 Arabic and published document URLs/hashes are ready), `GET /v1/consent-copy`
 * and `GET /v1/me/consents` serve `textVersion: "FINAL-2026-11-29"` and the top-level `approval1` block
 * matching Schedule 3.3 verbatim. While the switch is off, the `approval1` key is omitted completely and
 * `signup-v1` stays active untouched.
 *
 * The legacy texts are the ones issued by counsel (A1, ADR-0043 `signup-v1`) and the Arabic Language Bureau
 * (#846 comment 6923432616), byte for byte. The two Arabic URLs are the Arabic pages the Bureau's link
 * labels point at, the same pair the parent app's tests already pin.
 */
export const CONSENT_TEXT_VERSION = "signup-v1";

/** Final legal pack version (#1371 / #1330 `RELEASE-MANIFEST.json`). */
export const APPROVAL1_TEXT_VERSION = "FINAL-2026-11-29";

/**
 * Verified SHA-256 of `docs/legal/final/OSRA-FINAL-PRODUCTION-IMPLEMENTATION-PACK.md`
 * (`RELEASE-MANIFEST.json`, PR #1330).
 */
export const FINAL_PACK_SHA256 = "3e73a685c332b5ebddea9fcd5417effaa55793aec70a0a125e08abc8027ac762";

/**
 * Explicitly marked synthetic fixture proof value while individual published per-document pins from
 * #1330 remain unapproved (Claude 7319886788, Codex 7319601428, Ahmed 7319834358). The `fixture-`
 * prefix guarantees no staging record can be misread as a real per-document hash, and
 * `scripts/check-production-taskdef.mjs` forbids `CONSENT_APPROVAL1_ENABLED` in production until
 * real per-document pins replace this constant.
 */
export const APPROVAL1_FIXTURE_DOC_SHA256 = `fixture-${FINAL_PACK_SHA256}`;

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
 * Schedule 3.3 ("Screen A — mandatory Approval 1 wording") from `FINAL-2026-11-29` (#1371 / #1330), verbatim.
 * Arabic is the Arabic Language Bureau's approved clause-by-clause translation (#1390 comment 7315656305),
 * copied byte for byte with no rewording.
 */
const APPROVAL1_TITLE_EN = "Required Service and Safety Processing Acceptance";
const APPROVAL1_NOTICE_EN =
  "To create and use an OSRA account, you must accept the Terms of Use and acknowledge the Privacy Policy. This Approval 1 covers the core processing needed to provide, secure and support your selected service. It does not consent to AI model learning. Location, Chat Check and other optional features have separate notices and permissions. AI model learning has a separate optional Approval 2 that you may decline without losing unrelated core services.";
const APPROVAL1_CHECKBOX_EN =
  "I accept the Terms of Use, acknowledge the Privacy Policy and confirm that I am legally an adult and have current lawful authority for each child and device I add. I authorize the disclosed core service and safety processing. I understand that this Approval 1 does not authorize AI model learning.";
const APPROVAL1_ACCEPT_EN = "Accept and continue";
export const APPROVAL1_BILLING_ADDENDUM_EN =
  "I accept the displayed price, billing period, renewal and cancellation terms. I understand that payment is not consent to optional AI model learning and does not activate a restricted feature.";
export const APPROVAL1_BILLING_LABEL_EN = "Billing terms";

const APPROVAL1_TITLE_AR = "قبول إلزامي لمعالجة البيانات اللازمة للخدمة والسلامة";
const APPROVAL1_NOTICE_AR =
  "لإنشاء حساب في تطبيق أسرة واستخدامه، يلزم قبول شروط الاستخدام والإقرار بالاطّلاع على سياسة الخصوصية. تشمل الموافقة رقم 1 هذه المعالجة الأساسية للبيانات اللازمة لتقديم الخدمة المختارة وتأمينها ودعمها. وهي لا تتضمن الموافقة على تعلّم نماذج الذكاء الاصطناعي. أما تحديد الموقع و«فحص المحادثات» وغيرهما من الميزات الاختيارية، فلكلٍّ منها إشعارات وأذونات مستقلة. ولتعلّم نماذج الذكاء الاصطناعي موافقة اختيارية مستقلة هي الموافقة رقم 2، ويمكن رفضها دون فقدان الخدمات الأساسية غير المرتبطة بها.";
const APPROVAL1_CHECKBOX_AR =
  "أقبل شروط الاستخدام، وأُقرّ باطّلاعي على سياسة الخصوصية، وأؤكّد أنني بلغت سن الرشد قانونًا وأن لديّ صلاحية قانونية سارية على كل طفل وكل جهاز أضيفه. وأُجيز ما أُفصح عنه من معالجة للبيانات لأغراض الخدمة الأساسية والسلامة. وأُدرك أن الموافقة رقم 1 هذه لا تُجيز تعلّم نماذج الذكاء الاصطناعي.";
const APPROVAL1_ACCEPT_AR = "قبول ومتابعة";
export const APPROVAL1_BILLING_ADDENDUM_AR =
  "أقبل السعر المعروض وفترة الفوترة وشروط التجديد والإلغاء. وأُدرك أن الدفع ليس موافقة على التعلّم الاختياري لنماذج الذكاء الاصطناعي، ولا يُفعّل أي ميزة مقيّدة.";
export const APPROVAL1_BILLING_LABEL_AR = "شروط الفوترة";

export interface Approval1Document {
  label: string;
  href: string;
  version: string;
  sha256: string;
}

export interface Approval1Documents {
  terms: Approval1Document;
  privacy: Approval1Document;
  coreDataFlow: Approval1Document;
  billing?: Approval1Document;
}

export interface Approval1Copy {
  textVersion: string;
  locale: CopyLocale;
  textHash: string;
  title: string;
  notice: string;
  checkboxLabel: string;
  acceptLabel: string;
  documents: Approval1Documents;
  billingAddendum?: string;
}

interface Approval1LocaleBundle {
  title: string;
  notice: string;
  checkboxLabel: string;
  acceptLabel: string;
  documents: Approval1Documents;
  billingAddendum?: string;
}

const APPROVAL1_BUNDLES: Record<CopyLocale, Approval1LocaleBundle> = {
  en: {
    title: APPROVAL1_TITLE_EN,
    notice: APPROVAL1_NOTICE_EN,
    checkboxLabel: APPROVAL1_CHECKBOX_EN,
    acceptLabel: APPROVAL1_ACCEPT_EN,
    documents: {
      terms: {
        label: "Terms of Use",
        href: "https://osratech.com/terms",
        version: APPROVAL1_TEXT_VERSION,
        sha256: APPROVAL1_FIXTURE_DOC_SHA256,
      },
      privacy: {
        label: "Privacy Policy",
        href: "https://osratech.com/privacy",
        version: APPROVAL1_TEXT_VERSION,
        sha256: APPROVAL1_FIXTURE_DOC_SHA256,
      },
      coreDataFlow: {
        label: "Core data-flow notice",
        href: "https://osratech.com/privacy#data-flow",
        version: APPROVAL1_TEXT_VERSION,
        sha256: APPROVAL1_FIXTURE_DOC_SHA256,
      },
    },
  },
  ar: {
    title: APPROVAL1_TITLE_AR,
    notice: APPROVAL1_NOTICE_AR,
    checkboxLabel: APPROVAL1_CHECKBOX_AR,
    acceptLabel: APPROVAL1_ACCEPT_AR,
    documents: {
      terms: {
        label: "شروط الاستخدام",
        href: "https://osratech.com/terms",
        version: APPROVAL1_TEXT_VERSION,
        sha256: APPROVAL1_FIXTURE_DOC_SHA256,
      },
      privacy: {
        label: "سياسة الخصوصية",
        href: "https://osratech.com/privacy",
        version: APPROVAL1_TEXT_VERSION,
        sha256: APPROVAL1_FIXTURE_DOC_SHA256,
      },
      coreDataFlow: {
        label: "إشعار تدفّق البيانات الأساسية",
        href: "https://osratech.com/privacy#data-flow",
        version: APPROVAL1_TEXT_VERSION,
        sha256: APPROVAL1_FIXTURE_DOC_SHA256,
      },
    },
  },
};

/**
 * The server switch for box 2 (#1305 F1). Off unless `CONSENT_AI_IMPROVEMENT_VISIBLE=true`, read on every call
 * so the copy, the sign-up check and the write check can never disagree within one process. While it is off,
 * `ai_improvement` is a parked purpose exactly as before: not served, and refused by name if sent.
 */
export function aiImprovementVisible(env: NodeJS.ProcessEnv = process.env): boolean {
  return String(env.CONSENT_AI_IMPROVEMENT_VISIBLE ?? "").trim().toLowerCase() === "true";
}

/**
 * The server switch for Approval 1 (`FINAL-2026-11-29`, #1371). Off unless `CONSENT_APPROVAL1_ENABLED=true`,
 * read on every call so `/v1/consent-copy`, `/v1/auth/register`, and `/v1/me/consents` never disagree.
 */
export function approval1Enabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return String(env.CONSENT_APPROVAL1_ENABLED ?? "").trim().toLowerCase() === "true";
}

/** The active `terms_privacy` text version for this process's configuration. */
export function activeConsentTextVersion(env: NodeJS.ProcessEnv = process.env): string {
  return approval1Enabled(env) ? APPROVAL1_TEXT_VERSION : CONSENT_TEXT_VERSION;
}

/** SHA-256 of the exact text served, lowercase hex — the value a consent row records (ADR-0043 D1). */
export function consentTextHash(text: string): string {
  return createHash("sha256").update(text, "utf8").digest("hex");
}

/**
 * Deterministic canonical wording serialized for Approval 1 hashing and ledger `exact_wording` storage.
 * Any change to any Screen A string changes this exact output and its SHA-256 `textHash`.
 */
export function approval1ExactWording(bundle: {
  title: string;
  notice: string;
  checkboxLabel: string;
  acceptLabel: string;
  billingAddendum?: string;
}): string {
  const parts = [
    `title: ${bundle.title}`,
    `notice: ${bundle.notice}`,
    `checkboxLabel: ${bundle.checkboxLabel}`,
    `acceptLabel: ${bundle.acceptLabel}`,
  ];
  if (bundle.billingAddendum) {
    parts.push(`billingAddendum: ${bundle.billingAddendum}`);
  }
  return parts.join("\n");
}

/** Compact canonical document version summary stored on `parent_consent_events.document_version`. */
export function approval1DocumentVersionSummary(documents: Approval1Documents): string {
  const entries: Array<[string, Approval1Document]> = [
    ["terms", documents.terms],
    ["privacy", documents.privacy],
    ["coreDataFlow", documents.coreDataFlow],
  ];
  if (documents.billing) entries.push(["billing", documents.billing]);
  return entries.map(([key, doc]) => `${key}:${doc.version}`).join(",");
}

function buildApproval1Copy(requestedLocale: CopyLocale): Approval1Copy {
  const effectiveLocale: CopyLocale = APPROVAL1_BUNDLES[requestedLocale] !== undefined ? requestedLocale : "en";
  const bundle = APPROVAL1_BUNDLES[effectiveLocale] ?? APPROVAL1_BUNDLES.en!;
  const documents: Approval1Documents = {
    terms: { ...bundle.documents.terms },
    privacy: { ...bundle.documents.privacy },
    coreDataFlow: { ...bundle.documents.coreDataFlow },
    ...(bundle.documents.billing ? { billing: { ...bundle.documents.billing } } : {}),
  };
  const wording = approval1ExactWording(bundle);
  return {
    textVersion: APPROVAL1_TEXT_VERSION,
    locale: effectiveLocale,
    textHash: consentTextHash(wording),
    title: bundle.title,
    notice: bundle.notice,
    checkboxLabel: bundle.checkboxLabel,
    acceptLabel: bundle.acceptLabel,
    documents,
    ...(bundle.billingAddendum ? { billingAddendum: bundle.billingAddendum } : {}),
  };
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
  /** Present only when `CONSENT_APPROVAL1_ENABLED=true` (#1371); omitted when disabled. */
  approval1?: Approval1Copy;
  /** Canonical summary of document versions for the served copy, or omitted when unpinned. */
  documentVersion?: string;
}

/**
 * The copy for one requested locale. Only the two locales the app ships are served; a request for any
 * other language gets English and `locale: "en"`, rather than an error — a sign-up page that cannot read
 * the terms is worse than one that shows them in the default language (ADR-0042 adds locales here).
 */
export function consentCopyFor(requested: string | undefined, env: NodeJS.ProcessEnv = process.env): ConsentCopy {
  const requestedLocale: CopyLocale = (requested ?? "").trim().toLowerCase().startsWith("ar") ? "ar" : "en";
  if (approval1Enabled(env)) {
    const approval1 = buildApproval1Copy(requestedLocale);
    const purposes: ConsentCopy["purposes"] = [
      {
        key: "terms_privacy",
        required: true,
        text: approval1.checkboxLabel,
        textHash: approval1.textHash,
        links: {
          terms: approval1.documents.terms.href,
          privacy: approval1.documents.privacy.href,
        },
      },
    ];
    if (aiImprovementVisible(env)) {
      const aiLocale: CopyLocale = AI_IMPROVEMENT_COPY[requestedLocale] !== undefined ? requestedLocale : "en";
      const text = AI_IMPROVEMENT_COPY[aiLocale] ?? AI_IMPROVEMENT_TEXT_EN;
      purposes.push({ key: "ai_improvement", required: false, locale: aiLocale, text, textHash: consentTextHash(text) });
    }
    return {
      textVersion: approval1.textVersion,
      locale: approval1.locale,
      purposes,
      approval1,
      documentVersion: approval1DocumentVersionSummary(approval1.documents),
    };
  }

  const locale = requestedLocale;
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
