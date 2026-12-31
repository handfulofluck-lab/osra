import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import {
  SUPPORTED_EMAIL_LOCALES,
  accountDeletionEmail,
  childDeletedEmail,
  digestConfirmEmail,
  digestEmail,
  emailVerificationEmail,
  existingOwnerNoticeEmail,
  inviteEmail,
  isRtlEmailLanguage,
  mfaRecoveredEmail,
  normalizeEmailLocale,
  passwordChangedEmail,
  passwordResetEmail,
  pauseWarningEmail,
  phoneChangedEmail,
  protectionEndedEmail,
  sosAlertEmail,
  afterRestoreEmail,
  timeZoneCheckEmail,
  timeZoneProtectionEndedEmail,
  type DigestChild,
  type EmailLanguage,
  type Locale,
} from "../src/lib/email/templates.js";
import type { EmailMessage } from "../src/lib/email/index.js";

const LINK = "https://app.osratech.com/action?token=synthetic-token";
const NON_WESTERN_DIGITS = /[\u0660-\u0669\u06F0-\u06F9]/;
const UNRESOLVED_TOKEN = /\{[a-zA-Z0-9_]+\}/;
const SAMPLE_CHILD: DigestChild = {
  displayName: "Alex",
  totalAppMinutes: 45,
  topApps: [{ name: "YouTube", minutes: 30 }],
  urlVisits: 12,
  topBlockedDomains: [{ domain: "blocked.example", count: 2 }],
  socialConcerns: 1,
  calls: 2,
  sms: 3,
};

function readCatalog(lang: EmailLanguage): Record<string, string> {
  const path = fileURLToPath(new URL(`../data/email-l10n/${lang}.json`, import.meta.url));
  return JSON.parse(readFileSync(path, "utf8")) as Record<string, string>;
}

function placeholders(text: string): Set<string> {
  return new Set(Array.from(text.matchAll(/\{([a-zA-Z0-9_]+)\}/g), (m) => m[1]));
}

function renderAllTemplates(locale: Locale): Array<{ name: string; msg: EmailMessage }> {
  return [
    { name: "passwordResetEmail", msg: passwordResetEmail("p@example.invalid", LINK, locale) },
    { name: "emailVerificationEmail", msg: emailVerificationEmail("p@example.invalid", { link: LINK }, locale) },
    { name: "existingOwnerNoticeEmail", msg: existingOwnerNoticeEmail("p@example.invalid", locale) },
    { name: "passwordChangedEmail", msg: passwordChangedEmail("p@example.invalid", locale) },
    { name: "mfaRecoveredEmail", msg: mfaRecoveredEmail("p@example.invalid", locale) },
    {
      name: "inviteEmail",
      msg: inviteEmail(
        "p@example.invalid",
        { inviterName: "Sara", familyName: "Haddad", role: "co-parent", link: LINK },
        locale,
      ),
    },
    {
      name: "digestEmail",
      msg: digestEmail(
        "p@example.invalid",
        { familyName: "Haddad", days: 7, children: [SAMPLE_CHILD], link: LINK },
        locale,
      ),
    },
    { name: "digestConfirmEmail", msg: digestConfirmEmail("p@example.invalid", { link: LINK }, locale) },
    { name: "accountDeletionEmail", msg: accountDeletionEmail("p@example.invalid", { link: LINK }, locale) },
    {
      name: "sosAlertEmail",
      msg: sosAlertEmail(
        "p@example.invalid",
        {
          childName: "Lina",
          triggeredAtIso: "2026-12-12T09:15:00.000Z",
          timeZone: "Asia/Dubai",
          location: { lat: 25.11, lng: 55.2 },
          link: LINK,
        },
        locale,
      ),
    },
    {
      name: "pauseWarningEmail",
      msg: pauseWarningEmail(
        "p@example.invalid",
        {
          pausesAt: new Date("2026-12-12T06:00:00.000Z"), timeZone: "Asia/Dubai", store: "google_play", reason: "payment", reminder: true, endsAt: null, platforms: [], owner: true,
          offline: [{ name: "Tab A9", since: new Date("2026-12-09T09:15:00.000Z"), opensWithPin: false }], withSos: ["Tab A9"],
        },
        locale,
      ),
    },
    {
      name: "pauseWarningEmail (plan ends)",
      msg: pauseWarningEmail(
        "p@example.invalid",
        {
          pausesAt: new Date("2026-12-12T06:00:00.000Z"), timeZone: "Asia/Dubai", store: "app_store", reason: "ended", reminder: false,
          endsAt: new Date("2026-12-11T09:00:00.000Z"), platforms: ["android", "ios", "windows"], owner: true,
          offline: [{ name: "Home PC", since: new Date("2026-12-09T09:15:00.000Z"), opensWithPin: true }], withSos: ["Tab A9", "Home PC"],
        },
        locale,
      ),
    },
    ...[new Date("2027-01-11T09:00:00.000Z"), null].flatMap((endsAt) => [true, false].map((owner) => ({
      name: `pauseWarningEmail (free trial, ${endsAt ? "before" : "after"} the end, ${owner ? "owner" : "co-parent"})`,
      msg: pauseWarningEmail(
        "p@example.invalid",
        {
          pausesAt: new Date("2027-01-12T06:00:00.000Z"), timeZone: "Asia/Dubai", store: "google_play", reason: "ended", trial: true, reminder: !endsAt,
          endsAt, platforms: ["android"], owner, offline: [], withSos: ["Tab A9"],
        },
        locale,
      ),
    }))),
    { name: "phoneChangedEmail", msg: phoneChangedEmail("p@example.invalid", { maskedNewPhone: "***45" }, locale) },
    {
      name: "childDeletedEmail",
      msg: childDeletedEmail("p@example.invalid", { childName: "Layla", actorName: "Nadia" }, locale),
    },
    {
      name: "protectionEndedEmail",
      msg: protectionEndedEmail("p@example.invalid", { childName: "Layla", actorName: "Nadia" }, locale),
    },
    {
      name: "afterRestoreEmail",
      msg: afterRestoreEmail(
        "p@example.invalid",
        { from: new Date("2026-12-30T20:05:00Z"), to: new Date("2026-12-31T07:40:00Z"), timeZone: "Asia/Dubai", notifications: true, datesOfBirth: true },
        locale,
      ),
    },
    { name: "timeZoneCheckEmail", msg: timeZoneCheckEmail("p@example.invalid", { childName: "Layla" }, locale) },
    { name: "timeZoneCheckEmail to the owner", msg: timeZoneCheckEmail("p@example.invalid", { childName: "Layla", zone: "New York (GMT-5)" }, locale) },
    {
      name: "timeZoneProtectionEndedEmail",
      msg: timeZoneProtectionEndedEmail("p@example.invalid", { childName: "Layla" }, locale),
    },
  ];
}

