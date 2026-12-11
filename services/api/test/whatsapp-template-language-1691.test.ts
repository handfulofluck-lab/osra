import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import argon2 from "argon2";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

const fakeRedisStore = new Map<string, string>();
const fakeRedisSets = new Map<string, Set<string>>();

const fakeRedis = {
  get: vi.fn(async (key: string) => fakeRedisStore.get(key) ?? null),
  set: vi.fn(async (key: string, value: string, ...args: unknown[]) => {
    const hasNx = args.includes("NX");
    if (hasNx && fakeRedisStore.has(key)) return null;
    fakeRedisStore.set(key, value);
    return "OK";
  }),
  incr: vi.fn(async (key: string) => {
    const next = Number(fakeRedisStore.get(key) ?? "0") + 1;
    fakeRedisStore.set(key, String(next));
    return next;
  }),
  incrby: vi.fn(async (key: string, delta: number) => {
    const next = Number(fakeRedisStore.get(key) ?? "0") + delta;
    fakeRedisStore.set(key, String(next));
    return next;
  }),
  expire: vi.fn(async () => 1),
  del: vi.fn(async (key: string) => (fakeRedisStore.delete(key) ? 1 : 0)),
  sadd: vi.fn(async (key: string, member: string) => {
    const s = fakeRedisSets.get(key) ?? new Set<string>();
    s.add(member);
    fakeRedisSets.set(key, s);
    return 1;
  }),
  smembers: vi.fn(async (key: string) => [...(fakeRedisSets.get(key) ?? new Set<string>())]),
  srem: vi.fn(async (key: string, member: string) => {
    const s = fakeRedisSets.get(key);
    return s?.delete(member) ? 1 : 0;
  }),
  eval: vi.fn(async (_script: string, _numKeys: number, key: string) => {
    const v = fakeRedisStore.get(key) ?? null;
    if (v !== null) fakeRedisStore.delete(key);
    return v;
  }),
  publish: vi.fn(async () => 1),
};

vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/redis.js", () => ({
  getRedis: () => fakeRedis,
  publishJson: vi.fn(async () => undefined),
  getJson: vi.fn(async (key: string) => {
    const raw = fakeRedisStore.get(key);
    return raw ? JSON.parse(raw) : null;
  }),
  setJson: vi.fn(async (key: string, obj: unknown) => {
    fakeRedisStore.set(key, JSON.stringify(obj));
  }),
  setJsonNx: vi.fn(async (key: string, obj: unknown) => {
    if (fakeRedisStore.has(key)) return false;
    fakeRedisStore.set(key, JSON.stringify(obj));
    return true;
  }),
}));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

import { authRoutes } from "../src/routes/auth.js";
import {
  AwsWhatsAppOtpSender,
  DisabledWhatsAppOtpSender,
  WHATSAPP_APP_TEMPLATE_LANGS,
  getOtpSender,
  parseWhatsAppTemplateLangs,
  primaryLanguageOf,
  resolveWhatsAppTemplateLanguage,
  setOtpSender,
  type OtpChannel,
  type OtpMessage,
  type OtpResult,
  type OtpSender,
} from "../src/lib/otp/index.js";
import { resetPhoneMfaFallbackState } from "../src/lib/phoneMfa.js";
import { setSmsSender } from "../src/lib/sms/index.js";

/**
 * #1691: the WhatsApp sign-in code template language follows the parent's app language
 * (en, ar, fr, id, ms, tr, ur); `WHATSAPP_TEMPLATE_LANG` is the fallback only, and a language is used
 * only when `WHATSAPP_TEMPLATE_LANGS` lists it (Meta refuses a send in a language it has not approved).
 *
 * Mutants covered:
 * - M-L1: sender ignores `message.locale` (always the fallback) -> every per-language row fails.
 * - M-L2: sender uses the locale without checking the enabled list -> the "not enabled" row fails.
 * - M-L3: an unknown locale reaches Meta as-is -> the unknown-locale rows fail.
 * - M-L4: an invalid `WHATSAPP_TEMPLATE_LANGS` is accepted -> the fail-closed row fails.
 * - M-L5: routes stop passing the language (header or stored consent language) -> the route rows fail.
 */

