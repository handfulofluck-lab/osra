import { readFileSync, readdirSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  DEFAULT_WHATSAPP_TEMPLATE_LANG,
  DEFAULT_WHATSAPP_TEMPLATE_NAME,
  buildWhatsAppAuthTemplatePayload,
  normalizeWhatsAppTemplateLang,
  normalizeWhatsAppTemplateName,
} from "../src/lib/otp/index.js";
import { LINK_CHALLENGE_TTL_MS, LOGIN_CHALLENGE_TTL_MS } from "../src/lib/phoneMfa.js";

/**
 * #1689 item 2: Pinned contract between the 7 ready-to-submit Meta/AWS WhatsApp Authentication
 * template definitions under `infra/whatsapp/templates/` and `buildWhatsAppAuthTemplatePayload()`
 * in `services/api/src/lib/otp/index.ts`.
 *
 * Mutants covered:
 * - M-1689-1: changing `en` template `language` to `"en_US"` (or any mismatch against the filename /
 *             `DEFAULT_WHATSAPP_TEMPLATE_LANG`) breaks the strict language-code assertion that
 *             prevents Meta error `132001` at send time.
 * - M-1689-2: changing `category` away from `"AUTHENTICATION"`, adding custom `BODY.text`, or
 *             removing the `OTP`/`COPY_CODE` button breaks the Meta AUTHENTICATION schema &
 *             runtime-payload alignment assertions.
 * - M-1689-3: setting `FOOTER.code_expiration_minutes` above `LOGIN_CHALLENGE_TTL_MS / 60_000` (5)
 *             breaks the conservative-TTL guard so login codes never over-promise expiry.
 * - M-1689-4: exceeding Meta's 25-character limit on `COPY_CODE` button `text` or drifting from
 *             the shipped Parent ARB `copyCode` label breaks the button-label & ARB-sync tests.
 */

const REPO_ROOT = resolve(import.meta.dirname, "../../..");
const TEMPLATES_DIR = resolve(REPO_ROOT, "infra/whatsapp/templates");
const PARENT_L10N_DIR = resolve(REPO_ROOT, "apps/parent-app/lib/l10n");
const LAUNCH_LOCALES = ["en", "ar", "fr", "id", "ms", "tr", "ur"] as const;
const META_COPY_CODE_TEXT_MAX_LEN = 25;

interface TemplateBodyComponent {
  type: "BODY";
  add_security_recommendation: boolean;
  text?: unknown;
  example?: unknown;
}

interface TemplateFooterComponent {
  type: "FOOTER";
  code_expiration_minutes: number;
  text?: unknown;
}

interface TemplateOtpButton {
  type: "OTP";
  otp_type: "COPY_CODE";
  text?: string;
}

interface TemplateButtonsComponent {
  type: "BUTTONS";
  buttons: TemplateOtpButton[];
}

interface WhatsAppAuthTemplateDef {
  name: string;
  language: string;
  category: string;
  components: Array<TemplateBodyComponent | TemplateFooterComponent | TemplateButtonsComponent>;
}

function loadTemplate(lang: string): WhatsAppAuthTemplateDef {
  const filePath = resolve(TEMPLATES_DIR, `${DEFAULT_WHATSAPP_TEMPLATE_NAME}.${lang}.json`);
  const raw = readFileSync(filePath, "utf8");
  expect(raw.charCodeAt(0)).not.toBe(0xfeff); // UTF-8 without BOM for `aws ... --template-definition fileb://`
  return JSON.parse(raw) as WhatsAppAuthTemplateDef;
}

