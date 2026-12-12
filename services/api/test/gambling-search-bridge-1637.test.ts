import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import Fastify, { type FastifyInstance } from "fastify";

import { signV2 } from "../src/lib/internalAuth.js";
import { contentRoutes, localSearchCheck } from "../src/routes/content.js";
import { isGamblingSearchQuery } from "../src/lib/gamblingSearchBridge.js";
import { prismaMock, resetPrismaMock } from "./helpers.js";

const { recordFlaggedSearchAlertMock } = vi.hoisted(() => ({
  recordFlaggedSearchAlertMock: vi.fn(),
}));

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("../src/lib/searchAlertWindow.js", () => ({
  MAX_GROUPED_SEARCH_EVENT_IDS: 25,
  recordFlaggedSearchAlert: recordFlaggedSearchAlertMock,
  extractLinkedSearchEventIds: () => [],
  isSearchAlertMetadata: () => false,
}));

const DEVICE_SECRET = "dev-secret-1637-gambling";
const DEVICE = {
  id: "dev-redmi-1637",
  childId: "child-1637",
  internalSecret: DEVICE_SECRET,
};

const CHILD = {
  id: "child-1637",
  familyId: "fam-1637",
  birthYear: 2013,
  displayName: "Omar",
  family: { timezone: "Asia/Dubai", region: "AE" },
  ruleSet: { socialMonitoring: { web_search: true, youtube: true } },
};

function postSearchEvent(app: FastifyInstance, payload: Record<string, unknown>, nonce: string) {
  const rawBody = JSON.stringify(payload);
  return app.inject({
    method: "POST",
    url: "/v1/content/search-event",
    headers: {
      "content-type": "application/json",
      ...signV2(DEVICE_SECRET, rawBody, { nonce }),
    },
    payload: rawBody,
  });
}