const ALL = [...WHATSAPP_APP_TEMPLATE_LANGS];

function captureSender(options: { fallback?: string; enabled?: string[] } = {}) {
  const languages: string[] = [];
  const sender = new AwsWhatsAppOtpSender(
    async (input) => {
      const payload = JSON.parse(new TextDecoder().decode(input.message)) as {
        template: { name: string; language: { code: string } };
      };
      languages.push(payload.template.language.code);
      return { messageId: "wamid.test" };
    },
    {
      originationPhoneNumberId: "phone-number-id-test",
      templateLanguage: options.fallback,
      templateLanguages: options.enabled ?? ALL,
    },
  );
  return { sender, languages };
}

async function languageFor(locale: string | null | undefined, options: { fallback?: string; enabled?: string[] } = {}) {
  const { sender, languages } = captureSender(options);
  const res = await sender.sendOtp({ to: "+971501234567", code: "482917", purpose: "login", locale });
  expect(res.status).toBe("accepted");
  expect(languages).toHaveLength(1);
  return languages[0];
}

describe("WhatsApp template language per parent (#1691)", () => {
  beforeEach(() => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    vi.spyOn(console, "warn").mockImplementation(() => undefined);
  });
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it("ships exactly the seven app languages as template languages", () => {
    expect(ALL).toEqual(["en", "ar", "fr", "id", "ms", "tr", "ur"]);
  });

  it.each(ALL)("sends the %s template to a parent whose app language is %s", async (lang) => {
    expect(await languageFor(lang)).toBe(lang);
  });

  it.each([
    ["ar-AE", "ar"],
    ["fr_FR", "fr"],
    ["ID", "id"],
    ["ms-MY", "ms"],
    ["tr-TR", "tr"],
    ["ur-PK", "ur"],
    ["en-GB", "en"],
    ["ar-AE,ar;q=0.9,en;q=0.8", "ar"],
  ])("reads the language from the tag %s", async (tag, expected) => {
    expect(await languageFor(tag, { fallback: "tr" })).toBe(expected);
  });

  it.each([["de"], ["zh-Hans-CN"], ["xx"], [""], ["not a locale"], ["*"], [null], [undefined]])(
    "falls back to English for the unknown or missing locale %j",
    async (locale) => {
      expect(await languageFor(locale)).toBe("en");
    },
  );

  it("uses WHATSAPP_TEMPLATE_LANG as the fallback only", async () => {
    // Unknown language: the configured fallback, not English.
    expect(await languageFor("de", { fallback: "ar" })).toBe("ar");
    expect(await languageFor("de", { fallback: "en_US" })).toBe("en_US");
    // Known and enabled language: the parent's own language wins over the fallback.
    expect(await languageFor("fr", { fallback: "ar" })).toBe("fr");
  });

  it("never sends a language that is not enabled, so an unapproved template cannot block a sign-in", async () => {
    expect(await languageFor("ur", { enabled: ["en", "ar"] })).toBe("en");
    expect(await languageFor("ar", { enabled: ["en", "ar"] })).toBe("ar");
    // No list at all is today's behaviour: one language for everyone.
    expect(await languageFor("ar", { enabled: [] })).toBe("en");
    expect(await languageFor("ar", { enabled: [], fallback: "fr" })).toBe("fr");
  });

  it("parses WHATSAPP_TEMPLATE_LANGS strictly", () => {
    expect([...(parseWhatsAppTemplateLangs(undefined) ?? ["x"])]).toEqual([]);
    expect([...(parseWhatsAppTemplateLangs("") ?? ["x"])]).toEqual([]);
    expect([...(parseWhatsAppTemplateLangs(" en , ar,fr,") ?? [])]).toEqual(["en", "ar", "fr"]);
    expect([...(parseWhatsAppTemplateLangs(ALL.join(",")) ?? [])]).toEqual(ALL);
    expect(parseWhatsAppTemplateLangs("en,de")).toBeNull();
    expect(parseWhatsAppTemplateLangs("EN")).toBeNull();
    expect(parseWhatsAppTemplateLangs("en_US")).toBeNull();
    expect(parseWhatsAppTemplateLangs("en;ar")).toBeNull();
  });

  it("resolves and parses language tags without throwing on odd input", () => {
    expect(primaryLanguageOf("ar-AE")).toBe("ar");
    expect(primaryLanguageOf(" fr ")).toBe("fr");
    expect(primaryLanguageOf("*, tr;q=0.5")).toBe("tr");
    expect(primaryLanguageOf("x".repeat(300))).toBeNull();
    expect(primaryLanguageOf(42)).toBeNull();
    expect(primaryLanguageOf("../../etc")).toBeNull();
    expect(resolveWhatsAppTemplateLanguage({}, new Set(ALL), "en")).toBe("en");
  });

  it("builds the real sender from the environment: list enabled, fallback kept, invalid list disabled", () => {
    const base = {
      OTP_CHANNEL: "whatsapp",
      WHATSAPP_PROVIDER: "aws",
      AWS_WHATSAPP_REGION: "eu-north-1",
      WHATSAPP_ORIGINATION_PHONE_NUMBER_ID: "phone-number-id-test",
    } as NodeJS.ProcessEnv;
    expect(getOtpSender({ ...base, WHATSAPP_TEMPLATE_LANGS: ALL.join(",") })).toBeInstanceOf(AwsWhatsAppOtpSender);
    expect(getOtpSender({ ...base })).toBeInstanceOf(AwsWhatsAppOtpSender);
    expect(getOtpSender({ ...base, WHATSAPP_TEMPLATE_LANGS: "en,klingon" })).toBeInstanceOf(DisabledWhatsAppOtpSender);
    expect(getOtpSender({ ...base, WHATSAPP_TEMPLATE_LANGS: "en_US" })).toBeInstanceOf(DisabledWhatsAppOtpSender);
  });
});