describe("WhatsApp AUTHENTICATION template definitions (#1689 item 2)", () => {
  it("contains exactly the 7 launch locale template files matching DEFAULT_WHATSAPP_TEMPLATE_NAME", () => {
    const files = readdirSync(TEMPLATES_DIR).sort();
    const expected = LAUNCH_LOCALES.map((lang) => `${DEFAULT_WHATSAPP_TEMPLATE_NAME}.${lang}.json`).sort();
    expect(files).toEqual(expected);
    expect(LAUNCH_LOCALES).toContain(DEFAULT_WHATSAPP_TEMPLATE_LANG);
  });

  it("matches Meta AUTHENTICATION COPY_CODE schema, conservative TTL, and buildWhatsAppAuthTemplatePayload contract for all 7 locales", () => {
    const loginTtlMin = LOGIN_CHALLENGE_TTL_MS / 60_000;
    const linkTtlMin = LINK_CHALLENGE_TTL_MS / 60_000;
    expect(loginTtlMin).toBeLessThanOrEqual(linkTtlMin);

    for (const lang of LAUNCH_LOCALES) {
      const def = loadTemplate(lang);

      // Name & strict language code match runtime normalizers and defaults.
      expect(def.name).toBe(DEFAULT_WHATSAPP_TEMPLATE_NAME);
      expect(normalizeWhatsAppTemplateName(def.name)).toBe(DEFAULT_WHATSAPP_TEMPLATE_NAME);
      expect(def.language).toBe(lang);
      expect(normalizeWhatsAppTemplateLang(def.language)).toBe(lang);
      expect(def.category).toBe("AUTHENTICATION");

      // Exact component order and count: BODY, FOOTER, BUTTONS.
      expect(def.components).toHaveLength(3);
      const body = def.components[0] as TemplateBodyComponent;
      const footer = def.components[1] as TemplateFooterComponent;
      const buttonsComp = def.components[2] as TemplateButtonsComponent;

      // Meta rejects custom BODY.text / example on AUTHENTICATION templates.
      expect(body).toEqual({ type: "BODY", add_security_recommendation: true });
      expect(body.text).toBeUndefined();
      expect(body.example).toBeUndefined();

      // Footer expiry is an integer in Meta's 1..90 range and never exceeds the stricter login TTL.
      expect(footer).toEqual({ type: "FOOTER", code_expiration_minutes: loginTtlMin });
      expect(Number.isInteger(footer.code_expiration_minutes)).toBe(true);
      expect(footer.code_expiration_minutes).toBeGreaterThanOrEqual(1);
      expect(footer.code_expiration_minutes).toBeLessThanOrEqual(90);
      expect(footer.code_expiration_minutes).toBeLessThanOrEqual(loginTtlMin);
      expect(footer.text).toBeUndefined();

      // Exactly one OTP COPY_CODE button with a localized label <= 25 chars matching Parent ARB `copyCode`.
      expect(buttonsComp.type).toBe("BUTTONS");
      expect(buttonsComp.buttons).toHaveLength(1);
      const btn = buttonsComp.buttons[0];
      expect(btn.type).toBe("OTP");
      expect(btn.otp_type).toBe("COPY_CODE");
      expect(typeof btn.text).toBe("string");
      expect(btn.text!.trim().length).toBeGreaterThan(0);
      expect(btn.text!.length).toBeLessThanOrEqual(META_COPY_CODE_TEXT_MAX_LEN);

      const arb = JSON.parse(
        readFileSync(resolve(PARENT_L10N_DIR, `app_${lang}.arb`), "utf8"),
      ) as Record<string, unknown>;
      expect(btn.text).toBe(arb.copyCode);

      // Runtime payload alignment: buildWhatsAppAuthTemplatePayload sends the exact name, language,
      // 1 body text parameter, and 1 button (index "0", sub_type "url") text parameter.
      const runtime = buildWhatsAppAuthTemplatePayload({
        to: "+971501234567",
        code: "482910",
        templateName: def.name,
        templateLanguage: def.language,
      }) as {
        template: {
          name: string;
          language: { code: string };
          components: Array<{
            type: string;
            sub_type?: string;
            index?: string;
            parameters: Array<{ type: string; text: string }>;
          }>;
        };
      };

      expect(runtime.template.name).toBe(def.name);
      expect(runtime.template.language.code).toBe(def.language);
      expect(runtime.template.components).toEqual([
        { type: "body", parameters: [{ type: "text", text: "482910" }] },
        { type: "button", sub_type: "url", index: "0", parameters: [{ type: "text", text: "482910" }] },
      ]);
    }
  });
});
