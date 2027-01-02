import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import type { EmailMessage } from "./index.js";

/**
 * Localized email templates (#1148).
 *
 * All user-visible prose lives in `services/api/data/email-l10n/<lang>.json` for the seven Beta A
 * languages (`en`, `ar`, `tr`, `ur`, `id`, `ms`, `fr`). Callers that do not yet have a stored
 * parent locale default to `"both"`, which renders the bilingual English + Arabic message so
 * existing callers and security invariants remain backwards-compatible.
 */

export const SUPPORTED_EMAIL_LOCALES = ["en", "ar", "tr", "ur", "id", "ms", "fr"] as const;
export type EmailLanguage = (typeof SUPPORTED_EMAIL_LOCALES)[number];
export type Locale = EmailLanguage | "both";

const SUPPORTED_SET = new Set<string>(SUPPORTED_EMAIL_LOCALES);

export function isRtlEmailLanguage(lang: EmailLanguage): boolean {
  return lang === "ar" || lang === "ur";
}

export function normalizeEmailLocale(locale?: string | null): Locale {
  if (!locale) return "both";
  const cleaned = locale.trim().toLowerCase();
  if (cleaned === "both") return "both";
  const base = cleaned.split(/[-_]/)[0] ?? "";
  return SUPPORTED_SET.has(base) ? (base as EmailLanguage) : "both";
}

interface EmailCatalog {
  brandFooter: string;
  passwordResetSubject: string;
  passwordResetTitle: string;
  passwordResetBody1: string;
  passwordResetBody2: string;
  passwordResetCta: string;
  emailVerificationSubject: string;
  emailVerificationTitle: string;
  emailVerificationBody1: string;
  emailVerificationBody2: string;
  emailVerificationCta: string;
  existingOwnerNoticeSubject: string;
  existingOwnerNoticeTitle: string;
  existingOwnerNoticeBody1: string;
  existingOwnerNoticeBody2: string;
  passwordChangedSubject: string;
  passwordChangedTitle: string;
  passwordChangedBody1: string;
  passwordChangedBody2: string;
  passwordChangedBody3: string;
  mfaRecoveredSubject: string;
  mfaRecoveredTitle: string;
  mfaRecoveredBody1: string;
  mfaRecoveredBody2: string;
  mfaRecoveredBody3: string;
  inviteSubjectNamed: string;
  inviteSubjectGeneric: string;
  inviteTitleInviterAndFamily: string;
  inviteTitleInviterOnly: string;
  inviteTitleFamilyOnly: string;
  inviteTitleGeneric: string;
  inviteRoleCoParent: string;
  inviteRoleGuardian: string;
  inviteRoleGeneric: string;
  inviteExpires: string;
  inviteCta: string;
  digestSubject: string;
  digestSubjectPrefix: string;
  digestTitle: string;
  digestPeriodToday: string;
  digestPeriodDaysOne: string;
  digestPeriodDaysTwo: string;
  digestPeriodDaysFew: string;
  digestPeriodDaysMany: string;
  digestPeriodDaysOther: string;
  digestEmpty: string;
  digestCta: string;
  digestNone: string;
  digestListSeparator: string;
  digestMinutesZero: string;
  digestMinutesOne: string;
  digestMinutesTwo: string;
  digestMinutesFew: string;
  digestMinutesMany: string;
  digestMinutesOther: string;
  digestAppMinutesZero: string;
  digestAppMinutesOne: string;
  digestAppMinutesTwo: string;
  digestAppMinutesFew: string;
  digestAppMinutesMany: string;
  digestAppMinutesOther: string;
  digestAppEntry: string;
  digestSiteOne: string;
  digestSiteOther: string;
  digestConcernOne: string;
  digestConcernOther: string;
  digestCallOne: string;
  digestCallOther: string;
  digestSmsOne: string;
  digestSmsOther: string;
  digestChildLine: string;
  digestConfirmSubject: string;
  digestConfirmTitle: string;
  digestConfirmBody1: string;
  digestConfirmBody2: string;
  digestConfirmCta: string;
  securityAddedTitle: string;
  securityAddedBody: string;
  securityReplacedTitle: string;
  securityReplacedBody: string;
  securityCodesTitle: string;
  securityCodesBody: string;
  accountDeletionSubject: string;
  accountDeletionTitle: string;
  accountDeletionBody1: string;
  accountDeletionBody2: string;
  accountDeletionCta: string;
  accountDeletedSubject: string;
  accountDeletedTitle: string;
  accountDeletedFamilyTitle: string;
  accountDeletedFamilyBody: string;
  accountDeletedFamilyAppBody: string;
  familyDeletedTitle: string;
  familyDeletedBody: string;
  familyDeletedNext: string;
  accountDeletedSelfBody: string;
  accountDeletedNotYou: string;
  familyWaitTitle: string;
  familyWaitBody: string;
  familyWaitLastTitle: string;
  familyWaitLastBody: string;
  familyWaitCancelCta: string;
  familyWaitStoppedTitle: string;
  familyWaitStoppedBody: string;
  familyWaitStoppedChangedBody: string;
  familyWaitStoppedFamilyBody: string;
  familyWaitStoppedMemberBody: string;
  familyWaitCancelledTitle: string;
  familyWaitCancelledBody: string;
  familyWaitCancelledOtherBody: string;
  familyWaitCancelledSupportBody: string;
  familyWaitMemberTitle: string;
  familyWaitMemberBody: string;
  familyWaitMemberOwnerOnlyBody: string;
  familyWaitMemberStoppedTitle: string;
  familyWaitMemberStoppedBody: string;
  familyWaitPush: string;
  familyWaitPushOwnerOnly: string;
  familyWaitPushDone: string;
  familyWaitSms: string;
  familyWaitLostBody: string;
  familyWaitLostReminderBody: string;
  familyWaitLostSms: string;
  familyWaitStoppedUsedBody: string;
  sosSubjectNamed: string;
  sosSubjectGeneric: string;
  sosTitleNamed: string;
  sosTitleGeneric: string;
  sosZoneSuffix: string;
  sosBodyPressedNamed: string;
  sosBodyPressedGeneric: string;
  sosBodyReceivedNamed: string;
  sosBodyReceivedGeneric: string;
  sosMapLinkLabel: string;
  sosArrivedLate: string;
  sosPositionTime: string;
  sosPositionTimeUnknown: string;
  sosBodyAction: string;
  sosCta: string;
  sosSmsNamed: string;
  sosSmsGeneric: string;
  sosSmsNamedLocation: string;
  sosSmsGenericLocation: string;
  sosSmsNamedInApp: string;
  sosSmsGenericInApp: string;
  phoneChangedSubject: string;
  phoneChangedTitle: string;
  phoneChangedBody1: string;
  phoneChangedBody2: string;
  childDeletedFallbackChild: string;
  childDeletedFallbackActor: string;
  helpRequestSubjectNamed: string;
  helpRequestSubjectGeneric: string;
  helpRequestBody1: string;
  helpRequestBody2: string;
  helpRequestCta: string;
  childDeletedSubject: string;
  childDeletedTitle: string;
  childDeletedBody: string;
  servicePauseSubject: string;
  servicePauseTitle: string;
  servicePauseBodyPayment: string;
  servicePauseBodyStorePaused: string;
  servicePauseOwnerPayment: string;
  servicePauseOwnerStorePaused: string;
  servicePauseCoParentPayment: string;
  servicePauseCoParentStorePaused: string;
  servicePauseEndingTitle: string;
  servicePauseStopTitle: string;
  servicePauseEndsOn: string;
  servicePauseEnded: string;
  servicePauseBodyEnded: string;
  servicePauseOwnerEnded: string;
  servicePauseCoParentEnded: string;
  servicePauseTrialEndingTitle: string;
  servicePauseTrialEndsOn: string;
  servicePauseTrialEnded: string;
  servicePauseTrialOwner: string;
  servicePauseTrialPaid: string;
  servicePauseTrialCoParent: string;
  servicePauseLeave: string;
  servicePauseLeaveAndroid: string;
  servicePauseLeaveIos: string;
  servicePauseLeaveWindows: string;
  servicePauseOffline: string;
  servicePauseOfflinePin: string;
  servicePauseSos: string;
  /** Between names in a list. */
  listSeparator: string;
  servicePauseSosAll: string;
  servicePauseCtaPayment: string;
  servicePauseCtaStorePaused: string;
  protectionEndedTitle: string;
  protectionEndedBody: string;
  timeZoneEndedBody: string;
  consentWithdrawnTitle: string;
  consentWithdrawnBody: string;
  consentWithdrawnNoNameBody: string;
  consentWithdrawnOwnBody: string;
  timeZoneCheckTitle: string;
  timeZoneCheckOwnerBody: string;
  timeZoneCheckBody: string;
  mfaResetConfirmTitle: string;
  mfaResetConfirmBody: string;
  mfaResetConfirmCta: string;
  mfaResetNotYou: string;
  mfaResetCancelCta: string;
  mfaResetStartedTitle: string;
  mfaResetStartedBody: string;
  mfaResetStartedNext: string;
  mfaResetReminderTitle: string;
  mfaResetReminderBody: string;
  mfaResetDoneTitle: string;
  mfaResetDoneBody: string;
  mfaResetDoneNext: string;
  mfaResetDoneNotYou: string;
  mfaResetOtherStartedTitle: string;
  mfaResetOtherReminderTitle: string;
  mfaResetOtherBody: string;
  mfaResetOtherNotThem: string;
  mfaResetOtherDoneTitle: string;
  mfaResetOtherDoneBody: string;
  mfaResetOtherDoneNotThem: string;
  mfaResetPushTitle: string;
  mfaResetPushOwn: string;
  mfaResetPushOtherStarted: string;
  mfaResetPushOtherReminder: string;
  mfaResetPushOtherDone: string;
  afterRestoreTitle: string;
  afterRestoreBody: string;
  afterRestoreRules: string;
  afterRestoreNotifications: string;
  afterRestoreBirthDates: string;
  afterRestoreDevices: string;
}