class CaptureOtpSender implements OtpSender {
  readonly name = "capture";
  sent: OtpMessage[] = [];
  constructor(readonly channel: OtpChannel = "whatsapp") {}
  async sendOtp(message: OtpMessage): Promise<OtpResult> {
    this.sent.push(message);
    return { status: "accepted", messageId: "wamid.capture" };
  }
}

describe("Auth routes pass the parent's language to the WhatsApp sender (#1691)", () => {
  let passwordHash: string;
  let parentRow: Record<string, unknown>;

  beforeEach(async () => {
    resetPrismaMock();
    resetPhoneMfaFallbackState();
    fakeRedisStore.clear();
    fakeRedisSets.clear();
    passwordHash = await argon2.hash("CorrectHorseBatteryStaple1!");
    parentRow = {
      id: "parent-lang-1",
      familyId: "fam-lang-1",
      email: "lang-parent@example.test",
      passwordHash,
      displayName: "Lang Parent",
      role: "owner",
      mfaEnabled: false,
      mfaSecret: null,
      mfaSmsEnabled: false,
      phoneNumber: null,
      phoneVerifiedAt: null,
      sessionVersion: 1,
    };
    prismaMock.parent.findUnique.mockImplementation(async () => ({ ...parentRow }));
    prismaMock.phoneVerificationChallenge.create.mockImplementation(async ({ data }: { data: unknown }) => data);
    prismaMock.phoneVerificationChallenge.updateMany.mockResolvedValue({ count: 0 });
    prismaMock.child.findMany.mockResolvedValue([]);
    prismaMock.mfaResetRequest.findMany.mockResolvedValue([]);
    prismaMock.mfaResetRequest.updateMany.mockResolvedValue({ count: 0 });
    prismaMock.parentConsentEvent.findFirst.mockResolvedValue(null);
  });

  afterEach(() => {
    setOtpSender(null);
    setSmsSender(null);
  });

  async function startPhone(headers: Record<string, string> = {}) {
    const app = await buildApp(authRoutes, "/v1/auth");
    const res = await app.inject({
      method: "POST",
      url: "/v1/auth/phone/start",
      headers: { ...authHeader(app, "fam-lang-1", "parent-lang-1"), ...headers },
      payload: { phoneNumber: "+971501234567" },
    });
    await app.close();
    return res;
  }

  async function login(headers: Record<string, string> = {}) {
    parentRow.mfaEnabled = true;
    parentRow.mfaSmsEnabled = true;
    parentRow.phoneNumber = "+971501234567";
    parentRow.phoneVerifiedAt = new Date();
    const app = await buildApp(authRoutes, "/v1/auth");
    const res = await app.inject({
      method: "POST",
      url: "/v1/auth/login",
      headers,
      payload: { email: parentRow.email, password: "CorrectHorseBatteryStaple1!" },
    });
    await app.close();
    return res;
  }

  it.each(ALL)("POST /phone/start passes Accept-Language %s to the sender", async (lang) => {
    const wa = new CaptureOtpSender();
    setOtpSender(wa);
    const res = await startPhone({ "accept-language": lang });
    expect(res.statusCode).toBe(200);
    expect(wa.sent).toHaveLength(1);
    expect(wa.sent[0].locale).toBe(lang);
    expect(prismaMock.parentConsentEvent.findFirst).not.toHaveBeenCalled();
  });

  it.each(ALL)("POST /login passes Accept-Language %s to the sender", async (lang) => {
    const wa = new CaptureOtpSender();
    setOtpSender(wa);
    const res = await login({ "accept-language": `${lang}-XX` });
    expect(res.statusCode).toBe(401);
    expect(res.json().error).toBe("mfa_sms_required");
    expect(wa.sent).toHaveLength(1);
    expect(wa.sent[0]).toMatchObject({ purpose: "login", locale: lang });
  });

  it("uses the language stored with the newest consent record when the app sends no Accept-Language", async () => {
    prismaMock.parentConsentEvent.findFirst.mockResolvedValue({ locale: "ar" });
    const wa = new CaptureOtpSender();
    setOtpSender(wa);
    expect((await startPhone()).statusCode).toBe(200);
    expect(wa.sent[0].locale).toBe("ar");
    expect(prismaMock.parentConsentEvent.findFirst).toHaveBeenCalledWith({
      where: { parentId: "parent-lang-1" },
      orderBy: { createdAt: "desc" },
      select: { locale: true },
    });
    expect((await login()).statusCode).toBe(401);
    expect(wa.sent[1]).toMatchObject({ purpose: "login", locale: "ar" });
  });

  it("still sends, with no language, when nothing is known or the lookup fails", async () => {
    const wa = new CaptureOtpSender();
    setOtpSender(wa);
    expect((await startPhone()).statusCode).toBe(200);
    expect(wa.sent[0].locale).toBeNull();
    prismaMock.parentConsentEvent.findFirst.mockRejectedValue(new Error("db down"));
    expect((await login({ "accept-language": "???" })).statusCode).toBe(401);
    expect(wa.sent).toHaveLength(2);
    expect(wa.sent[1].locale).toBeNull();
  });

  it("does not read the consent record on the SMS channel", async () => {
    const sms = new CaptureOtpSender("sms");
    setOtpSender(sms);
    expect((await startPhone()).statusCode).toBe(200);
    expect(sms.sent[0].locale).toBeNull();
    expect(prismaMock.parentConsentEvent.findFirst).not.toHaveBeenCalled();
  });

  it("end to end: an Arabic parent's request reaches Meta with the Arabic template, an unknown one with English", async () => {
    const { sender, languages } = captureSender();
    setOtpSender(sender);
    expect((await startPhone({ "accept-language": "ar-AE" })).statusCode).toBe(200);
    fakeRedisStore.clear();
    expect((await startPhone({ "accept-language": "de-DE" })).statusCode).toBe(200);
    expect(languages).toEqual(["ar", "en"]);
  });
});