describe("#1148 email-l10n catalogs and source gates", () => {
  // Mutant: drop a key from any locale JSON, typo a `{placeholder}`, or put Arabic-Indic digits in a catalog.
  it("keeps exact key parity, valid placeholders, and Western digits across all 7 Beta A catalogs", () => {
    expect(SUPPORTED_EMAIL_LOCALES).toEqual(["en", "ar", "tr", "ur", "id", "ms", "fr"]);
    const en = readCatalog("en");
    const enKeys = Object.keys(en).sort();
    expect(enKeys.length).toBeGreaterThanOrEqual(90);

    // en.json must carry zero Arabic script characters.
    for (const [k, v] of Object.entries(en)) {
      expect(v, `en.${k} contains Arabic script`).not.toMatch(/[\u0600-\u06FF]/);
    }

    for (const lang of SUPPORTED_EMAIL_LOCALES) {
      const cat = readCatalog(lang);
      expect(Object.keys(cat).sort(), `${lang}.json key set`).toEqual(enKeys);
      for (const key of enKeys) {
        const value = cat[key];
        expect(typeof value, `${lang}.${key} type`).toBe("string");
        expect(value.trim().length, `${lang}.${key} non-empty`).toBeGreaterThan(0);
        expect(value, `${lang}.${key} non-Western digits`).not.toMatch(NON_WESTERN_DIGITS);
        const enPh = placeholders(en[key]);
        const locPh = placeholders(value);
        for (const ph of locPh) {
          expect(enPh.has(ph), `${lang}.${key} unexpected placeholder {${ph}}`).toBe(true);
        }
        // Non-pluralized keys must keep every English placeholder.
        if (!/(One|Two|Few|Many|Zero|Other)$/.test(key)) {
          expect(Array.from(locPh).sort(), `${lang}.${key} placeholders`).toEqual(Array.from(enPh).sort());
        }
      }
    }
  });

  // Mutant: inline English or Arabic email prose back into templates.ts or introduce CommonJS `require(`.
  it("keeps templates.ts free of inline email prose and CommonJS require()", () => {
    const src = readFileSync(fileURLToPath(new URL("../src/lib/email/templates.ts", import.meta.url)), "utf8");
    expect(src).not.toMatch(/\brequire\s*\(/);
    const withoutComments = src.replace(/\/\*[\s\S]*?\*\//g, "").replace(/\/\/.*$/gm, "");
    expect(withoutComments).not.toMatch(/[\u0600-\u06FF]/);
    for (const forbidden of [
      "Reset your OSRA password",
      "Verify your OSRA email",
      "SOS alert from",
      "was removed from your OSRA family",
      "Someone tried to register",
      "Your OSRA password was changed",
      "A recovery code was used",
      "Confirm an OSRA family digest",
      "Delete your OSRA account",
      "Your OSRA phone number was changed",
    ]) {
      expect(withoutComments).not.toContain(forbidden);
    }
  });
});

describe("#1148 7-language email rendering and invariants", () => {
  const enTemplates = new Map(renderAllTemplates("en").map((t) => [t.name, t.msg]));

  // Mutant: drop `ur` from `isRtlEmailLanguage`, drop `-u-nu-latn` from `Intl.DateTimeFormat`, or fall back to `en`.
  it.each(SUPPORTED_EMAIL_LOCALES)(
    "renders every template cleanly in %s with proper dir, Western digits, and distinct localization",
    (lang) => {
      const rtl = isRtlEmailLanguage(lang);
      expect(rtl).toBe(lang === "ar" || lang === "ur");

      for (const { name, msg } of renderAllTemplates(lang)) {
        expect(msg.subject.trim().length, `${lang}/${name} subject`).toBeGreaterThan(0);
        expect(msg.text.trim().length, `${lang}/${name} text`).toBeGreaterThan(0);
        expect(msg.html.trim().length, `${lang}/${name} html`).toBeGreaterThan(0);

        for (const field of [msg.subject, msg.text, msg.html]) {
          expect(field, `${lang}/${name} unresolved token`).not.toMatch(UNRESOLVED_TOKEN);
          expect(field, `${lang}/${name} non-Western digits (R9)`).not.toMatch(NON_WESTERN_DIGITS);
          expect(field, `${lang}/${name} leaked undefined`).not.toContain("undefined");
        }

        if (rtl) {
          expect(msg.html, `${lang}/${name} rtl dir`).toContain('dir="rtl"');
          expect(msg.html, `${lang}/${name} no ltr dir`).not.toContain('dir="ltr"');
        } else {
          expect(msg.html, `${lang}/${name} ltr dir`).toContain('dir="ltr"');
          expect(msg.html, `${lang}/${name} no rtl dir`).not.toContain('dir="rtl"');
        }

        if (lang !== "en") {
          const enMsg = enTemplates.get(name)!;
          expect(msg.subject, `${lang}/${name} localized subject`).not.toBe(enMsg.subject);
          expect(msg.text, `${lang}/${name} localized text`).not.toBe(enMsg.text);
        }
      }
    },
  );

  // Mutant: break default `"both"` bilingual mode by dropping either LTR or RTL block or the `OSRA · أسرة` footer.
  it("preserves bilingual EN+AR rendering when locale is 'both'", () => {
    for (const { name, msg } of renderAllTemplates("both")) {
      expect(msg.html, `both/${name} ltr`).toContain('dir="ltr"');
      expect(msg.html, `both/${name} rtl`).toContain('dir="rtl"');
      expect(msg.html, `both/${name} footer`).toContain("OSRA · أسرة");
      expect(msg.text, `both/${name} separator`).toContain("\n----\n");
      expect(msg.subject, `both/${name} bilingual subject`).toContain(" · ");
      expect(msg.text, `both/${name} non-Western digits`).not.toMatch(NON_WESTERN_DIGITS);
    }
  });

  // Mutant: add a link to `mfaRecoveredEmail` (ADR-0023) or `passwordChangedEmail` (#716).
  it.each([...SUPPORTED_EMAIL_LOCALES, "both"] as const)(
    "mfaRecoveredEmail and passwordChangedEmail carry no links in %s (ADR-0023 / #716)",
    (locale) => {
      for (const msg of [
        mfaRecoveredEmail("p@example.invalid", locale),
        passwordChangedEmail("p@example.invalid", locale),
      ]) {
        expect(msg.html).not.toContain("<a ");
        expect(msg.html).not.toMatch(/https?:\/\//);
        expect(msg.text).not.toMatch(/https?:\/\//);
      }
    },
  );

  // Mutant: emit FSI/PDI isolates in `childDeletedEmail` subject or leak English fallback names into non-EN locales.
  it.each(SUPPORTED_EMAIL_LOCALES)(
    "childDeletedEmail keeps subject isolate-free and localizes fallback names in %s",
    (lang) => {
      const named = childDeletedEmail("p@example.invalid", { childName: "Layla", actorName: "Nadia" }, lang);
      expect(named.subject).not.toMatch(/[\u2066-\u2069]/);
      expect(named.text).toContain("\u2068Layla\u2069");
      expect(named.html).toContain("<bdi>Layla</bdi>");

      const fallback = childDeletedEmail("p@example.invalid", { childName: "   ", actorName: "" }, lang);
      expect(fallback.subject).not.toMatch(/[\u2066-\u2069]/);
      if (lang !== "en") {
        expect(fallback.text).not.toContain("Your child");
        expect(fallback.text).not.toContain("The family owner");
      }
    },
  );

  // Mutant: drop LRI/PDI or <bdi> around coordinates / masked phone numbers in RTL locales (`ar`, `ur`).
  it.each(["ar", "ur"] as const)(
    "isolates coordinates and masked phone numbers as LTR inside RTL %s emails",
    (lang) => {
      const phone = phoneChangedEmail("p@example.invalid", { maskedNewPhone: "***45" }, lang);
      expect(phone.text).toContain("\u2066***45\u2069");
      expect(phone.html).toContain("<bdi>***45</bdi>");

      const sos = sosAlertEmail(
        "p@example.invalid",
        {
          childName: "Lina",
          triggeredAtIso: "2026-12-12T09:15:00.000Z",
          timeZone: "Asia/Dubai",
          location: { lat: 25.11, lng: 55.2 },
          link: LINK,
        },
        lang,
      );
      expect(sos.text).toContain("\u206625.11000, 55.20000\u2069");
      expect(sos.html).toContain("<bdi>25.11000, 55.20000</bdi>");
    },
  );

  // Mutant: skip HTML escaping in `interpolatePart` -> raw `<script>` or double-escaped `&amp;lt;` appears.
  it.each(SUPPORTED_EMAIL_LOCALES)("escapes hostile HTML without double-escaping across templates in %s", (lang) => {
    const hostile = '<script>x</script>&"<b>';
    const expectedEscaped = "&lt;script&gt;x&lt;/script&gt;&amp;&quot;&lt;b&gt;";
    const msgs = [
      inviteEmail("p@example.invalid", { inviterName: hostile, familyName: hostile, role: "guardian", link: LINK }, lang),
      digestEmail(
        "p@example.invalid",
        {
          familyName: hostile,
          days: 1,
          children: [{ ...SAMPLE_CHILD, displayName: hostile, topApps: [{ name: hostile, minutes: 5 }] }],
          link: LINK,
        },
        lang,
      ),
      sosAlertEmail(
        "p@example.invalid",
        { childName: hostile, triggeredAtIso: "2026-12-12T09:15:00.000Z", link: LINK },
        lang,
      ),
      childDeletedEmail("p@example.invalid", { childName: hostile, actorName: hostile }, lang),
    ];
    for (const msg of msgs) {
      expect(msg.html).toContain(expectedEscaped);
      expect(msg.html).not.toContain("<script>");
      expect(msg.html).not.toContain("&amp;lt;");
    }
  });

  // Mutant: ignore BCP-47 region subtags or accept unsupported locale codes.
  it("normalizes BCP-47 tags to supported email locales and falls back to 'both'", () => {
    expect(normalizeEmailLocale("en")).toBe("en");
    expect(normalizeEmailLocale("ar-AE")).toBe("ar");
    expect(normalizeEmailLocale("TR")).toBe("tr");
    expect(normalizeEmailLocale("ur_PK")).toBe("ur");
    expect(normalizeEmailLocale("id-ID")).toBe("id");
    expect(normalizeEmailLocale("ms-MY")).toBe("ms");
    expect(normalizeEmailLocale("fr-CA")).toBe("fr");
    expect(normalizeEmailLocale("both")).toBe("both");
    expect(normalizeEmailLocale("de-DE")).toBe("both");
    expect(normalizeEmailLocale("")).toBe("both");
    expect(normalizeEmailLocale(null)).toBe("both");
    expect(normalizeEmailLocale(undefined)).toBe("both");
  });
});