function loadCatalog(lang: EmailLanguage): EmailCatalog {
  const path = fileURLToPath(new URL(`../../../data/email-l10n/${lang}.json`, import.meta.url));
  return JSON.parse(readFileSync(path, "utf8")) as EmailCatalog;
}

const CATALOGS: Record<EmailLanguage, EmailCatalog> = {
  en: loadCatalog("en"),
  ar: loadCatalog("ar"),
  tr: loadCatalog("tr"),
  ur: loadCatalog("ur"),
  id: loadCatalog("id"),
  ms: loadCatalog("ms"),
  fr: loadCatalog("fr"),
};

function catalogFor(lang: EmailLanguage): EmailCatalog {
  return CATALOGS[lang];
}

function esc(s: string): string {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}

/**
 * Longest piece of a stored row this file will put in a subject or a body (roadmap 2.7,
 * osra-security#2). The writes are bounded too (`register`, `PATCH /family/children/:id`), but a row
 * created before that bound — or by any future caller that forgets it — must not be able to stretch a
 * subject line. Truncation is by code point, so an Arabic letter or an emoji is never cut in half.
 */
export const MAX_OUTBOUND_TEXT = 80;

function clip(value: string, max = MAX_OUTBOUND_TEXT): string {
  const points = Array.from(value ?? "");
  return points.length > max ? points.slice(0, max).join("") : points.join("");
}

type TextPart = string | { text: string; html: string };
type EmailSection = { title: TextPart; body: TextPart[]; cta?: { label: string; href: string }; stop?: { body: TextPart; label: string; href: string } };

function htmlPart(part: TextPart): string {
  return typeof part === "string" ? esc(part) : part.html;
}

function textPart(part: TextPart): string {
  return typeof part === "string" ? part : part.text;
}

function htmlName(value: string): string {
  return `<bdi>${esc(clip(value))}</bdi>`;
}

function textName(value: string): string {
  return `\u2068${clip(value)}\u2069`;
}

function isolatedNamePart(value: string): { text: string; html: string } {
  return { text: textName(value), html: htmlName(value) };
}

function ltrIsolatedPart(value: string): { text: string; html: string } {
  return { text: `\u2066${value}\u2069`, html: `<bdi>${esc(value)}</bdi>` };
}

function joinParts(parts: { text: string; html: string }[], separator: string): { text: string; html: string } {
  return { text: parts.map((part) => part.text).join(separator), html: parts.map((part) => part.html).join(separator) };
}

function interpolateText(template: string, vars: Record<string, string>): string {
  return template.replace(/\{([a-zA-Z0-9_]+)\}/g, (match, key: string) =>
    Object.prototype.hasOwnProperty.call(vars, key) ? vars[key] : match,
  );
}

function interpolatePart(template: string, vars: Record<string, TextPart>): { text: string; html: string } {
  const chunks = template.split(/(\{[a-zA-Z0-9_]+\})/g);
  let text = "";
  let html = "";
  for (const chunk of chunks) {
    const token = /^\{([a-zA-Z0-9_]+)\}$/.exec(chunk);
    if (token && Object.prototype.hasOwnProperty.call(vars, token[1])) {
      const value = vars[token[1]];
      text += textPart(value);
      html += htmlPart(value);
    } else {
      text += chunk;
      html += esc(chunk);
    }
  }
  return { text, html };
}

/** `interpolatePart` for a sentence of ours with `**one important part**`. */
function strongPart(template: string, vars: Record<string, TextPart>): { text: string; html: string } {
  const parts = template.split("**").map((piece) => interpolatePart(piece, vars));
  return { text: parts.map((p) => p.text).join(""), html: parts.map((p, i) => (i % 2 === 1 ? `<strong>${p.html}</strong>` : p.html)).join("") };
}

function resolveLanguages(locale: Locale): EmailLanguage[] {
  return locale === "both" ? ["en", "ar"] : [locale];
}

function combineSubjects(locale: Locale, forLang: (lang: EmailLanguage) => string): string {
  if (locale === "both") {
    return `${forLang("en")} · ${forLang("ar")}`;
  }
  return forLang(locale);
}

