import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { consentCopyRoutes } from "../src/routes/consentCopy.js";
import { aiImprovementVisible, consentCopyFor } from "../src/lib/consentCopy.js";
import { buildApp } from "./helpers.js";

/**
 * ADR-0059 D3 / #846 part A: `GET /v1/consent-copy?locale=` is the one place the sign-up wording lives.
 *
 * The two texts below are pinned literals, the same way the Arabic ARB pins are: counsel's A1 English and
 * the Arabic Language Bureau's line from #846 (comment 6923432616), byte for byte, with the two Arabic
 * URLs the Bureau's labels point at. If a later edit changes either text, the hash changes with it — and
 * that is correct, because a changed text is a new `textVersion`, not a silent edit.
 */
const ENGLISH_BOX =
  "I am an adult and the parent, legal guardian or other person legally allowed to care for each child I add to OSRA. I accept the OSRA [Terms of Use](https://osratech.com/terms) and I have read the [Privacy Policy](https://osratech.com/privacy).";

const ARABIC_BOX =
  "أُقرّ بأنني بلغت سن الرشد، وبأنني أحد والدَي كل طفل أضيفه إلى تطبيق أسرة أو وصيّه القانوني أو شخص آخر مخوّل قانونًا برعايته. وأقبل [شروط استخدام تطبيق أسرة](https://osratech.com/terms)، وقد قرأت [سياسة الخصوصية](https://osratech.com/privacy).";

/** ADR-0059 box 2, the legal pack's sign-up variant (#1305 F1), pinned the same way. */
const AI_IMPROVEMENT_BOX =
  "Help make OSRA's safety alerts better. OSRA may keep short parts of your children's chats, at most 240 characters each, with names and other personal details replaced, for up to 24 months, to train OSRA's own safety model. The parts kept are still personal data. We keep only lines your children wrote, never what friends wrote, and never anything sexual, any image, voice note or video. We use nothing from before today. This is optional. Saying no changes nothing else in OSRA. You can switch it off at any time in Settings, and we then delete what we kept within 30 days.";

const AI_IMPROVEMENT_BOX_AR =
  "المساعدة في تحسين تنبيهات السلامة. قد يحتفظ تطبيق أسرة بأجزاء قصيرة من محادثات أطفالك، لا يتجاوز كل جزء منها 240 حرفًا، بعد استبدال الأسماء وغيرها من البيانات الشخصية فيها، لمدة تصل إلى 24 شهرًا، لتدريب نموذج السلامة الخاص بتطبيق أسرة. وتظل الأجزاء المحفوظة بيانات شخصية. ولا نحتفظ إلا بالأسطر التي كتبها أطفالك أنفسهم، ولا نحتفظ أبدًا بما كتبه أصدقاؤهم، ولا بأي محتوى جنسي أو صورة أو رسالة صوتية أو فيديو. ولا نستخدم شيئًا يعود إلى ما قبل اليوم. هذا اختياري، ورفضك لا يغيّر أي شيء آخر في تطبيق أسرة. ويمكنك إيقافه في أي وقت من «الإعدادات»، وعندها نحذف ما احتفظنا به خلال 30 يومًا.";

const sha256 = (text: string) => createHash("sha256").update(text, "utf8").digest("hex");