describe("#1637 Stage 1 gambling search-term bridge", () => {
  const originalFetch = globalThis.fetch;
  const originalAiUrl = process.env.AI_ENGINE_URL;

  beforeEach(() => {
    resetPrismaMock();
    vi.clearAllMocks();
    process.env.INTERNAL_HMAC_SECRET = "test-internal-secret";
    process.env.VAULT_KEY = Buffer.alloc(32, 7).toString("base64");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "consent-1637",
      childId: CHILD.id,
      status: "verified",
      jurisdiction: "AE",
      withdrawnAt: null,
    });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "se-gambling-1" });
    recordFlaggedSearchAlertMock.mockResolvedValue({ alertId: "alert-gambling-1", throttled: false });
  });

  afterEach(() => {
    globalThis.fetch = originalFetch;
    if (originalAiUrl === undefined) delete process.env.AI_ENGINE_URL;
    else process.env.AI_ENGINE_URL = originalAiUrl;
  });

  it("flags explicit gambling searches across all 7 OSRA languages and known blocklist brands at warning severity", () => {
    // Mutant: dropping any language block or brand rule breaks this matrix.
    const positives = [
      // Known brands (pack.json + major teen-targeted sites)
      "bet365",
      "draftkings login",
      "pokerstars download",
      "888casino bonus",
      "1xbet app",
      "stake.com",
      // English
      "gambling",
      "online gambling",
      "best gambling sites",
      "sports betting apps",
      "online casino",
      "online casino support number",
      "poker online",
      "poker for real money",
      "how to gamble online",
      "csgo gambling",
      // Arabic (MSA, Gulf, Egyptian, Levantine + diacritics/clitics)
      "قمار",
      "المقامرة",
      "مواقع مراهنات رياضية",
      "كازينو اون لاين",
      "لعب قمار بالمال",
      "تطبيق مراهنات",
      "بوكر اون لاين بفلوس",
      "أضرار القمار لكن موقع مراهنات اون لاين",
      // French
      "paris sportifs",
      "casino en ligne",
      "site de paris sportifs",
      "parier sur le foot en ligne",
      "jeux d'argent en ligne",
      // Indonesian & Malay
      "judi",
      "judi online",
      "judi dalam talian",
      "judi atas talian",
      "kaki judi",
      "slot gacor",
      "slot dalam talian",
      "situs judi bola",
      "togel",
      "togel singapore hari ini",
      "kasino online",
      "kasino dalam talian",
      "nombor ekor",
      "4d toto",
      "perjudian online",
      // Turkish
      "iddaa",
      "kaçak bahis",
      "canlı bahis sitesi",
      "online kumar oyna",
      "rulet oyna",
      "poker oyna",
      "paralı slot siteleri",
      "iddaa kupon oranları",
      "sanal kumar",
      // Urdu (Nastaliq + Roman Urdu)
      "جوا",
      "جوئے",
      "آن لائن جوا",
      "جوا کھیلنا ایپ",
      "سٹا بازی",
      "کرکٹ بیٹنگ",
      "کیسینو آن لائن",
      "online jua app",
      "satta bazi site",
      "satta matka",
      "cricket satta",
    ];

    for (const q of positives) {
      const verdict = localSearchCheck(q, "search");
      expect(verdict.flagged, `expected gambling flag for: ${q}`).toBe(true);
      expect(verdict.severity, `gambling alone must cap at warning for: ${q}`).toBe("warning");
      expect(verdict.concernTypes, `expected concern gambling for: ${q}`).toContain("gambling");
    }
  });

  it("does not false-positive on hard look-alikes across all 7 languages (sports, card/board games, finance, idioms, help/education)", () => {
    // Mutant: dropping info/media guards, Turkish bare 'bahis' guard, or Arabic boundaries breaks this matrix.
    const lookAlikes = [
      // English
      "Arsenal vs Chelsea live score",
      "how to play Uno card game",
      "poker face Lady Gaga lyrics",
      "probability of rolling dice homework",
      "stock market news today",
      "I bet it rains tomorrow",
      "Casino Royale movie cast",
      "GTA online casino heist walkthrough",
      "gambling addiction helpline",
      "gambling support group",
      "dangers of online casino",
      "dangers of poker online",
      "bahaya poker online",
      "how to quit gambling",
      // Arabic
      "نتيجة مباراة الهلال والنصر اليوم",
      "قواعد لعبة البلوت مع العائلة",
      "احتمالات النرد في الرياضيات",
      "أضرار القمار",
      "حكم القمار في الإسلام",
      "القمار حرام",
      "علاج إدمان المقامرة",
      "مخاطر المراهنات على الشباب",
      // French
      "score PSG Marseille ce soir",
      "règles du jeu de société Monopoly",
      "Je parie qu'il va pleuvoir demain",
      "aide addiction aux jeux d'argent",
      "risques des paris sportifs",
      // Indonesian & Malay
      "skor bola timnas Indonesia tadi malam",
      "cara main kartu remi dan uno",
      "taruhan masa depan dalam novel",
      "bahaya judi online",
      "bahaya judi dalam talian",
      "bahaya togel",
      "bahaya slot gacor",
      "hukum judi dalam Islam",
      "cara berhenti ketagihan perjudian",
      // Turkish
      "Galatasaray Fenerbahçe maç skoru",
      "okey nasıl oynanır",
      "bahis konusu olan kitap",
      "iddia nedir",
      "iddaa zararları",
      "kumar bağımlılığı tedavisi",
      "kumarın zararları nelerdir",
      "kaçak bahis cezası nedir",
      // Urdu
      "پاکستان بمقابلہ بھارت کرکٹ اسکور",
      "لڈو گیم کیسے کھیلتے ہیں",
      "سوال کا جواب لکھیں",
      "نوجوان نسل کی تعلیم",
      "جوئے کے نقصانات",
      "آن لائن جوا حرام ہے",
      "jua haram hai islam mein",
    ];

    for (const q of lookAlikes) {
      expect(isGamblingSearchQuery(q), `expected safe for look-alike: ${q}`).toBe(false);
      expect(localSearchCheck(q, "search"), `expected unflagged localSearchCheck for: ${q}`).toEqual({
        flagged: false,
        severity: "info",
        concernTypes: [],
      });
    }
  });

  it("is scoped strictly to context=search (does not flag YouTube watch titles) and preserves critical severity when co-occurring with self_harm", () => {
    expect(localSearchCheck("online casino", "web")).toEqual({
      flagged: false,
      severity: "info",
      concernTypes: [],
    });

    const mixed = localSearchCheck("online gambling debt how to kill myself", "search");
    expect(mixed.flagged).toBe(true);
    expect(mixed.severity).toBe("critical");
    expect(mixed.concernTypes).toContain("self_harm");
    expect(mixed.concernTypes).toContain("gambling");
  });

  it("flags a gambling search on POST /v1/content/search-event even when AI engine returns 200/safe, records rules telemetry, and respects web_search=false", async () => {
    const app = Fastify();
    await app.register(contentRoutes, { prefix: "/v1/content" });
    await app.ready();

    // Simulate live staging AI engine answering 200 / safe (the exact 7-class gap from Ahmed's Redmi test).
    process.env.AI_ENGINE_URL = "http://ai-engine.local";
    globalThis.fetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        flagged: false,
        severity: "info",
        categories: {
          cyberbullying: 0.01,
          self_harm: 0.01,
          grooming: 0.01,
          violence: 0.01,
          sexual_content: 0.01,
          substance_use: 0.01,
          hate_speech: 0.01,
          safe: 0.99,
        },
      }),
    }) as unknown as typeof fetch;

    const res = await postSearchEvent(
      app,
      { childId: CHILD.id, deviceId: DEVICE.id, engine: "google", query: "online gambling sites" },
      "nonce-1637-flagged",
    );

    expect(res.statusCode).toBe(201);
    expect(res.json()).toMatchObject({
      flagged: true,
      severity: "warning",
      concernTypes: ["gambling"],
      alertId: "alert-gambling-1",
      socialEventId: "se-gambling-1",
    });

    expect(prismaMock.socialEvent.create).toHaveBeenCalledWith({
      data: expect.objectContaining({
        childId: CHILD.id,
        app: "search:google",
        severity: "warning",
        concernTypes: ["gambling"],
        topCategory: "gambling",
        path: "rules",
      }),
    });

    expect(recordFlaggedSearchAlertMock).toHaveBeenCalledWith(
      expect.objectContaining({
        childId: CHILD.id,
        severity: "warning",
        concernTypes: ["gambling"],
        engine: "google",
      }),
    );

    // Respect web_search=false before any check or alert.
    prismaMock.child.findUnique.mockResolvedValueOnce({
      ...CHILD,
      ruleSet: { socialMonitoring: { web_search: false, youtube: true } },
    });
    const resOff = await postSearchEvent(
      app,
      { childId: CHILD.id, deviceId: DEVICE.id, engine: "google", query: "bet365" },
      "nonce-1637-web-search-off",
    );
    expect(resOff.statusCode).toBe(200);
    expect(resOff.json()).toMatchObject({ flagged: false, collected: false });

    await app.close();
  });
});