function shell(buildSection: (lang: EmailLanguage) => EmailSection, locale: Locale) {
  const block = (dir: "ltr" | "rtl", t: EmailSection) => `
    <div dir="${dir}" style="font-family:-apple-system,Segoe UI,Roboto,Arial,sans-serif;max-width:560px;margin:0 auto;padding:24px;color:#1f2430">
      <h2 style="margin:0 0 12px;font-size:20px">${htmlPart(t.title)}</h2>
      ${t.body.map((p) => `<p style="margin:0 0 12px;line-height:1.5">${htmlPart(p)}</p>`).join("")}
      ${t.cta ? `<p style="margin:20px 0"><a href="${esc(t.cta.href)}" style="background:#3949ab;color:#fff;text-decoration:none;padding:12px 18px;border-radius:8px;display:inline-block">${esc(t.cta.label)}</a></p><p style="font-size:12px;color:#667;word-break:break-all">${esc(t.cta.href)}</p>` : ""}
      ${t.stop ? `<p style="margin:0 0 12px;line-height:1.5">${htmlPart(t.stop.body)}</p><p style="margin:0"><a href="${esc(t.stop.href)}" style="display:inline-block;padding:10px 0;line-height:1.5">${esc(t.stop.label)}</a></p>` : ""}
    </div>`;
  const text = (t: EmailSection) =>
    [textPart(t.title), "", ...t.body.map(textPart), ...(t.cta ? ["", `${t.cta.label}: ${t.cta.href}`] : []), ...(t.stop ? ["", textPart(t.stop.body), `${t.stop.label}: ${t.stop.href}`] : [])].join("\n");

  const langs = resolveLanguages(locale);
  const rendered = langs.map((lang) => ({
    dir: isRtlEmailLanguage(lang) ? ("rtl" as const) : ("ltr" as const),
    section: buildSection(lang),
  }));
  const footer = locale === "both" ? CATALOGS.ar.brandFooter : CATALOGS[locale].brandFooter;
  return {
    html: `<!doctype html><html><body style="margin:0;background:#f6f7fb;padding:16px 0">${rendered.map((r) => block(r.dir, r.section)).join('<hr style="border:0;border-top:1px solid #e3e6ef;max-width:560px">')}<p style="text-align:center;font-size:11px;color:#99a">${esc(footer)}</p></body></html>`,
    text: rendered.map((r) => text(r.section)).join("\n----\n"),
  };
}

export function passwordResetEmail(to: string, link: string, locale: Locale = "both"): EmailMessage {
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    return {
      title: c.passwordResetTitle,
      body: [c.passwordResetBody1, c.passwordResetBody2],
      cta: { label: c.passwordResetCta, href: link },
    };
  }, locale);
  return {
    to,
    subject: combineSubjects(locale, (lang) => catalogFor(lang).passwordResetSubject),
    html,
    text,
  };
}

export function emailVerificationEmail(to: string, opts: { link: string }, locale: Locale = "both"): EmailMessage {
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    return {
      title: c.emailVerificationTitle,
      body: [c.emailVerificationBody1, c.emailVerificationBody2],
      cta: { label: c.emailVerificationCta, href: opts.link },
    };
  }, locale);
  return {
    to,
    subject: combineSubjects(locale, (lang) => catalogFor(lang).emailVerificationSubject),
    html,
    text,
  };
}

export function existingOwnerNoticeEmail(to: string, locale: Locale = "both"): EmailMessage {
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    return {
      title: c.existingOwnerNoticeTitle,
      body: [c.existingOwnerNoticeBody1, c.existingOwnerNoticeBody2],
    };
  }, locale);
  return {
    to,
    subject: combineSubjects(locale, (lang) => catalogFor(lang).existingOwnerNoticeSubject),
    html,
    text,
  };
}

/**
 * #716: the account password was changed from a signed-in session. Like the recovery notice it carries no
 * link: it tells the parent what happened and, if it was not them, to use "Forgot password" on the sign-in
 * screen, which works from the mailbox alone.
 */
export function passwordChangedEmail(to: string, locale: Locale = "both"): EmailMessage {
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    return {
      title: c.passwordChangedTitle,
      body: [c.passwordChangedBody1, c.passwordChangedBody2, c.passwordChangedBody3],
    };
  }, locale);
  return {
    to,
    subject: combineSubjects(locale, (lang) => catalogFor(lang).passwordChangedSubject),
    html,
    text,
  };
}

/**
 * ADR-0023: a recovery code was used. It states what happened and what the parent must do, and it
 * carries **no link**: the support path (Option B) is not decided, so inviting a click would promise
 * a channel that does not exist. It never carries the code itself either.
 */
export function mfaRecoveredEmail(to: string, locale: Locale = "both"): EmailMessage {
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    return {
      title: c.mfaRecoveredTitle,
      body: [c.mfaRecoveredBody1, c.mfaRecoveredBody2, c.mfaRecoveredBody3],
    };
  }, locale);
  return {
    to,
    subject: combineSubjects(locale, (lang) => catalogFor(lang).mfaRecoveredSubject),
    html,
    text,
  };
}

function optionalName(value: string | null): string | null {
  const trimmed = value?.trim();
  return trimmed ? clip(trimmed) : null;
}

export function inviteEmail(
  to: string,
  opts: { inviterName: string | null; familyName: string | null; role: string; link: string },
  locale: Locale = "both",
): EmailMessage {
  const inviterName = optionalName(opts.inviterName);
  const familyName = optionalName(opts.familyName);
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    let title: TextPart;
    if (inviterName && familyName) {
      title = interpolatePart(c.inviteTitleInviterAndFamily, {
        inviterName: isolatedNamePart(inviterName),
        familyName: isolatedNamePart(familyName),
      });
    } else if (inviterName) {
      title = interpolatePart(c.inviteTitleInviterOnly, {
        inviterName: isolatedNamePart(inviterName),
      });
    } else if (familyName) {
      title = interpolatePart(c.inviteTitleFamilyOnly, {
        familyName: isolatedNamePart(familyName),
      });
    } else {
      title = c.inviteTitleGeneric;
    }

    const roleLine =
      opts.role === "co-parent"
        ? c.inviteRoleCoParent
        : opts.role === "guardian"
          ? c.inviteRoleGuardian
          : c.inviteRoleGeneric;

    return {
      title,
      body: [roleLine, c.inviteExpires],
      cta: { label: c.inviteCta, href: opts.link },
    };
  }, locale);

  const subject =
    locale === "both"
      ? familyName
        ? `${interpolateText(CATALOGS.en.inviteSubjectNamed, { familyName: textName(familyName) })} · ${CATALOGS.ar.inviteSubjectGeneric}`
        : `${CATALOGS.en.inviteSubjectGeneric} · ${CATALOGS.ar.inviteSubjectGeneric}`
      : familyName
        ? interpolateText(catalogFor(locale).inviteSubjectNamed, { familyName: textName(familyName) })
        : catalogFor(locale).inviteSubjectGeneric;

  return {
    to,
    subject,
    html,
    text,
    idempotencyKey: `invite:${opts.link}`,
  };
}

export interface DigestChild {
  displayName: string;
  totalAppMinutes: number;
  topApps: Array<{ name: string; minutes: number }>;
  urlVisits: number;
  topBlockedDomains: Array<{ domain: string; count: number }>;
  socialConcerns: number;
  calls: number;
  sms: number;
}

function selectPlural(
  lang: EmailLanguage,
  value: number,
  forms: { zero?: string; one: string; two?: string; few?: string; many?: string; other: string },
): string {
  if (value === 0 && forms.zero !== undefined) return forms.zero;
  const category = new Intl.PluralRules(lang).select(value);
  switch (category) {
    case "zero":
      return forms.zero ?? forms.other;
    case "one":
      return forms.one;
    case "two":
      return forms.two ?? forms.other;
    case "few":
      return forms.few ?? forms.other;
    case "many":
      return forms.many ?? forms.other;
    default:
      return forms.other;
  }
}