describe("GET /v1/consent-copy", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;

  beforeAll(async () => {
    app = await buildApp(consentCopyRoutes, "/v1");
  });

  it("serves box 1 in English with no session, at the version counsel issued", async () => {
    const res = await app.inject({ method: "GET", url: "/v1/consent-copy?locale=en" });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.textVersion).toBe("signup-v1");
    expect(body.locale).toBe("en");
    expect(body.purposes).toHaveLength(1);
    const [box] = body.purposes;
    expect(box).toMatchObject({
      key: "terms_privacy",
      required: true,
      text: ENGLISH_BOX,
      textHash: sha256(ENGLISH_BOX),
      links: { terms: "https://osratech.com/terms", privacy: "https://osratech.com/privacy" },
    });
    // The app renders the links as buttons, so the markdown has to carry both URLs.
    expect(box.text).toContain("[Terms of Use](https://osratech.com/terms)");
    expect(box.text).toContain("[Privacy Policy](https://osratech.com/privacy)");
    // Configuring it as a cacheable body would serve a stale version after a `textVersion` bump.
    expect(res.headers["cache-control"]).toBe("no-store");
  });

  it("serves the Bureau's Arabic byte for byte, with the pages we actually publish", async () => {
    const res = await app.inject({ method: "GET", url: "/v1/consent-copy?locale=ar" });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.locale).toBe("ar");
    const [box] = body.purposes;
    expect(box.text).toBe(ARABIC_BOX);
    expect(box.textHash).toBe(sha256(ARABIC_BOX));
    // The Bureau (17 Nov): until the lawyer clears the Arabic pages, the Arabic copy links to the
    // English ones, and this row is what makes "we publish that page" a fact rather than an intention.
    expect(box.links).toEqual({ terms: "https://osratech.com/terms", privacy: "https://osratech.com/privacy" });
    // The Bureau's instruction: copy byte for byte, "no hidden direction marks".
    expect(/[‎‏؜]/.test(box.text)).toBe(false);
  });

  it("every link in the served copy points at a page we publish", () => {
    // The Arabic Language Bureau (17 Nov): `ar.links` pointed at /ar/terms and /ar/privacy, and neither
    // page exists — an Arabic parent tapping a link while being asked to accept would land on nothing.
    // This row reads the site tree, so a link to a page we do not ship fails here rather than on a phone.
    const urls: string[] = [];
    for (const locale of ["ar", "en"] as const) {
      const copy = consentCopyFor(locale);
      const purpose = copy.purposes[0];
      // The links object is what the app's buttons open; the markdown targets are what it renders them from.
      urls.push(purpose.links.terms, purpose.links.privacy);
      for (const match of purpose.text.matchAll(/\]\(([^)]+)\)/g)) urls.push(match[1]);
    }
    expect(urls).toHaveLength(8);
    for (const url of urls) {
      const path = new URL(url).pathname.replace(/^\/|\/$/g, "");
      const page = fileURLToPath(new URL(`../../../site/${path}/index.html`, import.meta.url));
      expect(existsSync(page), `${url} must be a page we publish (looked for site/${path}/index.html)`).toBe(true);
    }
  });

  it("falls back to English for a locale it does not serve, and says which one it served", async () => {
    for (const locale of ["fr", "ur", ""]) {
      const res = await app.inject({ method: "GET", url: `/v1/consent-copy?locale=${locale}` });
      expect(res.statusCode).toBe(200);
      expect(res.json().locale).toBe("en");
      expect(res.json().purposes[0].text).toBe(ENGLISH_BOX);
    }
  });

  it("serves English when the locale is missing altogether", async () => {
    const res = await app.inject({ method: "GET", url: "/v1/consent-copy" });
    expect(res.statusCode).toBe(200);
    expect(res.json().locale).toBe("en");
  });

  it("offers only the one purpose the amendment kept", async () => {
    const body = (await app.inject({ method: "GET", url: "/v1/consent-copy?locale=en" })).json();
    const keys = body.purposes.map((purpose: { key: string }) => purpose.key);
    // The marketing purpose was removed and the training one is parked (ADR-0059 amendment, A2/A8):
    // a copy that offered them would describe choices the server refuses.
    expect(keys).toEqual(["terms_privacy"]);
    expect(JSON.stringify(body)).not.toContain("marketing");
    expect(JSON.stringify(body)).not.toContain("ai_improvement");
  });

  it("answers a locale header case-insensitively and never with a raw error", async () => {
    for (const locale of ["AR", "ar-EG", "ar_SA"]) {
      const res = await app.inject({ method: "GET", url: `/v1/consent-copy?locale=${locale}` });
      expect(res.statusCode).toBe(200);
      expect(res.json().locale).toBe("ar");
    }
  });
});

describe("the retired AI box (#1373)", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
  });

  it("the Approval 2 switch is off unless it says exactly true", () => {
    expect(aiImprovementVisible({})).toBe(false);
    for (const value of ["", "0", "1", "false", "yes", "on"]) {
      expect(aiImprovementVisible({ CONSENT_AI_IMPROVEMENT_VISIBLE: value }), value).toBe(false);
    }
    for (const value of ["true", "TRUE", " true "]) {
      expect(aiImprovementVisible({ CONSENT_AI_IMPROVEMENT_VISIBLE: value }), value).toBe(true);
    }
  });

  // Mutant: serve the short text again while the switch is on.
  it.each(["true", "false"])("the sign-up copy never offers it (switch %s)", async (value) => {
    vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", value);
    const app = await buildApp(consentCopyRoutes, "/v1");
    for (const locale of ["en", "ar"]) {
      const body = (await app.inject({ method: "GET", url: `/v1/consent-copy?locale=${locale}` })).json();
      expect(body.purposes.map((purpose: { key: string }) => purpose.key)).toEqual(["terms_privacy"]);
    }
    await app.close();
  });

  // The proof of a withdrawal names the text the parent once accepted, so both stay pinned byte for byte.
  it("keeps the exact old texts for a withdrawal", () => {
    for (const [locale, text] of [["en", AI_IMPROVEMENT_BOX], ["ar", AI_IMPROVEMENT_BOX_AR]] as const) {
      expect(consentCopyFor(locale, {}, true).purposes[1]).toEqual({
        key: "ai_improvement", required: false, locale, text, textHash: sha256(text),
      });
    }
  });
});
