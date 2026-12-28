import type { FastifyBaseLogger, FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import { prisma } from "../db.js";
import { waitAfterReset } from "../lib/resetWait.js";
import {
  ReauthSchema,
  checkReauth,
  consentHeldElsewhere,
  eraseParentAccount,
} from "../lib/accountDeletion.js";
import {
  DELETION_TOKEN_PATTERN,
  consumeDeletionLink,
  dropDeletionLink,
  findLiveDeletionLink,
  issueDeletionLink,
  type LiveDeletionLink,
} from "../lib/accountDeletionLink.js";
import {
  checkDeletionCode,
  checkDeletionRecoveryCode,
  needsDeletionCode,
  openDeletionCodePhone,
  passwordMatches,
  sendDeletionCode,
} from "../lib/accountDeletionCode.js";
import { appPublicUrl, getEmailSender } from "../lib/email/index.js";
import { CODE_PATTERN, digitsSchema } from "../lib/digits.js";
import { accountDeletedEmail, accountDeletionEmail, timeWithZone } from "../lib/email/templates.js";
import {
  FAMILY_WAIT_CANCEL_PURPOSE, cancelFamilyWait, checkFamilyWait, checkLostWait, isKept, nextFamilyWait, openFamilyWait, startFamilyWait, type FamilyWaitEnd, type SignFamilyWait,
} from "../lib/familyDeletionWait.js";
import { BUTTON, DANGER, INPUT, PRIMARY, err, esc, h, p, page, sendPage } from "../lib/htmlPage.js";
import { safeMaskedPhone } from "../lib/phoneMfa.js";
import { SUPPORT_EMAIL, eraseFamilyAndTell } from "../lib/familyDeletedMail.js";
import { AUTH_RATE_LIMIT } from "../lib/rateLimits.js";

/**
 * #442 PR 3: account deletion from a web link (design §7, comment 6495864112). Google Play requires the
 * listing to name a URL where an account can be deleted without the app. The API serves the pages
 * itself, as it does the digest-confirm page (`routes/digests.ts`), so the link works wherever the API
 * does and no second site has to be deployed.
 *
 *  - `GET  /v1/account/delete` — the public page: the in-app steps, what is deleted and kept, and a form
 *    that asks for the account's email.
 *  - `POST /v1/account/deletion-request {email}` — always `202` with the same body, before the address
 *    is even looked up, so it cannot tell anyone whether an account exists. A known address is mailed a
 *    30-minute single-use link.
 *  - `GET  /v1/account/delete/confirm?token=` — the page the link opens. It asks for the password (and
 *    the authenticator code when MFA is on) and spends nothing.
 *  - `POST /v1/account/delete/confirm` — checks the password with `checkReauth`, spends the link, and
 *    runs the same erase as the app: the owner deletes the whole family (`eraseFamilyAndTell`, as
 *    `DELETE /v1/family`), anyone else only their own account (`eraseParentAccount`, as `DELETE /v1/me`).
 *  - #2379: a parent with two steps but no authenticator has a second page after the password. It takes a
 *    code sent to the phone they sign in with (`step=code`), or the password and one recovery code
 *    (`step=recovery`). Rules and reasons are in `lib/accountDeletionCode.ts`.
 *  - #2400: an owner who has none of these proofs can have the family deleted after seven days (`step=wait`), and
 *    `/delete/cancel` is the page behind the cancel link in the emails. Rules are in `lib/familyDeletionWait.ts`.
 *  - After any deletion here the account's address gets one mail saying what was deleted and when. When it was the
 *    whole family, every other parent gets one too (#2401, `lib/familyDeletedMail.ts`).
 *
 * No route takes a session. The two POSTs carry `AUTH_RATE_LIMIT` (fails closed), the same brake as
 * `/login` and the in-app deletion, so the confirm page is no faster a password oracle than `/login`.
 */

const RequestSchema = z.object({
  // `/login`'s normalisation (routes/auth.ts LoginSchema): validated, then trimmed and lower-cased.
  email: z.string().max(320).email().transform((e) => e.trim().toLowerCase()),
});

/** The one body `POST /deletion-request` ever answers JSON callers with, known address or not. */
export const DELETION_REQUEST_ACCEPTED = { accepted: true } as const;

/**
 * The mail work a request started, so a test (or a graceful shutdown) can wait for it. The route never
 * awaits it: answering first is what keeps a known and an unknown address indistinguishable in time.
 */
const inFlight = new Set<Promise<void>>();

export async function settleDeletionRequests(): Promise<void> {
  await Promise.allSettled([...inFlight]);
}

async function mailDeletionLink(email: string, log: FastifyBaseLogger): Promise<void> {
  const issued = await issueDeletionLink(email);
  if (!issued) return;
  const link = `${appPublicUrl()}/v1/account/delete/confirm?token=${encodeURIComponent(issued.token)}`;
  const result = await getEmailSender()
    .send(accountDeletionEmail(issued.email, { link }))
    .catch((err: unknown) => ({ ok: false as const, reason: (err as Error)?.message ?? "send failed" }));
  if (result.ok) return;
  // The reason is the provider's answer; neither it nor this line carries the link.
  log.error({ reason: result.reason }, "account deletion email failed");
  // No mail left, so the link is not live: drop it, and the parent can ask again without the cooldown.
  await dropDeletionLink(issued.token).catch((err: unknown) => log.error({ err }, "could not drop an unsent deletion link"));
}

// ---------------------------------------------------------------------------------------------------
// Pages. English and Arabic on every page, the Arabic block right-to-left, as `resultPage` does in
// routes/digests.ts. Nothing user-supplied is ever rendered: the only dynamic value is the token, which
// is checked against DELETION_TOKEN_PATTERN (hex) first and escaped anyway.
// ---------------------------------------------------------------------------------------------------

type Copy = { en: string; ar: string };

const REQUEST_ERRORS = {
  invalid_email: { en: "Enter the email address you sign in with.", ar: "أدخل البريد الإلكتروني الذي تسجّل الدخول به." },
} satisfies Record<string, Copy>;

function publicPage(error?: Copy): string {
  const form = (lang: "en" | "ar") => {
    const label = lang === "en" ? "Your account's email" : "البريد الإلكتروني لحسابك";
    const button = lang === "en" ? "Email me a deletion link" : "إرسال رابط الحذف";
    return `<form method="post" action="/v1/account/deletion-request">
      <label style="display:block">${label}<input type="email" name="email" required maxlength="320" autocomplete="email" style="${INPUT}"></label>
      <button type="submit" style="${BUTTON};background:${PRIMARY}">${button}</button>
    </form>`;
  };
  const en = [
    h("Delete your OSRA account"),
    err(error?.en),
    p("<strong>In the app:</strong> open OSRA and, on the dashboard, tap the <strong>⋮</strong> menu at the top right, then <strong>Delete account</strong>. Enter your password, and your authenticator code if two-step verification is on, and confirm."),
    p("<strong>If you created the family</strong> (the owner), this deletes the whole family: every child's activity, locations, alerts, rules and linked phones, and every other parent's and guardian's access. <strong>If you joined someone else's family</strong>, it deletes only your own account; the family and the children stay."),
    p("<strong>What is kept:</strong> the IDs of signed-out sessions until those sessions would have expired (at most 8 days), encrypted database backups until they rotate out, and server logs, which hold IDs but no messages or content, until their retention ends. Everything else is deleted at once. There is no undo."),
    p("<strong>Without the app:</strong> enter your account's email. If an account uses it, we send a link that works once, for 30 minutes. The link asks for your password (and a code, if two-step verification is on) before anything is deleted."),
    form("en"),
  ].join("");
  const ar = [
    h("حذف حسابك في تطبيق أسرة"),
    err(error?.ar),
    p("<strong>من التطبيق:</strong> افتح تطبيق أسرة، ثم اضغط على قائمة ⋮ أعلى اليسار في لوحة التحكم، ثم اختر «حذف الحساب». أدخل كلمة المرور، ورمز تطبيق المصادقة إذا كان التحقق بخطوتين مفعّلًا، ثم أكّد الحذف."),
    p("<strong>إن كنت أنت من أنشأ العائلة</strong> (مدير العائلة)، فسيُحذف كل شيء في العائلة: نشاط كل طفل ومواقعه وتنبيهاته وقواعده والهواتف المقترنة، ووصول كل والد أو وليّ أمر آخر. <strong>وإن كنت قد انضممت إلى عائلة غيرك</strong>، فسيُحذف حسابك أنت فقط، وتبقى العائلة والأطفال."),
    p("<strong>ما يُحتفظ به:</strong> معرّفات الجلسات التي سُجّل الخروج منها حتى ينتهي وقتها (8 أيام على الأكثر)، والنسخ الاحتياطية المشفّرة لقاعدة البيانات حتى تُستبدل، وسجلات الخادم التي تحوي معرّفات دون أي رسائل أو محتوى حتى تنتهي مدة حفظها. ويُحذف كل ما عدا ذلك فورًا، ولا يمكن التراجع عن ذلك."),
    p("<strong>من دون التطبيق:</strong> أدخل البريد الإلكتروني لحسابك. إن كان هناك حساب يستخدمه، فسنرسل إليه رابطًا صالحًا لمرة واحدة ولمدة 30 دقيقة. ستُطلب منك كلمة المرور (ورمز إذا كان التحقق بخطوتين مفعّلًا) قبل حذف أي شيء."),
    form("ar"),
  ].join("");
  return page(en, ar);
}

/** The answer to every well-formed request, known address or not. It echoes nothing back. */
function requestAcceptedPage(): string {
  return page(
    h("Check your email") +
      p("If an OSRA account uses that address, we have sent it a link. It works once and expires in 30 minutes. If nothing arrives, check your spam folder, or ask again in a minute."),
    h("تحقّق من بريدك الإلكتروني") +
      p("إن كان هناك حساب في تطبيق أسرة يستخدم هذا العنوان، فقد أرسلنا إليه رابطًا. الرابط صالح لمرة واحدة وتنتهي صلاحيته خلال 30 دقيقة. إن لم يصلك شيء، فتحقّق من مجلد الرسائل غير المرغوب فيها، أو أعد الطلب بعد دقيقة."),
  );
}

/** Unknown, used, expired and malformed links: one page, so it tells a caller nothing about a token. */
function expiredPage(): string {
  return page(
    h("This link has expired or was already used") +
      p('Nothing was deleted. <a href="/v1/account/delete">Ask for a new link</a>.'),
    h("انتهت صلاحية هذا الرابط أو سبق استخدامه") +
      p('لم يُحذف شيء. <a href="/v1/account/delete">اطلب رابطًا جديدًا</a>.'),
  );
}

const CONFIRM_ERRORS = {
  reauth_failed: {
    en: "That password or authenticator code is not right. Nothing was deleted.",
    ar: "كلمة المرور أو رمز تطبيق المصادقة غير صحيح. لم يُحذف شيء.",
  },
  mfa_reenroll_required: {
    en: "Two-step verification is on for this account, but no authenticator is set up. Sign in to the app and set one up first. Nothing was deleted.",
    ar: "التحقق بخطوتين مفعّل في هذا الحساب، لكن لم يتم إعداد تطبيق مصادقة. سجّل الدخول إلى تطبيق أسرة أولًا لإعداد تطبيق مصادقة. لم يُحذف شيء.",
  },
  password_wrong: {
    en: "That password is not right. Nothing was deleted.",
    ar: "كلمة المرور غير صحيحة. لم يُحذف شيء.",
  },
  recovery_wrong: {
    en: "That password or recovery code is not right. Nothing was deleted.",
    ar: "كلمة المرور أو رمز الاسترداد غير صحيح. لم يُحذف شيء.",
  },
  wrong_code: {
    en: "That code is not right. Nothing was deleted.",
    ar: "الرمز غير صحيح. لم يُحذف شيء.",
  },
  code_ended: {
    en: "That code no longer works. Enter your password to get a new one. Nothing was deleted.",
    ar: "لم يعد هذا الرمز صالحًا. أدخل كلمة المرور للحصول على رمز جديد. لم يُحذف شيء.",
  },
  too_many_attempts: {
    en: "Too many wrong codes. Wait 15 minutes, then try again. Nothing was deleted.",
    ar: "أُدخلت رموز غير صحيحة مرات كثيرة. انتظر 15 دقيقة ثم حاول مرة أخرى. لم يُحذف شيء.",
  },
  wait_a_minute: {
    en: "We sent a code less than a minute ago. Wait a minute before you ask for a new one.",
    ar: "أرسلنا رمزًا قبل أقل من دقيقة. انتظر دقيقة قبل طلب رمز جديد.",
  },
  not_sent: {
    en: "We could not send a code to your phone right now. Try again later, or use a recovery code. Nothing was deleted.",
    ar: "تعذّر إرسال رمز إلى هاتفك الآن. حاول لاحقًا، أو استخدم رمز استرداد. لم يُحذف شيء.",
  },
  new_phone: {
    en: "Your phone number was added or changed less than 24 hours ago, so we can't send a code to it yet. Use a recovery code, or try again after {time}. Nothing was deleted.",
    ar: "أُضيف رقم هاتفك أو تغيّر قبل أقل من 24 ساعة، لذلك لا يمكننا إرسال رمز إليه بعد. استخدم رمز استرداد، أو حاول مرة أخرى بعد {time}. لم يُحذف شيء.",
  },
  no_phone: {
    en: "This account has no phone number we can send a code to. Use a recovery code. Nothing was deleted.",
    ar: "لا يوجد في هذا الحساب رقم هاتف يمكننا إرسال رمز إليه. استخدم رمز استرداد. لم يُحذف شيء.",
  },
  password_required: { en: "Enter your password.", ar: "أدخل كلمة المرور." },
  consent_records_held: {
    en: "This account still holds a parental consent record for a child in another family. Withdraw it in the app first. Nothing was deleted.",
    ar: "ما زال في هذا الحساب سجل موافقة الوالدين لطفل في عائلة أخرى. اسحب الموافقة من تطبيق أسرة أولًا. لم يُحذف شيء.",
  },
} satisfies Record<string, Copy>;

type ConfirmError = keyof typeof CONFIRM_ERRORS;

/** `proof`: what the page asks for besides the password (nothing, the authenticator, or a code: #2379). */
type Who = { owner: boolean; proof: "none" | "authenticator" | "code" };

type Lang = "en" | "ar";

const title = (who: Who, lang: Lang) =>
  lang === "en"
    ? h(who.owner ? "Delete the family and all its data" : "Delete your OSRA account")
    : h(who.owner ? "حذف العائلة وكل بياناتها" : "حذف حسابك في تطبيق أسرة");

const deleteLabel = (who: Who, lang: Lang) =>
  who.owner
    ? lang === "en" ? "Delete the family and all its data" : "حذف العائلة وكل بياناتها"
    : lang === "en" ? "Delete my account" : "حذف حسابي";

const whatGoes = (who: Who, lang: Lang) =>
  lang === "en"
    ? p(
        who.owner
          ? "You own this family, so this deletes all of it: every child's activity, locations, alerts, rules and linked phones, and every other parent's and guardian's access. Every linked phone is unlinked."
          : "This deletes only your own account. The family, its children and the other parents stay.",
      )
    : p(
        who.owner
          ? "أنت مدير هذه العائلة، لذا سيُحذف كل شيء فيها: نشاط كل طفل ومواقعه وتنبيهاته وقواعده والهواتف المقترنة، ووصول كل والد أو وليّ أمر آخر. ويُلغى إقران كل هاتف مقترن."
          : "سيُحذف حسابك أنت فقط. تبقى العائلة وأطفالها وبقية أفرادها.",
      );

const lostUrl = (token: string) => `/v1/account/delete/confirm?token=${esc(token)}&amp;way=lost`;

const confirmUrl = (token: string, recovery = false) =>
  `/v1/account/delete/confirm?token=${esc(token)}${recovery ? "&amp;way=recovery" : ""}`;

/** One form of the steps below. Every field is required, and the token travels in the body. */
function stepForm(token: string, step: "password" | "code" | "recovery" | "wait" | "lost" | "lost-wait", fields: string, label: string, color: string): string {
  return `<form method="post" action="/v1/account/delete/confirm" style="margin:0 0 16px">
      <input type="hidden" name="token" value="${esc(token)}">
      <input type="hidden" name="step" value="${step}">
      ${fields}
      <button type="submit" style="${BUTTON};background:${color}">${label}</button>
    </form>`;
}

/** A second way out of a step: on its own line and tall enough for a thumb. */
const linkLine = (href: string, label: string) =>
  `<p style="margin:0"><a href="${href}" style="display:inline-block;padding:10px 0;min-height:24px;line-height:1.5">${label}</a></p>`;

const passwordField = (lang: Lang) =>
  `<label style="display:block">${lang === "en" ? "Password" : "كلمة المرور"}<input type="password" name="password" required maxlength="256" autocomplete="current-password" style="${INPUT}"></label>`;

/** #2379, first page: the password. It says the same for every account without an authenticator. */
function codeStartPage(token: string, who: Who, error?: ConfirmError): string {
  const copy = error ? CONFIRM_ERRORS[error] : undefined;
  const en = [
    title(who, "en"),
    err(copy?.en),
    whatGoes(who, "en"),
    p("This cannot be undone. Enter your password first. Then we send a code to the phone number that gets your sign-in codes. Nothing is deleted before you enter that code."),
    stepForm(token, "password", passwordField("en"), "Continue", PRIMARY),
    p("No access to that phone?"),
    linkLine(confirmUrl(token, true), "Use a recovery code"),
  ].join("");
  const ar = [
    title(who, "ar"),
    err(copy?.ar),
    whatGoes(who, "ar"),
    p("لا يمكن التراجع عن ذلك. أدخل كلمة المرور أولًا، ثم نرسل رمزًا إلى رقم الهاتف الذي تصلك عليه رموز تسجيل الدخول. لن يُحذف شيء قبل إدخال الرمز."),
    stepForm(token, "password", passwordField("ar"), "متابعة", PRIMARY),
    p("لا يمكنك الوصول إلى هذا الهاتف؟"),
    linkLine(confirmUrl(token, true), "استخدم رمز استرداد"),
  ].join("");
  return page(en, ar);
}

/** #2379, second page: the code. Shown only after the password was right, so it may name the number's ending. */
function codePage(token: string, who: Who, phone: string | null, error?: ConfirmError): string {
  const copy = error ? CONFIRM_ERRORS[error] : undefined;
  const masked = phone ? safeMaskedPhone(phone) : null;
  const number = masked ? ` <bdi dir="ltr">${esc(masked)}</bdi>` : "";
  const field = (lang: Lang) =>
    `<label style="display:block">${lang === "en" ? "Code from the message" : "الرمز الوارد في الرسالة"}<input name="smsCode" required inputmode="numeric" pattern="${CODE_PATTERN}" maxlength="7" autocomplete="one-time-code" style="${INPUT}"></label>`;
  const en = [
    title(who, "en"),
    err(copy?.en),
    whatGoes(who, "en"),
    p(`We sent a code to your phone${number}. It works for up to 10 minutes. When you enter it and press the button, we delete at once. This cannot be undone.`),
    stepForm(token, "code", field("en"), deleteLabel(who, "en"), DANGER),
    p("No code?"),
    linkLine(confirmUrl(token), "Send a new one"),
    linkLine(confirmUrl(token, true), "Use a recovery code"),
  ].join("");
  const ar = [
    title(who, "ar"),
    err(copy?.ar),
    whatGoes(who, "ar"),
    p(`أرسلنا رمزًا إلى هاتفك${number}. الرمز صالح لمدة 10 دقائق على الأكثر. عند إدخاله والضغط على الزر، يتم الحذف فورًا. لا يمكن التراجع عن ذلك.`),
    stepForm(token, "code", field("ar"), deleteLabel(who, "ar"), DANGER),
    p("لم يصلك الرمز؟"),
    linkLine(confirmUrl(token), "أرسل رمزًا جديدًا"),
    linkLine(confirmUrl(token, true), "استخدم رمز استرداد"),
  ].join("");
  return page(en, ar);
}

/** #2379: the password and one recovery code, for a parent whose phone can't get the code. */
function recoveryPage(token: string, who: Who, error?: ConfirmError, newPhoneFrom?: Copy): string {
  const said = error ? CONFIRM_ERRORS[error] : undefined;
  const copy = said && newPhoneFrom
    ? { en: said.en.replace("{time}", newPhoneFrom.en), ar: said.ar.replace("{time}", newPhoneFrom.ar) }
    : said;
  // No way back to the phone for an account we just said has no phone we can use.
  const phoneLink = (text: string) =>
    error === "no_phone" || error === "new_phone" ? "" : linkLine(confirmUrl(token), text);
  const field = (lang: Lang) =>
    `<label style="display:block">${lang === "en" ? "Recovery code" : "رمز الاسترداد"}<input name="recoveryCode" required maxlength="32" autocomplete="off" autocapitalize="characters" spellcheck="false" dir="ltr" style="${INPUT}"></label>`;
  const en = [
    title(who, "en"),
    err(copy?.en),
    whatGoes(who, "en"),
    p("This cannot be undone. Enter your password and one of the recovery codes you saved when you turned on two-step verification."),
    stepForm(token, "recovery", passwordField("en") + field("en"), deleteLabel(who, "en"), DANGER),
    phoneLink("Get a code on your phone instead"),
    p("No recovery code? Write to:"),
    linkLine(`mailto:${SUPPORT_EMAIL}`, SUPPORT_EMAIL),
  ].join("");
  const ar = [
    title(who, "ar"),
    err(copy?.ar),
    whatGoes(who, "ar"),
    p("لا يمكن التراجع عن ذلك. أدخل كلمة المرور وأحد رموز الاسترداد التي حفظتها عند تفعيل التحقق بخطوتين."),
    stepForm(token, "recovery", passwordField("ar") + field("ar"), deleteLabel(who, "ar"), DANGER),
    phoneLink("احصل على رمز على هاتفك بدلًا من ذلك"),
    p("ليس لديك رمز استرداد؟ راسلنا على:"),
    linkLine(`mailto:${SUPPORT_EMAIL}`, SUPPORT_EMAIL),
  ].join("");
  return page(en, ar);
}

function confirmPage(token: string, who: Who, error?: ConfirmError): string {
  if (who.proof === "code") return codeStartPage(token, who, error);
  const form = (lang: "en" | "ar") => {
    const en = lang === "en";
    const button = deleteLabel(who, lang);
    const mfa = who.proof === "authenticator"
      ? `<label style="display:block">${en ? "Authenticator code" : "رمز تطبيق المصادقة"}<input name="mfaCode" required inputmode="numeric" pattern="${CODE_PATTERN}" maxlength="7" autocomplete="one-time-code" style="${INPUT}"></label>`
      : "";
    return `<form method="post" action="/v1/account/delete/confirm">
      <input type="hidden" name="token" value="${esc(token)}">
      <label style="display:block">${en ? "Password" : "كلمة المرور"}<input type="password" name="password" required maxlength="256" autocomplete="current-password" style="${INPUT}"></label>
      ${mfa}
      <button type="submit" style="${BUTTON};background:${DANGER}">${button}</button>
    </form>`;
  };
  const copy = error ? CONFIRM_ERRORS[error] : undefined;
  const en = [
    title(who, "en"),
    err(copy?.en),
    whatGoes(who, "en"),
    p("This cannot be undone. Enter your password to confirm."),
    form("en"),
    ...(who.proof === "authenticator" ? [linkLine(lostUrl(token), "Lost your authenticator?")] : []),
  ].join("");
  const ar = [
    title(who, "ar"),
    err(copy?.ar),
    whatGoes(who, "ar"),
    p("لا يمكن التراجع عن ذلك. أدخل كلمة المرور للتأكيد."),
    form("ar"),
    ...(who.proof === "authenticator" ? [linkLine(lostUrl(token), "هل فقدت تطبيق المصادقة؟")] : []),
  ].join("");
  return page(en, ar);
}

function deletedPage(family: boolean): string {
  return page(
    h("Deleted") +
      p(family
        ? "The family and all its data have been deleted, and every parent and guardian has been signed out."
        : "Your account has been deleted and you have been signed out everywhere. The family and its children stay.") +
      p("You can uninstall the app."),
    h("تم الحذف") +
      p(family
        ? "حُذفت العائلة وكل بياناتها، وسُجّل خروج كل والد ووليّ أمر."
        : "حُذف حسابك وسُجّل خروجك من كل الأجهزة. تبقى العائلة وأطفالها.") +
      p("يمكنك الآن إلغاء تثبيت التطبيق."),
  );
}

/** In the place of the form while the 24 hours after a completed reset last (lib/resetWait.ts). `time` is escaped. */
function waitPage(time: Copy): string {
  return page(
    h(`You can delete this after ${time.en}`) +
      p("Two-step verification was reset on this account less than 24 hours ago. To protect the family, nothing can be deleted yet.") +
      p('<a href="/v1/account/delete">Ask for a new link</a> after that time.'),
    h(`يمكنك الحذف بعد ${time.ar}`) +
      p("أُعيد تعيين التحقق بخطوتين لهذا الحساب قبل أقل من 24 ساعة. لحماية العائلة، لا يمكن حذف أي شيء الآن.") +
      p('<a href="/v1/account/delete">اطلب رابطًا جديدًا</a> بعد ذلك الوقت.'),
  );
}

/** #2400: the seven days, for an owner with nothing else to prove who they are. Shown only after the password was right. */
function waitOfferPage(token: string, who: Who, again: boolean, error?: Copy): string {
  return page(
    h(again ? "Delete the family after 14 days" : "Delete the family after seven days") +
      err(error?.en) +
      whatGoes(who, "en") +
      p("This account has no authenticator, phone number or recovery code that we can check. " +
        (again ? "Another parent cancelled your last request, so this time we wait 14 days before we delete anything." : "So we wait seven days before we delete anything.") +
        " We tell you by email and in the OSRA app, and you can cancel until the last minute.") +
      stepForm(token, "wait", passwordField("en"), again ? "Delete after 14 days" : "Delete after seven days", DANGER),
    h(again ? "حذف العائلة بعد 14 يومًا" : "حذف العائلة بعد سبعة أيام") +
      err(error?.ar) +
      whatGoes(who, "ar") +
      p("لا يوجد في هذا الحساب تطبيق مصادقة أو رقم هاتف أو رمز استرداد يمكننا التحقق منه. " +
        (again ? "وقد ألغى وليّ أمر آخر طلبك الأخير، لذلك ننتظر هذه المرة 14 يومًا قبل حذف أي شيء." : "لذلك ننتظر سبعة أيام قبل حذف أي شيء.") +
        " سنبلغك عبر البريد الإلكتروني وفي تطبيق أسرة، ويمكنك إلغاء الحذف حتى اللحظة الأخيرة.") +
      stepForm(token, "wait", passwordField("ar"), again ? "الحذف بعد 14 يومًا" : "الحذف بعد سبعة أيام", DANGER),
  );
}

/** #2400: for every account with an authenticator, whatever else it has. */
function lostStartPage(token: string, error?: ConfirmError): string {
  const copy = error ? CONFIRM_ERRORS[error] : undefined;
  return page(
    h("Lost your authenticator?") + err(copy?.en) + p("Enter your password. Then we show you what you can do.") + stepForm(token, "lost", passwordField("en"), "Continue", PRIMARY),
    h("هل فقدت تطبيق المصادقة؟") + err(copy?.ar) + p("أدخل كلمة المرور، ثم نعرض لك ما يمكنك فعله.") + stepForm(token, "lost", passwordField("ar"), "متابعة", PRIMARY),
  );
}

/** The same answer for every reason: which one it is would tell a stranger what the account has. */
const lostNotNowPage = () =>
  page(
    h("We can't do this without your authenticator right now") +
      p('On the sign-in screen, tap "Lost your authenticator?". There you can use a recovery code or ask for a reset. If a password, an email address, a phone number, a parent or a device changed in the last 14 days, try again after that.'),
    h("لا يمكننا فعل ذلك الآن من دون تطبيق المصادقة") +
      p("في شاشة تسجيل الدخول، اضغط على «هل فقدت تطبيق المصادقة؟». يمكنك هناك استخدام رمز استرداد أو طلب إعادة تعيين. وإذا تغيّر أيّ مما يلي خلال آخر 14 يومًا، فحاول مرة أخرى بعد مرور 14 يومًا على التغيير: كلمة المرور أو البريد الإلكتروني أو رقم الهاتف أو أولياء الأمور في العائلة أو الأجهزة."),
  );

function lostOfferPage(token: string, who: Who, error?: Copy): string {
  return page(
    h("Delete the family after 14 days") +
      err(error?.en) +
      whatGoes(who, "en") +
      p("We can delete the family without your authenticator, but only after 14 days. We tell you by email and, if we have your phone number, by text message. You can cancel until the last minute. If anybody opens the OSRA app with this account during that time, we stop the deletion.") +
      stepForm(token, "lost-wait", passwordField("en"), "Delete after 14 days", DANGER),
    h("حذف العائلة بعد 14 يومًا") +
      err(error?.ar) +
      whatGoes(who, "ar") +
      p("يمكننا حذف العائلة من دون تطبيق المصادقة، ولكن ليس قبل مرور 14 يومًا. سنبلغك عبر البريد الإلكتروني، وبرسالة نصية أيضًا إذا كان رقم هاتفك مسجّلًا لدينا. ويمكنك إلغاء الحذف حتى اللحظة الأخيرة. وإذا فُتح تطبيق أسرة بهذا الحساب خلال هذه المدة، فسنوقف الحذف.") +
      stepForm(token, "lost-wait", passwordField("ar"), "الحذف بعد 14 يومًا", DANGER),
  );
}

function waitTooEarlyPage(time: Copy): string {
  return page(
    h(`You can ask for this after ${time.en}`) +
      p("Your password or a way to sign in changed less than seven days ago. To protect the family, nothing can be deleted yet."),
    h(`يمكنك طلب ذلك بعد ${time.ar}`) +
      p("تغيّرت كلمة مرورك أو إحدى طرق تسجيل الدخول قبل أقل من سبعة أيام. لحماية العائلة، لا يمكن حذف أي شيء الآن."),
  );
}

function waitRunningPage(time: Copy, lost = false): string {
  return page(
    h(`The family will be deleted on ${time.en}`) +
      p(lost
        ? "We sent you an email with a link to cancel. If anybody opens the OSRA app with this account before then, we stop the deletion."
        : "We sent you an email with a link to cancel. You can also cancel in the OSRA app on a phone that is still signed in."),
    h(`ستُحذف العائلة يوم ${time.ar}`) +
      p(lost
        ? "أرسلنا إليك رسالة بالبريد الإلكتروني فيها رابط لإلغاء الحذف. وإذا فُتح تطبيق أسرة بهذا الحساب قبل ذلك الموعد، فسنوقف الحذف."
        : "أرسلنا إليك رسالة بالبريد الإلكتروني فيها رابط لإلغاء الحذف. ويمكنك أيضًا إلغاؤه في تطبيق أسرة على أي هاتف لم يُسجَّل خروجك منه."),
  );
}

function waitCancelPage(token: string, time: Copy): string {
  const form = (label: string) => `<form method="post" action="/v1/account/delete/cancel">
      <input type="hidden" name="token" value="${esc(token)}">
      <button type="submit" style="${BUTTON};background:${PRIMARY}">${label}</button>
    </form>`;
  return page(
    h("Keep the family?") +
      p(`The family and all its data will be deleted on ${time.en}. If you cancel, nothing is deleted.`) +
      form("Cancel the deletion"),
    h("هل تريد الإبقاء على العائلة؟") +
      p(`ستُحذف العائلة وكل بياناتها يوم ${time.ar}. إذا ألغيت الحذف، فلن يُحذف شيء.`) +
      form("إلغاء الحذف"),
  );
}

const waitCancelledPage = () =>
  page(
    h("The deletion is cancelled") + p("Nothing was deleted. If you didn't ask for it, somebody knows your password. Change it now in the OSRA app, under Settings."),
    h("أُلغي الحذف") + p("لم يُحذف شيء. إن لم تكن أنت من طلب الحذف، فهناك من يعرف كلمة مرورك. غيّرها الآن في تطبيق أسرة من «الإعدادات»."),
  );

/** Another parent cancelled in the app: that explains it, so nothing about a password. */
const waitCancelledByOtherPage = () =>
  page(
    h("The deletion was cancelled") + p("Another parent in your family cancelled the deletion. Nothing was deleted. To delete the family, ask for a new link."),
    h("أُلغي الحذف") + p("ألغى وليّ أمر آخر في عائلتك الحذف. لم يُحذف شيء. لحذف العائلة، اطلب رابطًا جديدًا."),
  );

const waitCancelledBySupportPage = () =>
  page(
    h("The deletion was cancelled") + p("OSRA support cancelled the deletion. Nothing was deleted. If you have questions, write to:") + linkLine(`mailto:${SUPPORT_EMAIL}`, SUPPORT_EMAIL),
    h("أُلغي الحذف") + p("ألغى فريق دعم تطبيق أسرة الحذف. لم يُحذف شيء. إن كانت لديك أسئلة، فراسلنا على:") + linkLine(`mailto:${SUPPORT_EMAIL}`, SUPPORT_EMAIL),
  );

/** The server ended it itself. The same words as the email. */
const WAIT_ENDED: Record<FamilyWaitEnd, Copy> = {
  ended: { en: "Nothing was deleted. If you still want to delete the family, ask for a new link.", ar: "لم يُحذف شيء. إن كنت لا تزال تريد حذف العائلة، فاطلب رابطًا جديدًا." },
  ended_changed: { en: "Your password or a way to sign in was changed, so we stopped it. Nothing was deleted. If you still want to delete the family, ask for a new link.", ar: "تغيّرت كلمة مرورك أو إحدى طرق تسجيل الدخول، لذلك أوقفنا الحذف. لم يُحذف شيء. إن كنت لا تزال تريد حذف العائلة، فاطلب رابطًا جديدًا." },
  ended_used: { en: "Somebody used your account in the OSRA app, so we stopped it. Nothing was deleted. If you still want to delete the family, ask for a new link.", ar: "استُخدم حسابك في تطبيق أسرة، لذلك أوقفنا الحذف. لم يُحذف شيء. إن كنت لا تزال تريد حذف العائلة، فاطلب رابطًا جديدًا." },
  ended_family: { en: "Something in the family changed, so we stopped it. Nothing was deleted. If you still want to delete the family, ask for a new link.", ar: "تغيّر شيء في العائلة، لذلك أوقفنا الحذف. لم يُحذف شيء. إن كنت لا تزال تريد حذف العائلة، فاطلب رابطًا جديدًا." },
};
const waitEndedPage = (why: FamilyWaitEnd) =>
  page(h("Deletion stopped") + p(WAIT_ENDED[why].en), h("أُوقف حذف العائلة") + p(WAIT_ENDED[why].ar));

/** What the page behind the cancel link says when nothing will be deleted any more. */
const waitKeptPage = (state: string | undefined) =>
  state === "ended" || state === "ended_changed" || state === "ended_family" || state === "ended_used" ? waitEndedPage(state)
  : state === "cancelled_by_other" ? waitCancelledByOtherPage()
  : state === "cancelled_by_support" ? waitCancelledBySupportPage()
  : waitCancelledPage();

const waitTooLatePage = () =>
  page(
    h("This can't be cancelled any more") + p("The deletion has started or is already finished."),
    h("لم يعد إلغاء الحذف ممكنًا") + p("بدأ الحذف أو اكتمل بالفعل."),
  );

/** The first email could not be sent, so nothing started. The words of the reset pages (linkPages.ts). */
const WAIT_NOT_STARTED: Copy = {
  en: "Something went wrong on our side. Nothing was changed. Try again in a minute.",
  ar: "حدث خطأ من جهتنا. لم يتغيّر شيء. حاول مرة أخرى بعد دقيقة.",
};

/** A time for a page, in the family's time zone. The next full minute, so the wait is over at the time shown. */
async function pageTime(from: Date, familyId: string): Promise<Copy> {
  const family = await prisma.family.findUnique({ where: { id: familyId }, select: { timezone: true } }).catch(() => null);
  const minute = new Date(Math.ceil(from.getTime() / 60_000) * 60_000);
  const at = (lang: Lang) => `<bdi>${esc(timeWithZone(lang, minute, family?.timezone))}</bdi>`;
  return { en: at("en"), ar: at("ar") };
}

/** The erase threw after the link was spent. Every erase step is idempotent, so a new link finishes it. */
function failedPage(): string {
  return page(
    h("The deletion did not finish") +
      p('Something went wrong on our side. <a href="/v1/account/delete">Ask for a new link</a> and try again; the deletion picks up where it stopped.'),
    h("لم يكتمل الحذف") +
      p('حدث خطأ من جهتنا. <a href="/v1/account/delete">اطلب رابطًا جديدًا</a> وحاول مرة أخرى، وسيُستكمل الحذف من حيث توقّف.'),
  );
}

type ParentRow = NonNullable<Awaited<ReturnType<typeof prisma.parent.findUnique>>>;
type Confirmation = { token: string; link: LiveDeletionLink; parent: ParentRow; who: Who };

const whoFor = (parent: ParentRow): Who => ({
  owner: parent.role === "owner",
  proof: !parent.mfaEnabled ? "none" : needsDeletionCode(parent) ? "code" : "authenticator",
});

async function holdsConsentElsewhere({ parent, who }: Confirmation): Promise<boolean> {
  const parentIds = who.owner
    ? (await prisma.parent.findMany({ where: { familyId: parent.familyId }, select: { id: true } })).map((row) => row.id)
    : [parent.id];
  return (await consentHeldElsewhere(parentIds, parent.familyId)) > 0;
}

/** Steps 3 to 5 of the delete route, once every proof is in. */
async function finishDeletion(req: FastifyRequest, reply: FastifyReply, c: Confirmation): Promise<FastifyReply> {
  const { token, link, parent, who } = c;
  if (await holdsConsentElsewhere(c)) return sendPage(reply, 409, confirmPage(token, who, "consent_records_held"));
  // Read before the erase: afterwards there is no family to ask for its time zone.
  const family = await prisma.family
    .findUnique({ where: { id: parent.familyId }, select: { timezone: true } })
    .catch(() => null);

  if (!(await consumeDeletionLink(link.id))) return sendPage(reply, 404, expiredPage());
  try {
    // The owner's email and the ones to the other parents are sent beside the answer (#2401).
    if (who.owner) await eraseFamilyAndTell({ id: parent.id, familyId: parent.familyId, from: "web", locale: "both" }, req.log);
    else await eraseParentAccount(parent);
  } catch (e) {
    req.log.error({ err: e }, "account deletion from the web link failed after the link was spent");
    return sendPage(reply, 500, failedPage());
  }
  if (who.owner) return sendPage(reply, 200, deletedPage(true));
  // The deletion is done either way: a mail that fails is logged without the address.
  await getEmailSender()
    .send(accountDeletedEmail(parent.email, {
      family: false, deletedAt: new Date(), timeZone: family?.timezone, supportEmail: SUPPORT_EMAIL,
    }))
    .then((r) => { if (!r.ok) req.log.error("account deleted email failed"); })
    .catch(() => req.log.error("account deleted email failed"));
  return sendPage(reply, 200, deletedPage(false));
}

/**
 * #2379: the steps for a parent with two steps and no authenticator. Until the password is right, every
 * such account gets the same answers, with or without a phone.
 */
async function deleteWithCode(
  req: FastifyRequest,
  reply: FastifyReply,
  c: Confirmation & { body: Record<string, unknown> },
  sign: SignFamilyWait,
): Promise<FastifyReply> {
  const { token, link, parent, who, body } = c;

  if (str(body.step) === "code") {
    const code = digitsSchema(6).safeParse(str(body.smsCode)?.replace(/\s+/g, "") ?? "");
    const refusal = code.success ? await checkDeletionCode(parent.id, link, code.data) : "wrong_code";
    if (refusal === "wrong_code") {
      return sendPage(reply, 401, codePage(token, who, await openDeletionCodePhone(parent.id), refusal));
    }
    if (refusal) return sendPage(reply, refusal === "too_many_attempts" ? 429 : 401, codeStartPage(token, who, refusal));
    return finishDeletion(req, reply, c);
  }

  const recovery = str(body.step) === "recovery";
  const show = (status: number, error: ConfirmError) =>
    sendPage(reply, status, recovery ? recoveryPage(token, who, error) : codeStartPage(token, who, error));
  const password = str(body.password) ?? "";
  if (!password || password.length > 256) return show(400, "password_required");
  if (!(await passwordMatches(parent, password))) return show(401, recovery ? "recovery_wrong" : "password_wrong");
  // Before a code is sent or spent for a deletion that would be refused anyway.
  if (await holdsConsentElsewhere(c)) return show(409, "consent_records_held");

  const wait = await checkFamilyWait(parent);
  if (wait.ok || wait.reason === "recent_change") {
    const running = await openFamilyWait(parent.familyId);
    if (running) return sendPage(reply, 200, waitRunningPage(await pageTime(running.deleteAt, parent.familyId)));
    if (!wait.ok) return sendPage(reply, 409, waitTooEarlyPage(await pageTime(wait.from, parent.familyId)));
    const again = (await nextFamilyWait(parent.familyId)).ownerOnly;
    if (str(body.step) !== "wait") return sendPage(reply, 200, waitOfferPage(token, who, again));
    const started = await startFamilyWait(parent, sign, req.log);
    if (!started) return sendPage(reply, 503, waitOfferPage(token, who, again, WAIT_NOT_STARTED));
    await consumeDeletionLink(link.id);
    return sendPage(reply, 200, waitRunningPage(await pageTime(started.deleteAt, parent.familyId)));
  }

  if (recovery) {
    const refusal = await checkDeletionRecoveryCode(parent.id, (str(body.recoveryCode) ?? "").slice(0, 64));
    if (refusal === "too_many_attempts") return show(429, refusal);
    if (refusal) return show(401, "recovery_wrong");
    return finishDeletion(req, reply, c);
  }

  const sent = await sendDeletionCode(req, parent, link);
  if (sent.ok) return sendPage(reply, 200, codePage(token, who, sent.phone));
  if (sent.reason === "wait_a_minute") {
    const phone = await openDeletionCodePhone(parent.id);
    return sendPage(reply, 429, phone ? codePage(token, who, phone, sent.reason) : codeStartPage(token, who, sent.reason));
  }
  if (sent.reason === "too_many_attempts") return show(429, sent.reason);
  if (sent.reason === "new_phone") {
    return sendPage(reply, 409, recoveryPage(token, who, sent.reason, await pageTime(sent.from, parent.familyId)));
  }
  return sendPage(reply, sent.reason === "not_sent" ? 503 : 409, recoveryPage(token, who, sent.reason));
}

const isForm = (contentType: string | undefined) => (contentType ?? "").startsWith("application/x-www-form-urlencoded");

const str = (value: unknown): string | undefined => (typeof value === "string" ? value : undefined);

/** #2400: the steps for a parent who lost the authenticator of the account. They only ever lead to the wait of 14 days. */
async function deleteWithoutAuthenticator(
  req: FastifyRequest,
  reply: FastifyReply,
  c: Confirmation & { body: Record<string, unknown> },
  sign: SignFamilyWait,
): Promise<FastifyReply> {
  const { token, link, parent, who, body } = c;
  const password = str(body.password) ?? "";
  if (!password || password.length > 256) return sendPage(reply, 400, lostStartPage(token, "password_required"));
  if (!(await passwordMatches(parent, password))) return sendPage(reply, 401, lostStartPage(token, "password_wrong"));
  if (!(await checkLostWait(parent)).ok || (await holdsConsentElsewhere(c))) return sendPage(reply, 409, lostNotNowPage());
  const shown = async (deleteAt: Date) => sendPage(reply, 200, waitRunningPage(await pageTime(deleteAt, parent.familyId), true));
  const running = await openFamilyWait(parent.familyId);
  if (running) return shown(running.deleteAt);
  if (body.step !== "lost-wait") return sendPage(reply, 200, lostOfferPage(token, who));
  const started = await startFamilyWait(parent, sign, req.log, true);
  if (!started) return sendPage(reply, 503, lostOfferPage(token, who, WAIT_NOT_STARTED));
  await consumeDeletionLink(link.id);
  return shown(started.deleteAt);
}

export async function accountRoutes(app: FastifyInstance) {
  // The pages' <form>s post as application/x-www-form-urlencoded, which Fastify has no parser for (see
  // routes/digests.ts). Unlike the digest page these forms carry fields, so the body is parsed. Registered
  // inside this plugin, so only /v1/account accepts the type.
  app.addContentTypeParser(
    "application/x-www-form-urlencoded",
    { parseAs: "string", bodyLimit: 4096 },
    (_req, body, done) => done(null, Object.fromEntries(new URLSearchParams(body as string))),
  );

  const signWait: SignFamilyWait = (payload) => app.jwt.sign(payload);
  /** The request a cancel link names, or null for a token that isn't one. */
  const waitOf = (token: string): { id: string; parentId: string } | null => {
    try {
      const { purpose, requestId, sub } = app.jwt.verify<{ purpose?: string; requestId?: string; sub?: string }>(token);
      return purpose === FAMILY_WAIT_CANCEL_PURPOSE && requestId && sub ? { id: requestId, parentId: sub } : null;
    } catch {
      return null;
    }
  };

  /** #2400: opening the link changes nothing, the button does. */
  app.get("/delete/cancel", async (req, reply) => {
    const token = str((req.query as { token?: unknown } | undefined)?.token) ?? "";
    const where = waitOf(token);
    if (!where) return sendPage(reply, 404, waitTooLatePage());
    const request = await prisma.familyDeletionRequest.findFirst({ where });
    if (request && isKept(request.state)) return sendPage(reply, 200, waitKeptPage(request.state));
    if (request?.state !== "waiting") return sendPage(reply, 409, waitTooLatePage());
    return sendPage(reply, 200, waitCancelPage(token, await pageTime(request.deleteAt, request.familyId)));
  });

  app.post("/delete/cancel", async (req, reply) => {
    const where = waitOf(str((req.body as Record<string, unknown> | undefined)?.token) ?? "");
    if (!where) return sendPage(reply, 404, waitTooLatePage());
    const done = await cancelFamilyWait(where, signWait, req.log);
    if (done !== "cancelled") return sendPage(reply, 409, waitTooLatePage());
    const state = (await prisma.familyDeletionRequest.findFirst({ where }))?.state;
    return sendPage(reply, 200, waitKeptPage(state));
  });

  app.get("/delete", async (_req, reply) => sendPage(reply, 200, publicPage()));

  /**
   * Always `202` and always the same body for a well-formed address (design §7): the lookup, the token
   * and the mail run **after** the answer, so neither the status, the body nor the time to answer says
   * whether an account uses the address. A malformed address is `400`, which says nothing about any
   * account.
   */
  app.post("/deletion-request", { config: { rateLimit: AUTH_RATE_LIMIT } }, async (req, reply) => {
    const fromForm = isForm(req.headers["content-type"]);
    const parsed = RequestSchema.safeParse(req.body ?? {});
    if (!parsed.success) {
      return fromForm
        ? sendPage(reply, 400, publicPage(REQUEST_ERRORS.invalid_email))
        : reply.code(400).send({ error: "invalid_email" });
    }
    const work = mailDeletionLink(parsed.data.email, req.log).catch((e: unknown) =>
      req.log.error({ err: e }, "account deletion request failed"),
    );
    inFlight.add(work);
    void work.finally(() => inFlight.delete(work));
    return fromForm ? sendPage(reply, 202, requestAcceptedPage()) : reply.code(202).send(DELETION_REQUEST_ACCEPTED);
  });

  /** The page the mailed link opens. It spends nothing: a mail scanner following the link changes nothing. */
  app.get("/delete/confirm", async (req, reply) => {
    const token = str((req.query as { token?: unknown } | undefined)?.token) ?? "";
    if (!DELETION_TOKEN_PATTERN.test(token)) return sendPage(reply, 400, expiredPage());
    const link = await findLiveDeletionLink(token);
    const parent = link ? await prisma.parent.findUnique({ where: { id: link.parentId } }) : null;
    if (!link || !parent) return sendPage(reply, 404, expiredPage());
    const wait = await waitAfterReset(parent.id);
    if (wait) return sendPage(reply, 409, waitPage(await pageTime(wait, parent.familyId)));
    const who = whoFor(parent);
    const recovery = who.proof === "code" && str((req.query as { way?: unknown }).way) === "recovery";
    const lost = who.proof === "authenticator" && str((req.query as { way?: unknown }).way) === "lost";
    return sendPage(reply, 200, lost ? lostStartPage(token) : recovery ? recoveryPage(token, who) : confirmPage(token, who));
  });

  /**
   * Delete. The order is the point:
   * 1. the link must be live (else the expired page);
   *    and no completed reset in the last 24 hours (`waitAfterReset`), as in the app;
   * 2. the password, and the code when MFA is on, must pass `checkReauth` — a wrong one shows the form
   *    again and **leaves the link usable**, while the route's rate limit counts the attempt;
   * 3. the same `409 consent_records_held` refusal as the app, before anything is spent;
   * 4. the link is spent by one conditional update, so of two racing submits only one continues;
   *    (A parent without an authenticator goes through `deleteWithCode` instead of step 2.)
   * 5. the erase PR 1's routes run, chosen by the role read now, not when the link was mailed.
   */
  app.post("/delete/confirm", { config: { rateLimit: AUTH_RATE_LIMIT } }, async (req, reply) => {
    const body = (req.body ?? {}) as Record<string, unknown>;
    const token = str(body.token) ?? "";
    if (!DELETION_TOKEN_PATTERN.test(token)) return sendPage(reply, 400, expiredPage());
    const link = await findLiveDeletionLink(token);
    const parent = link ? await prisma.parent.findUnique({ where: { id: link.parentId } }) : null;
    if (!link || !parent) return sendPage(reply, 404, expiredPage());
    const wait = await waitAfterReset(parent.id);
    if (wait) return sendPage(reply, 409, waitPage(await pageTime(wait, parent.familyId)));

    const who = whoFor(parent);
    if (who.proof === "code") return deleteWithCode(req, reply, { token, link, parent, who, body }, signWait);
    if (who.proof === "authenticator" && (body.step === "lost" || body.step === "lost-wait")) {
      return deleteWithoutAuthenticator(req, reply, { token, link, parent, who, body }, signWait);
    }
    // A browser sends an empty field for an unused input, and people type a code as "123 456".
    const mfaCode = str(body.mfaCode)?.replace(/\s+/g, "") || undefined;
    const reauth = ReauthSchema.safeParse({ password: str(body.password) ?? "", mfaCode });
    if (!reauth.success) {
      const error: ConfirmError = reauth.error.issues.some((i) => i.path[0] === "password") ? "password_required" : "reauth_failed";
      return sendPage(reply, 400, confirmPage(token, who, error));
    }
    const refusal = await checkReauth(parent, reauth.data);
    if (refusal) return sendPage(reply, 401, confirmPage(token, who, refusal));

    return finishDeletion(req, reply, { token, link, parent, who });
  });
}