function formatDigestPeriod(lang: EmailLanguage, days: number): string {
  const c = catalogFor(lang);
  if (days === 1) return c.digestPeriodToday;
  const template = selectPlural(lang, days, {
    one: c.digestPeriodDaysOne,
    two: c.digestPeriodDaysTwo,
    few: c.digestPeriodDaysFew,
    many: c.digestPeriodDaysMany,
    other: c.digestPeriodDaysOther,
  });
  return interpolateText(template, { days: String(days) });
}

function formatDigestMinutes(lang: EmailLanguage, minutes: number, isApp: boolean): string {
  const c = catalogFor(lang);
  const template = isApp
    ? selectPlural(lang, minutes, {
        zero: c.digestAppMinutesZero,
        one: c.digestAppMinutesOne,
        two: c.digestAppMinutesTwo,
        few: c.digestAppMinutesFew,
        many: c.digestAppMinutesMany,
        other: c.digestAppMinutesOther,
      })
    : selectPlural(lang, minutes, {
        zero: c.digestMinutesZero,
        one: c.digestMinutesOne,
        two: c.digestMinutesTwo,
        few: c.digestMinutesFew,
        many: c.digestMinutesMany,
        other: c.digestMinutesOther,
      });
  return interpolateText(template, { count: String(minutes) });
}

function formatDigestCount(lang: EmailLanguage, value: number, one: string, other: string): string {
  const template = new Intl.PluralRules(lang).select(value) === "one" ? one : other;
  return interpolateText(template, { count: String(value) });
}

export function digestEmail(
  to: string | string[],
  opts: { familyName: string; days: number; children: DigestChild[]; link: string },
  locale: Locale = "both",
): EmailMessage {
  const familyName = clip(opts.familyName);
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    const rtl = isRtlEmailLanguage(lang);
    const namePart = (raw: string): TextPart => (rtl ? isolatedNamePart(raw) : clip(raw));
    const period = formatDigestPeriod(lang, opts.days);
    const title = interpolatePart(c.digestTitle, {
      familyName: namePart(familyName),
      period,
    });

    const body: TextPart[] = opts.children.length
      ? opts.children.map((child) => {
          const appParts = child.topApps.map((app) =>
            interpolatePart(c.digestAppEntry, {
              app: namePart(app.name),
              minutes: formatDigestMinutes(lang, app.minutes, true),
            }),
          );
          const appsValue: TextPart = appParts.length
            ? {
                text: appParts.map((p) => p.text).join(c.digestListSeparator),
                html: appParts.map((p) => p.html).join(esc(c.digestListSeparator)),
              }
            : c.digestNone;
          return interpolatePart(c.digestChildLine, {
            child: namePart(child.displayName),
            screen: formatDigestMinutes(lang, child.totalAppMinutes, false),
            apps: appsValue,
            sites: formatDigestCount(lang, child.urlVisits, c.digestSiteOne, c.digestSiteOther),
            blocked: String(child.topBlockedDomains.length),
            concerns: formatDigestCount(lang, child.socialConcerns, c.digestConcernOne, c.digestConcernOther),
            calls: formatDigestCount(lang, child.calls, c.digestCallOne, c.digestCallOther),
            sms: formatDigestCount(lang, child.sms, c.digestSmsOne, c.digestSmsOther),
          });
        })
      : [c.digestEmpty];

    return {
      title,
      body,
      cta: { label: c.digestCta, href: opts.link },
    };
  }, locale);

  const subject =
    locale === "both"
      ? `${CATALOGS.en.digestSubjectPrefix} · ${CATALOGS.ar.digestSubjectPrefix} — ${textName(familyName)}`
      : interpolateText(catalogFor(locale).digestSubject, { familyName: textName(familyName) });

  return { to, subject, html, text };
}

/**
 * Roadmap 2.7 (osra-security#2): the address was added to a family's digest by a parent and must prove
 * it wants it. It states what will happen and carries the single-use 24-hour link.
 *
 * It carries **no user-written text** — not the family name, not a child's, nothing a parent typed — and
 * nothing about the family's children. The message goes to an address that has agreed to nothing: it must
 * not be usable to put a chosen string in a stranger's inbox (review of #354, item 2).
 */
export function digestConfirmEmail(to: string, opts: { link: string }, locale: Locale = "both"): EmailMessage {
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    return {
      title: c.digestConfirmTitle,
      body: [c.digestConfirmBody1, c.digestConfirmBody2],
      cta: { label: c.digestConfirmCta, href: opts.link },
    };
  }, locale);
  return {
    to,
    subject: combineSubjects(locale, (lang) => catalogFor(lang).digestConfirmSubject),
    html,
    text,
  };
}

/**
 * #442 PR 3 (Play account deletion, the web link): someone asked, on the public page, to delete the
 * account that uses this address. The link opens a page that asks for the password (and the
 * authenticator code when MFA is on) before anything is deleted, so the mail alone deletes nothing.
 *
 * Like `digestConfirmEmail`, it carries **no user-written text**: the request came from a page anyone
 * can reach, so the message must not be a way to put a chosen string in an account holder's inbox.
 */
export function accountDeletionEmail(to: string, opts: { link: string }, locale: Locale = "both"): EmailMessage {
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    return {
      title: c.accountDeletionTitle,
      body: [c.accountDeletionBody1, c.accountDeletionBody2],
      cta: { label: c.accountDeletionCta, href: opts.link },
    };
  }, locale);
  return {
    to,
    subject: combineSubjects(locale, (lang) => catalogFor(lang).accountDeletionSubject),
    html,
    text,
  };
}

/**
 * #2379: the account was deleted from the web page, or the family also in the app (#2401). It goes to the address the account had, says what was
 * deleted and when, and where to write if it was somebody else. No name and no phone number in it.
 */
export function accountDeletedEmail(
  to: string,
  opts: { family: boolean; from?: "app" | "web"; deletedAt: Date; timeZone?: string | null; supportEmail: string },
  locale: Locale = "both",
): EmailMessage {
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    const when = timeWithZone(lang, opts.deletedAt, opts.timeZone);
    const familyBody = opts.from === "app" ? c.accountDeletedFamilyAppBody : c.accountDeletedFamilyBody;
    return {
      title: opts.family ? c.accountDeletedFamilyTitle : c.accountDeletedTitle,
      body: [
        interpolatePart(opts.family ? familyBody : c.accountDeletedSelfBody, { when }),
        interpolatePart(c.accountDeletedNotYou, { support: ltrIsolatedPart(opts.supportEmail) }),
      ],
    };
  }, locale);
  return { to, subject: combineSubjects(locale, (lang) =>
    opts.family ? catalogFor(lang).accountDeletedFamilyTitle : catalogFor(lang).accountDeletedSubject), html, text };
}

/** #2401: to every other parent of a family its owner deleted. No name and no address in it, and no link: nothing is left to open. */
export function familyDeletedEmail(
  to: string,
  opts: { deletedAt: Date; timeZone?: string | null },
  locale: Locale = "both",
): EmailMessage {
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    const when = timeWithZone(lang, opts.deletedAt, opts.timeZone);
    return { title: c.familyDeletedTitle, body: [interpolatePart(c.familyDeletedBody, { when }), c.familyDeletedNext] };
  }, locale);
  return { to, subject: combineSubjects(locale, (lang) => catalogFor(lang).familyDeletedTitle), html, text };
}

/**
 * #2400: the wait goes on ("waiting"), it is the last day ("last"), the server ended it ("ended…", see
 * FamilyWaitEnd), the owner cancelled it or the cancel link was used ("cancelled"), or another parent cancelled it in the
 * app ("cancelled_by_other"), or support did it.
 */
export type FamilyWaitStage = "waiting" | "last" | "ended" | "ended_changed" | "ended_family" | "ended_used" | "cancelled" | "cancelled_by_other" | "cancelled_by_support";

/**
 * #2400: the family will be deleted at `deleteAt`, or not any more. `cancelLink` is only for the owner. The other
 * parents (`cancelLink` null) cancel in the app, or write to support when `ownerOnly`.
 * `lost`: the owner asked without the authenticator of the account, and every email says so.
 */
export function familyWaitEmail(
  to: string,
  opts: { stage: FamilyWaitStage; deleteAt: Date; timeZone?: string | null; cancelLink: string | null; ownerOnly?: boolean; supportEmail: string; lost?: "first" | "reminder" },
  locale: Locale = "both",
): EmailMessage {
  const over = opts.stage !== "waiting" && opts.stage !== "last";
  const words = (lang: EmailLanguage): [title: string, body: string] => {
    const c = catalogFor(lang);
    if (opts.cancelLink === null && opts.stage.startsWith("ended")) return [c.familyWaitStoppedTitle, c.familyWaitStoppedMemberBody];
    if (opts.cancelLink === null) return over ? [c.familyWaitMemberStoppedTitle, c.familyWaitMemberStoppedBody] : [c.familyWaitMemberTitle, opts.ownerOnly ? c.familyWaitMemberOwnerOnlyBody : c.familyWaitMemberBody];
    const lost = opts.lost && (opts.lost === "first" ? c.familyWaitLostBody : c.familyWaitLostReminderBody);
    return ({
      waiting: [c.familyWaitTitle, lost ?? c.familyWaitBody],
      last: [c.familyWaitLastTitle, lost ?? c.familyWaitLastBody],
      ended: [c.familyWaitStoppedTitle, c.familyWaitStoppedBody],
      ended_changed: [c.familyWaitStoppedTitle, c.familyWaitStoppedChangedBody],
      ended_family: [c.familyWaitStoppedTitle, c.familyWaitStoppedFamilyBody],
      ended_used: [c.familyWaitStoppedTitle, c.familyWaitStoppedUsedBody],
      cancelled: [c.familyWaitCancelledTitle, c.familyWaitCancelledBody],
      cancelled_by_other: [c.familyWaitCancelledTitle, c.familyWaitCancelledOtherBody],
      cancelled_by_support: [c.familyWaitCancelledTitle, c.familyWaitCancelledSupportBody],
    } satisfies Record<FamilyWaitStage, [string, string]>)[opts.stage];
  };
  const titleFor = (lang: EmailLanguage) => interpolateText(words(lang)[0], { date: dateInZone(lang, opts.deleteAt, opts.timeZone) });
  const { html, text } = shell((lang) => ({
    title: titleFor(lang),
    body: [strongPart(words(lang)[1], { when: timeWithZone(lang, opts.deleteAt, opts.timeZone), support: ltrIsolatedPart(opts.supportEmail) })],
    ...(over || opts.cancelLink === null ? {} : { cta: { label: catalogFor(lang).familyWaitCancelCta, href: opts.cancelLink } }),
  }), locale);
  return { to, subject: combineSubjects(locale, titleFor), html, text };
}

export const FAMILY_WAIT_PUSHES = ["soon", "soon_owner_only", "done"] as const;
export type FamilyWaitPushAbout = (typeof FAMILY_WAIT_PUSHES)[number];

/** Fixed text for a push or a text message. */
export function familyWaitShortText(about: FamilyWaitPushAbout | "sms" | "sms_lost", locale: Locale = "both"): string {
  return resolveLanguages(locale).map((lang) => {
    const c = catalogFor(lang);
    return { soon: c.familyWaitPush, soon_owner_only: c.familyWaitPushOwnerOnly, done: c.familyWaitPushDone, sms: c.familyWaitSms, sms_lost: c.familyWaitLostSms }[about];
  }).join("\n");
}

/** ADR-0031 / #2397: the link that continues a reset of two-step verification, and the one that cancels it. */
export function mfaResetConfirmEmail(
  to: string,
  opts: { link: string; cancelLink: string },
  locale: Locale = "both",
): EmailMessage {
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    return {
      title: c.mfaResetConfirmTitle,
      body: [c.mfaResetConfirmBody],
      cta: { label: c.mfaResetConfirmCta, href: opts.link },
      stop: { body: c.mfaResetNotYou, label: c.mfaResetCancelCta, href: opts.cancelLink },
    };
  }, locale);
  return { to, subject: combineSubjects(locale, (lang) => catalogFor(lang).mfaResetConfirmTitle), html, text };
}

export type SecurityChange = "authenticator_added" | "authenticator_replaced" | "recovery_codes";

/** #894: the second step of the account changed. No code, phone or place in it, and no link. */
export function securityChangeEmail(
  to: string,
  opts: { what: SecurityChange; at: Date; timeZone?: string | null },
  locale: Locale = "both",
): EmailMessage {
  const words = (lang: EmailLanguage): [title: string, body: string] => {
    const c = catalogFor(lang);
    if (opts.what === "recovery_codes") return [c.securityCodesTitle, c.securityCodesBody];
    return opts.what === "authenticator_added" ? [c.securityAddedTitle, c.securityAddedBody] : [c.securityReplacedTitle, c.securityReplacedBody];
  };
  const { html, text } = shell((lang) => {
    const [title, body] = words(lang);
    // The same way out as after a reset: a new password first, then the authenticator.
    return { title, body: [interpolatePart(body, { when: timeWithZone(lang, opts.at, opts.timeZone) }), catalogFor(lang).mfaResetDoneNotYou] };
  }, locale);
  return { to, subject: combineSubjects(locale, (lang) => words(lang)[0]), html, text };
}

export type MfaResetStage = "started" | "reminder" | "done";

/** "own": the one push to the phones of the parent it is about. Else the stage, for the other parents. */
export const MFA_RESET_PUSHES = ["own", "started", "reminder", "done"] as const satisfies readonly ("own" | MfaResetStage)[];
export type MfaResetPushAbout = (typeof MFA_RESET_PUSHES)[number];

/** The push that belongs to these emails: fixed text, nothing filled in. It is here because the words are in the same catalogs. */
export function mfaResetPushText(about: MfaResetPushAbout, locale: Locale = "both"): { title: string; body: string } {
  const bodyFor = (lang: EmailLanguage) => {
    const c = catalogFor(lang);
    return { own: c.mfaResetPushOwn, started: c.mfaResetPushOtherStarted, reminder: c.mfaResetPushOtherReminder, done: c.mfaResetPushOtherDone }[about];
  };
  return {
    title: combineSubjects(locale, (lang) => catalogFor(lang).mfaResetPushTitle),
    body: locale === "both" ? `${bodyFor("en")}\n${bodyFor("ar")}` : bodyFor(locale),
  };
}

/**
 * ADR-0031 decision 4: the wait has started, it ends within a day, the reset is done. `about` is null for the
 * parent it is about, and that parent's name for the other parents. No name in a subject, no email address anywhere.
 */
export function mfaResetNoticeEmail(
  to: string,
  opts: { stage: MfaResetStage; about: string | null; at: Date; timeZone?: string | null; daysToFinish: number; cancelLink: string },
  locale: Locale = "both",
): EmailMessage {
  const titleFor = (lang: EmailLanguage) => {
    const c = catalogFor(lang);
    if (opts.about === null) return { started: c.mfaResetStartedTitle, reminder: c.mfaResetReminderTitle, done: c.mfaResetDoneTitle }[opts.stage];
    return { started: c.mfaResetOtherStartedTitle, reminder: c.mfaResetOtherReminderTitle, done: c.mfaResetOtherDoneTitle }[opts.stage];
  };
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    const when = timeWithZone(lang, opts.at, opts.timeZone);
    const done = opts.stage === "done";
    const lines = opts.about === null
      ? {
          started: [c.mfaResetStartedBody, c.mfaResetStartedNext, c.mfaResetNotYou],
          reminder: [c.mfaResetReminderBody, c.mfaResetNotYou],
          done: [c.mfaResetDoneBody, c.mfaResetDoneNext, c.mfaResetDoneNotYou],
        }[opts.stage]
      : done ? [c.mfaResetOtherDoneBody, c.mfaResetOtherDoneNotThem] : [c.mfaResetOtherBody, c.mfaResetOtherNotThem];
    const who = isolatedNamePart(opts.about ?? "");
    return {
      title: titleFor(lang),
      body: lines.map((line) => interpolatePart(line, { when, who, days: String(opts.daysToFinish) })),
      ...(done ? {} : { cta: { label: c.mfaResetCancelCta, href: opts.cancelLink } }),
    };
  }, locale);
  return { to, subject: combineSubjects(locale, titleFor), html, text };
}

/** Only the day, in the family's time zone. For a subject. */
function dateInZone(lang: EmailLanguage, at: Date, timeZone: string | null | undefined): string {
  return new Intl.DateTimeFormat(lang === "en" ? "en-GB" : `${lang}-u-nu-latn`, {
    day: "numeric", month: "long", year: "numeric", timeZone: resolveValidTimeZone(timeZone),
  }).format(at);
}

/** A moment in the family's time zone, with the zone's name: the page and the mail of a web deletion say it alike. */
export function timeWithZone(lang: EmailLanguage, at: Date, timeZone: string | null | undefined): string {
  const zone = resolveValidTimeZone(timeZone);
  return `${formatSosTimestamp(lang, at, zone)}${interpolateText(catalogFor(lang).sosZoneSuffix, { timeZone: zone })}`;
}

function resolveValidTimeZone(tz: string | null | undefined): string {
  const trimmed = tz?.trim();
  if (!trimmed) return "UTC";
  try {
    new Intl.DateTimeFormat("en-GB", { timeZone: trimmed });
    return trimmed;
  } catch {
    return "UTC";
  }
}

function formatSosTimestamp(lang: EmailLanguage, triggeredAt: Date, timeZone: string): string {
  if (lang === "en") {
    return new Intl.DateTimeFormat("en-GB", {
      dateStyle: "medium",
      timeStyle: "short",
      timeZone,
    }).format(triggeredAt);
  }
  if (lang === "ar") {
    return new Intl.DateTimeFormat("ar-u-nu-latn", {
      day: "numeric",
      month: "long",
      year: "numeric",
      hour: "2-digit",
      minute: "2-digit",
      hourCycle: "h23",
      timeZone,
    }).format(triggeredAt);
  }
  return new Intl.DateTimeFormat(`${lang}-u-nu-latn`, {
    dateStyle: "medium",
    timeStyle: "short",
    timeZone,
  }).format(triggeredAt);
}

/**
 * #1305 Item 10: urgent SOS email sent to eligible family parents.
 * Callers must pass `location: null` for any guardian who does not hold `location` permission
 * (ADR-0014 amendment, decision 3) and whenever the SOS carried no valid fix.
 */
export function sosAlertEmail(
  to: string,
  opts: {
    childName: string;
    /** When the child pressed, or the arrival when that is not known. */
    triggeredAtIso: string;
    /** `triggeredAtIso` is only the arrival: the text says "received" and never "pressed" (#2027). */
    pressTimeUnknown?: boolean;
    /** It reached OSRA well after the press, for example because the phone was offline. */
    arrivedLate?: boolean;
    timeZone?: string | null;
    /** `takenAt` is when the phone was there: a map link looks current even when the position is old (#2027). */
    location?: { lat: number; lng: number; takenAt?: Date | null } | null;
    link: string;
  },
  locale: Locale = "both",
): EmailMessage {
  const name = optionalName(opts.childName);
  const timeZone = resolveValidTimeZone(opts.timeZone);
  const showZone = timeZone !== "UTC";
  const parsedAt = new Date(opts.triggeredAtIso);
  const triggeredAt = Number.isNaN(parsedAt.getTime()) ? new Date() : parsedAt;

  const coords = opts.location ? `${opts.location.lat.toFixed(5)}, ${opts.location.lng.toFixed(5)}` : null;
  const mapUrl = opts.location
    ? `https://maps.google.com/?q=${opts.location.lat.toFixed(5)},${opts.location.lng.toFixed(5)}`
    : null;

  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    const rtl = isRtlEmailLanguage(lang);
    const title: TextPart = name
      ? interpolatePart(c.sosTitleNamed, { childName: isolatedNamePart(name) })
      : c.sosTitleGeneric;
    const formattedWhen = formatSosTimestamp(lang, triggeredAt, timeZone);
    const zoneSuffix = showZone ? interpolateText(c.sosZoneSuffix, { timeZone }) : "";
    const when = `${formattedWhen}${zoneSuffix}`;

    const [named, generic] = opts.pressTimeUnknown
      ? [c.sosBodyReceivedNamed, c.sosBodyReceivedGeneric]
      : [c.sosBodyPressedNamed, c.sosBodyPressedGeneric];
    const pressedLine: TextPart = name
      ? interpolatePart(named, { childName: isolatedNamePart(name), when })
      : interpolateText(generic, { when });

    const body: TextPart[] = [
      pressedLine,
      ...(opts.arrivedLate ? [c.sosArrivedLate] : []),
      ...(mapUrl && coords
        ? [
            {
              text: `${c.sosMapLinkLabel}: ${mapUrl} (${rtl ? `\u2066${coords}\u2069` : coords})`,
              html: `<a href="${esc(mapUrl)}" style="color:#096a62;text-decoration:underline">${esc(c.sosMapLinkLabel)}</a> (${rtl ? `<bdi>${esc(coords)}</bdi>` : esc(coords)})`,
            },
            opts.location?.takenAt
              ? interpolateText(c.sosPositionTime, {
                  when: `${formatSosTimestamp(lang, opts.location.takenAt, timeZone)}${interpolateText(c.sosZoneSuffix, { timeZone })}`,
                })
              : c.sosPositionTimeUnknown,
          ]
        : []),
      c.sosBodyAction,
    ];

    return {
      title,
      body,
      cta: { label: c.sosCta, href: opts.link },
    };
  }, locale);

  const subject = combineSubjects(locale, (lang) => {
    const c = catalogFor(lang);
    return name ? interpolateText(c.sosSubjectNamed, { childName: textName(name) }) : c.sosSubjectGeneric;
  });

  return { to, subject, html, text };
}

/** 14:05 in the family's time zone, with the date when it was not today and "UTC" when the zone is unknown. */
function formatSosPositionTime(lang: EmailLanguage, takenAt: Date, timeZone: string, now: Date): string {
  const day = new Intl.DateTimeFormat("en-CA", { dateStyle: "short", timeZone });
  const text = new Intl.DateTimeFormat(lang === "en" ? "en-GB" : `${lang}-u-nu-latn`, {
    ...(day.format(takenAt) === day.format(now) ? {} : { day: "numeric", month: "short" }),
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
    timeZone,
  }).format(takenAt);
  const arabicZone = () => interpolateText(catalogFor(lang).sosZoneSuffix, { timeZone });
  const zone = timeZone !== "UTC" ? "" : lang === "ar" ? arabicZone() : " UTC";
  // A narrow no-break space would push a French text out of the basic SMS alphabet and double its price.
  return `${text.replace(/[\u00a0\u202f]/g, " ")}${zone}`;
}

/** Where the text says the child is: a dated map link, a hint that the app shows the place, or nothing. */
export type SosSmsPlace = { mapUrl: string; takenAt: Date; timeZone?: string | null; now: Date } | "in_app" | null;

/**
 * #2027: the SOS text message. The words live with the SOS email's in `data/email-l10n/<lang>.json`, so a
 * text is translated and reviewed with them. `"both"` is the English line, then the Arabic one, for a parent
 * whose language the server does not know. A single language costs less: the provider bills per 160 Latin or
 * 70 non-Latin characters.
 */
export function sosSmsText(opts: { childName: string | null; place: SosSmsPlace }, locale: Locale = "both"): string {
  const { childName, place } = opts;
  const line = (lang: EmailLanguage): string => {
    const c = catalogFor(lang);
    const name = childName ? (isRtlEmailLanguage(lang) ? `\u2068${childName}\u2069` : childName) : "";
    if (place === null) return interpolateText(childName ? c.sosSmsNamed : c.sosSmsGeneric, { childName: name });
    if (place === "in_app") {
      return interpolateText(childName ? c.sosSmsNamedInApp : c.sosSmsGenericInApp, { childName: name });
    }
    return interpolateText(childName ? c.sosSmsNamedLocation : c.sosSmsGenericLocation, {
      childName: name,
      mapUrl: place.mapUrl,
      time: formatSosPositionTime(lang, place.takenAt, resolveValidTimeZone(place.timeZone), place.now),
    });
  };
  return locale === "both" ? `${line("en")}\n${line("ar")}` : line(locale);
}

/**
 * ADR-0052 (#1305 item 13): security notice sent to the account email whenever a parent replaces
 * an already-verified phone number. Carries ONLY the masked new number (last 2-3 digits), never the
 * full phone number.
 */
export function phoneChangedEmail(
  to: string,
  opts: { maskedNewPhone: string },
  locale: Locale = "both",
): EmailMessage {
  const masked = opts.maskedNewPhone;
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    const maskedPart: TextPart = isRtlEmailLanguage(lang) ? ltrIsolatedPart(masked) : masked;
    return {
      title: c.phoneChangedTitle,
      body: [interpolatePart(c.phoneChangedBody1, { maskedPhone: maskedPart }), c.phoneChangedBody2],
    };
  }, locale);
  return {
    to,
    subject: combineSubjects(locale, (lang) => catalogFor(lang).phoneChangedSubject),
    html,
    text,
  };
}

/**
 * #1129: co-parent notice sent when the owner permanently removes a child from the family.
 * Carries NO child data beyond `{child}` name and `{who}` actor name.
 * Subject deliberately omits FSI/PDI isolates (Arabic Bureau 7168426678); body keeps isolates.
 */
export function protectionEndedEmail(
  to: string,
  opts: { childName: string; actorName: string },
  locale: Locale = "both",
): EmailMessage {
  const childName = optionalName(opts.childName);
  const actorName = optionalName(opts.actorName);
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    return {
      title: c.protectionEndedTitle,
      body: [
        interpolatePart(c.protectionEndedBody, {
          child: isolatedNamePart(childName ?? c.childDeletedFallbackChild),
          who: isolatedNamePart(actorName ?? c.childDeletedFallbackActor),
        }),
      ],
    };
  }, locale);
  return { to, subject: combineSubjects(locale, (lang) => catalogFor(lang).protectionEndedTitle), html, text };
}

/** A parent withdrew consent for a child. `by` is "you" in the email to that parent, else their name, if there is one. */
export function consentWithdrawnEmail(
  to: string,
  opts: { childName: string; by: "you" | { name: string | null } },
  locale: Locale = "both",
): EmailMessage {
  const childName = optionalName(opts.childName);
  const who = opts.by === "you" ? null : optionalName(opts.by.name);
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    const child = isolatedNamePart(childName ?? c.childDeletedFallbackChild);
    const body = opts.by === "you"
      ? interpolatePart(c.consentWithdrawnOwnBody, { child })
      : who
        ? interpolatePart(c.consentWithdrawnBody, { child, who: isolatedNamePart(who) })
        : interpolatePart(c.consentWithdrawnNoNameBody, { child });
    return { title: interpolatePart(c.consentWithdrawnTitle, { child }), body: [body] };
  }, locale);
  const subject = combineSubjects(locale, (lang) => {
    const c = catalogFor(lang);
    return interpolateText(c.consentWithdrawnTitle, { child: childName ?? c.childDeletedFallbackChild });
  });
  return { to, subject, html, text };
}

/** The same notice when the family's time zone ends OSRA for a child. It doesn't name the zone. */
export function timeZoneProtectionEndedEmail(
  to: string,
  opts: { childName: string },
  locale: Locale = "both",
): EmailMessage {
  const childName = optionalName(opts.childName);
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    return {
      title: c.protectionEndedTitle,
      body: [interpolatePart(c.timeZoneEndedBody, { child: isolatedNamePart(childName ?? c.childDeletedFallbackChild) })],
    };
  }, locale);
  return { to, subject: combineSubjects(locale, (lang) => catalogFor(lang).protectionEndedTitle), html, text };
}

/** Once after a restore from a backup: what may be missing and what to look at. It names no reason and no child. */
export function afterRestoreEmail(
  to: string,
  opts: { from: Date; to: Date; timeZone?: string | null; notifications: boolean; datesOfBirth: boolean },
  locale: Locale = "both",
): EmailMessage {
  const timeZone = resolveValidTimeZone(opts.timeZone);
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    const zone = interpolateText(c.sosZoneSuffix, { timeZone });
    // The Arabic sentence says "day" before each time, so the name of the day has to follow.
    const day = (at: Date) => (lang === "ar" ? `${new Intl.DateTimeFormat("ar", { weekday: "long", timeZone }).format(at)} ` : "");
    const when = (at: Date) => `${day(at)}${formatSosTimestamp(lang, at, timeZone)}${zone}`;
    return {
      title: c.afterRestoreTitle,
      body: [
        interpolateText(c.afterRestoreBody, { from: when(opts.from), to: when(opts.to) }),
        c.afterRestoreRules,
        ...(opts.notifications ? [c.afterRestoreNotifications] : []),
        ...(opts.datesOfBirth ? [c.afterRestoreBirthDates] : []),
        c.afterRestoreDevices,
      ],
    };
  }, locale);
  return { to, subject: combineSubjects(locale, (lang) => catalogFor(lang).afterRestoreTitle), html, text };
}

/** The server filled the zone and nobody has confirmed it. Only the owner's email has `zone`, and asks. */
export function timeZoneCheckEmail(
  to: string,
  opts: { childName: string; zone?: string },
  locale: Locale = "both",
): EmailMessage {
  const childName = optionalName(opts.childName);
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    const child = isolatedNamePart(childName ?? c.childDeletedFallbackChild);
    return {
      title: c.timeZoneCheckTitle,
      body: [opts.zone === undefined
        ? interpolatePart(c.timeZoneCheckBody, { child })
        : interpolatePart(c.timeZoneCheckOwnerBody, { child, zone: isolatedNamePart(opts.zone) })],
    };
  }, locale);
  return { to, subject: combineSubjects(locale, (lang) => catalogFor(lang).timeZoneCheckTitle), html, text };
}

export function childDeletedEmail(
  to: string,
  opts: { childName: string; actorName: string },
  locale: Locale = "both",
): EmailMessage {
  const trimmedChild = optionalName(opts.childName);
  const trimmedActor = optionalName(opts.actorName);
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    const child = trimmedChild ?? c.childDeletedFallbackChild;
    const who = trimmedActor ?? c.childDeletedFallbackActor;
    return {
      title: interpolatePart(c.childDeletedTitle, { child: isolatedNamePart(child) }),
      body: [
        interpolatePart(c.childDeletedBody, {
          child: isolatedNamePart(child),
          who: isolatedNamePart(who),
        }),
      ],
    };
  }, locale);

  const subject = combineSubjects(locale, (lang) => {
    const c = catalogFor(lang);
    const child = trimmedChild ?? c.childDeletedFallbackChild;
    return interpolateText(c.childDeletedSubject, { child });
  });
  return { to, subject, html, text };
}

/** Where each store lets its customer change the payment or the subscription. */
const STORE_SUBSCRIPTIONS = {
  google_play: { name: "Google Play", href: "https://play.google.com/store/account/subscriptions" },
  app_store: { name: "App Store", href: "https://apps.apple.com/account/subscriptions" },
} as const;

/**
 * #2024: protection pauses at a known time because a payment failed or the plan ends. Every parent gets the facts, and
 * only the owner, who pays, gets the way to the store. A plan that ends has no such page: it is bought in the app, and
 * a parent who leaves gets the steps to remove OSRA Kids without paying.
 */
export function pauseWarningEmail(
  to: string,
  opts: {
    pausesAt: Date;
    timeZone: string;
    store: keyof typeof STORE_SUBSCRIPTIONS;
    /** `store_paused`: the parent paused the subscription in the store, so no payment failed. */
    reason: "payment" | "store_paused" | "ended";
    /** The warning that the 48 hours count from. `false`: an earlier one, for a plan that will not renew. */
    reminder: boolean;
    /** Only for `ended`: the free trial ends (#2484), not a plan somebody paid for. */
    trial?: boolean;
    /** Only for `ended`: when it ends, or null when it is over already. */
    endsAt: Date | null;
    platforms: string[];
    owner: boolean;
    /** `opensWithPin`: its lock takes the parent PIN without internet. */
    offline: { name: string; since: Date; opensWithPin: boolean }[];
    withSos: string[];
  },
  locale: Locale = "both",
): EmailMessage {
  const store = STORE_SUBSCRIPTIONS[opts.store];
  const endedTitle = (c: ReturnType<typeof catalogFor>) => (opts.reminder ? c.servicePauseStopTitle : opts.trial ? c.servicePauseTrialEndingTitle : c.servicePauseEndingTitle);
  const devices = (c: ReturnType<typeof catalogFor>, at: (time: Date) => string) => [
    ...opts.offline.map(({ name, since, opensWithPin }) =>
      interpolatePart(opensWithPin ? c.servicePauseOfflinePin : c.servicePauseOffline, { device: isolatedNamePart(name), when: at(since) })),
    ...(opts.withSos.length > 1
      ? [interpolatePart(c.servicePauseSosAll, { devices: joinParts(opts.withSos.map(isolatedNamePart), c.listSeparator) })]
      : opts.withSos.map((name) => interpolatePart(c.servicePauseSos, { device: isolatedNamePart(name) }))),
  ];
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    const zone = interpolateText(c.sosZoneSuffix, { timeZone: opts.timeZone });
    const at = (time: Date) => `${formatSosTimestamp(lang, time, opts.timeZone)}${zone}`;
    const storeName: TextPart = isRtlEmailLanguage(lang) ? ltrIsolatedPart(store.name) : store.name;
    if (opts.reason === "ended") {
      const steps = { android: c.servicePauseLeaveAndroid, ios: c.servicePauseLeaveIos, windows: c.servicePauseLeaveWindows };
      const known = Object.entries(steps).filter(([platform]) => opts.platforms.includes(platform)).map(([, step]) => step);
      return {
        title: endedTitle(c),
        body: [
          `${opts.endsAt ? interpolateText(opts.trial ? c.servicePauseTrialEndsOn : c.servicePauseEndsOn, { end: at(opts.endsAt) }) : opts.trial ? c.servicePauseTrialEnded : c.servicePauseEnded} ${interpolateText(c.servicePauseBodyEnded, { when: at(opts.pausesAt) })}`,
          opts.trial
            ? opts.owner ? c.servicePauseTrialOwner : c.servicePauseTrialCoParent
            : opts.owner ? c.servicePauseOwnerEnded : c.servicePauseCoParentEnded,
          // The store's message may never have come. Home asks the store by itself, but only on that phone.
          ...(opts.trial && opts.owner ? [c.servicePauseTrialPaid] : []),
          ...devices(c, at),
          ...(known.length > 0 ? [c.servicePauseLeave, ...known] : []),
        ],
      };
    }
    const pausedInStore = opts.reason === "store_paused";
    const action = opts.owner
      ? interpolatePart(pausedInStore ? c.servicePauseOwnerStorePaused : c.servicePauseOwnerPayment, { store: storeName })
      : pausedInStore ? c.servicePauseCoParentStorePaused : c.servicePauseCoParentPayment;
    return {
      title: c.servicePauseTitle,
      body: [
        pausedInStore
          ? interpolatePart(c.servicePauseBodyStorePaused, { store: storeName, when: at(opts.pausesAt) })
          : interpolateText(c.servicePauseBodyPayment, { when: at(opts.pausesAt) }),
        action,
        ...devices(c, at),
      ],
      ...(opts.owner ? { cta: { label: pausedInStore ? c.servicePauseCtaStorePaused : c.servicePauseCtaPayment, href: store.href } } : {}),
    };
  }, locale);
  return { to, subject: combineSubjects(locale, (lang) => (opts.reason === "ended" ? endedTitle(catalogFor(lang)) : catalogFor(lang).servicePauseSubject)), html, text };
}

/**
 * #2031: a child used "Ask for help". It says that there is a message and never what it says: a mailbox may be
 * shared, and the child was told that only the named parents read it.
 */
export function helpRequestEmail(
  to: string,
  opts: { childName: string; link: string },
  locale: Locale = "both",
): EmailMessage {
  const name = optionalName(opts.childName);
  const { html, text } = shell((lang) => {
    const c = catalogFor(lang);
    return {
      title: name
        ? interpolatePart(c.helpRequestSubjectNamed, { childName: isolatedNamePart(name) })
        : c.helpRequestSubjectGeneric,
      body: [c.helpRequestBody1, c.helpRequestBody2],
      cta: { label: c.helpRequestCta, href: opts.link },
    };
  }, locale);
  const subject = combineSubjects(locale, (lang) => {
    const c = catalogFor(lang);
    return name ? interpolateText(c.helpRequestSubjectNamed, { childName: textName(name) }) : c.helpRequestSubjectGeneric;
  });
  return { to, subject, html, text };
}
