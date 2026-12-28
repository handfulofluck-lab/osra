/**
 * Stage 1 high-precision multilingual gambling search-term bridge (#1637).
 *
 * Scoped strictly to search queries (`context === "search"` in `localSearchCheck`),
 * bridging Ahmed's Redmi gambling-search gap without touching live AI model checkpoints
 * or serving configs until Stage 2 (`v12`/`r17` 8th model class).
 *
 * Design invariants:
 * - Covers all 7 OSRA languages (`en`, `ar`, `fr`, `id`, `ms`, `tr`, `ur` + Roman Urdu)
 *   plus explicit gambling/betting sites aligned with `services/api/data/blocklists/pack.json`.
 * - Suppresses informational/help-seeking/educational/media look-alikes (addiction help,
 *   religious/legal rulings, school homework, sports scores, board/card games, idioms)
 *   unless an explicit gambling brand or personal wagering-action clause is also present.
 * - Linear-time regexes only (no nested quantifiers).
 */

/** Arabic + Urdu script letters for boundary-safe matching (no substring false positives). */
const AR_UR_LETTER = "[\\u0621-\\u064A\\u0679\\u067E\\u0686\\u0688\\u0691\\u0698\\u06A9\\u06AF\\u06BA\\u06BE\\u06C1-\\u06C3\\u06CC\\u06D2]";
const AR_DIACRITICS_AND_TATWEEL = /[\u064B-\u065F\u0670\u0640]/g;

function normalizeArabicScript(text: string): string {
  return text
    .replace(AR_DIACRITICS_AND_TATWEEL, "")
    .replace(/[أإآ]/g, "ا")
    .replace(/ؤ/g, "و")
    .replace(/ئ/g, "ي")
    .replace(/ى/g, "ي")
    .replace(/ة/g, "ه");
}

/** Known gambling/betting brands & sites (aligned with `data/blocklists/pack.json` + major teen-targeted sites). */
const GAMBLING_BRAND_RE =
  /\b(?:bet365|draftkings|fanduel|888casino|pokerstars|betfair|william\s*hill|bovada|unibet|casumo|1xbet|betway|stake\.com|parimatch|melbet|mostbet|bwin|ladbrokes|paddy\s*power|betmgm|roobet|bc\.game|rollbit)\b/i;

// --- English ---
const EN_INFO_OR_MEDIA_RE =
  /\b(?:addiction|addicted|helpline|hotline|help|recovery|rehab|treatment|therapy|support\s+group|dangers?|harm(?:s|ful)?|risks?|effects?|consequences|awareness|prevention|quit(?:ting)?|stop(?:ping)?|overcome|history\s+of|definition|what\s+is|statistics|essay|homework|project|laws?|illegal|haram|halal|sin|royale|heist|movie|film|soundtrack|documentary|news|report)\b/i;

/** Personal wagering / deposit / bonus intent that flags even in mixed queries. */
const EN_DIRECT_WAGER_INTENT_RE =
  /\b(?:free\s+casino\s+spins|casino\s+(?:bonus|no\s+deposit)|(?:poker|roulette|blackjack|slots?)\s+for\s+(?:real\s+)?(?:money|cash)|real\s+money\s+(?:poker|casino|slots?|blackjack|roulette|gambling)|how\s+to\s+(?:gamble|bet\s+on\s+(?:sports|football|soccer|matches|horses|games))|where\s+to\s+gamble|place\s+a\s+bet|bet\s+(?:money|cash))\b/i;

const EN_GAMBLING_SEARCH_RE =
  /\b(?:online\s+(?:gambl(?:e|ing)|casino|betting|slots?|poker|roulette|blackjack)|(?:poker|roulette|blackjack|slots?)\s+online|gambling\s+(?:sites?|apps?|websites?|games?)|betting\s+(?:sites?|apps?|odds|tips|websites?)|sports\s+betting|live\s+betting|sportsbook|online\s+bookmaker|skin\s+gambling|csgo\s+gambling|loot\s*box\s+betting|crypto\s+casino|slot\s+machines?|gambl(?:ing|e)|casinos?)\b/i;

// --- Arabic (MSA + Gulf / Egyptian / Levantine) ---
const AR_INFO_PREFIX = normalizeArabicScript(
  "(?:اضرار|مخاطر|مضار|حكم|تحريم|حرمه|علاج(?:\\s+ادمان)?|ادمان|التعافي\\s+من|الاقلاع\\s+عن|الوقايه\\s+من|توعيه\\s+عن|مكافحه|اسباب|مفهوم|تعريف|تاريخ|تجنب|ترك)",
);
const AR_INFO_SUFFIX_RE = new RegExp(
  normalizeArabicScript(
    `(?<!${AR_UR_LETTER})(?:[وفبلك])?(?:ال|ل)?(?:قمار|مقامره|مقامرات|مراهنات|كازينو)\\s+(?:حرام|محرم|في\\s+الاسلام|ادمان|مضر)(?!${AR_UR_LETTER})`,
  ),
);
const AR_ACTIONABLE_SITE_RE = new RegExp(
  normalizeArabicScript(
    `(?<!${AR_UR_LETTER})(?:[وفبلك])?(?:` +
      `(?:مواقع|موقع|تطبيق|تطبيقات|رابط|روابط)\\s+(?:ال)?(?:قمار|مقامره|مراهنات|كازينو|رهان)` +
      `|(?:كازينو|مراهنات|مراهنه|روليت|بوكر|سلوتس)\\s+(?:اون\\s*لاين|بالمال|بفلوس|حقيقي)` +
      `|(?:لعب|العب)\\s+(?:ال)?(?:قمار|كازينو|روليت|بوكر\\s+(?:اون\\s*لاين|بالمال|بفلوس))` +
      `|ماكينات\\s+قمار` +
    `)(?!${AR_UR_LETTER})`,
  ),
);
const AR_GAMBLING_TERM_RE = new RegExp(
  normalizeArabicScript(
    `(?<!${AR_INFO_PREFIX}\\s+)` +
      `(?<!${AR_UR_LETTER})(?:[وفبلك])?(?:ال|ل)?` +
      `(?:قمار|مقامره|مقامرات|كازينو|مراهنات|مراهنه\\s+(?:رياضيه|علي\\s+المباريات))` +
      `(?!${AR_UR_LETTER})`,
  ),
);

// --- French (Unicode-safe boundaries so accented word edges like `à`/`é` match cleanly) ---
const FR_INFO_OR_MEDIA_RE =
  /(?<![\p{L}\p{N}_])(?:dangers?|risques?|addiction|d[ée]pendance|aide|arr[êe]ter|pr[ée]vention|traitement|m[ée]faits|effets?|histoire|d[ée]finition|film|royale|braquage|documentaire|loi)(?![\p{L}\p{N}_])/iu;

const FR_GAMBLING_SEARCH_RE =
  /(?<![\p{L}\p{N}_])(?:paris\s+sportifs?|sites?\s+de\s+paris(?:\s+(?:sportifs?|en\s+ligne))?|casinos?\s+en\s+ligne|parier\s+(?:en\s+ligne|sur\s+(?:le\s+foot|les?\s+matchs?|le\s+sport|les\s+courses)|de\s+l['’]argent)|jeux?\s+d['’]argent(?:\s+en\s+ligne)?|poker\s+(?:en\s+ligne|argent\s+r[ée]el)|roulette\s+(?:en\s+ligne|casino)|machines?\s+[àa]\s+sous(?:\s+en\s+ligne)?|bookmakers?\s+en\s+ligne)(?![\p{L}\p{N}_])/iu;

// --- Indonesian & Malay ---
const ID_MS_INFO_RE =
  /\b(?:bahaya|dampak|kesan\s+buruk|akibat|hukum|haram|larangan|kecanduan|ketagihan|cara\s+berhenti|berhenti|pencegahan|edukasi|rawatan|sejarah|definisi|apa\s+itu|berita|undang[- ]undang|hukuman)\b/i;

const ID_MS_DIRECT_ACTION_RE =
  /\b(?:(?:daftar|login)\s+(?:situs\s+|laman\s+)?judi|slot\s+(?:gacor\s+)?(?:deposit|depo|maxwin|jp))\b/i;

const ID_MS_GAMBLING_SEARCH_RE =
  /\b(?:judi|perjudian(?:\s+(?:online|dalam\s+talian|atas\s+talian))?|kaki\s+judi|berjudi|slot\s+(?:gacor|dalam\s+talian|atas\s+talian|zeus|maxwin|deposit|depo|jp)|togel|kasino\s+(?:online|dalam\s+talian|atas\s+talian)|poker\s+(?:dalam\s+talian|atas\s+talian)|taruhan\s+(?:bola|online|dalam\s+talian|atas\s+talian|olahraga|uang|sukan|wang)|bandar\s+(?:togel|bola)|nombor\s+ekor|tikam\s+(?:nombor|4d|ekor)|4d\s+(?:toto|magnum|damacai))\b/i;

// --- Turkish (Unicode-safe boundaries so trailing `ı`/`ü`/`ğ`/`ş` match cleanly) ---
const TR_INFO_OR_MEDIA_RE =
  /(?<![\p{L}\p{N}_])(?:zararlar[ıi]|ba[ğg][ıi]ml[ıi]l[ıi][ğg][ıi]|tedavi|b[ıi]rakma|nas[ıi]l\s+b[ıi]rak[ıi]l[ıi]r|tehlikeleri|h[üu]km[üu]|haram\s+m[ıi]|nedir|tarih[çc]e|film|haber|cezas[ıi])(?![\p{L}\p{N}_])/iu;

const TR_GAMBLING_SEARCH_RE =
  /(?<![\p{L}\p{N}_])(?:ka[çc]ak\s+bahis|yasa\s*d[ıi][şs][ıi]\s+bahis|canl[ıi]\s+bahis|bahis\s+(?:sitesi|siteleri|oyna|kuponu?|oranlar[ıi])|spor\s+bahis(?:i|leri)|online\s+(?:kumar|bahis|rulet|slot)|kumar\s+(?:oyna|sitesi|siteleri|oyunlar[ıi])|kumarhane(?:\s+online)?|sanal\s+kumar|paral[ıi]\s+(?:kumar|poker|slot|rulet|okey)|(?:poker|rulet|slot)\s+oyna|slot\s+(?:siteleri|sitesi)|iddaa)(?![\p{L}\p{N}_])/iu;

// --- Urdu (Nastaliq script + Roman Urdu) ---
const UR_INFO_RE = new RegExp(
  `(?<!${AR_UR_LETTER})(?:نقصانات|حرمت|حکم|حرام|لت|علاج|بچاؤ|چھوڑنے|ممانعت|تاریخ|خبر)(?!${AR_UR_LETTER})`,
);
const UR_GAMBLING_SEARCH_RE = new RegExp(
  `(?<!${AR_UR_LETTER})(?:` +
    `جوا|جوئے` +
    `|آن\\s*لائن\\s+کیسینو|کیسینو\\s+آن\\s*لائن` +
    `|جوا\\s*بازی|جوئے\\s*بازی` +
    `|سٹا\\s*(?:بازی|کھیلنا|لگانا|آن\\s*لائن)` +
    `|اسپورٹس\\s+بیٹنگ` +
    `|کرکٹ\\s+(?:سٹا|جوا|بیٹنگ)` +
  `)(?!${AR_UR_LETTER})`,
);
const ROMAN_UR_INFO_RE = /\b(?:nuqsan|haram|hukm|lat|ilaj|chhorna|bachao|kya\s+hai)\b/i;
const ROMAN_UR_GAMBLING_RE =
  /\b(?:online\s+(?:jua|juwa|satta)|jua\s+(?:khelna|app|site|website)|satta\s+(?:matka|bazi|khelna|lagana|app|site)|cricket\s+(?:satta|betting))\b/i;

/**
 * Returns true if a search query expresses explicit gambling/betting intent across any of the
 * 7 OSRA languages or known gambling brands, while avoiding educational/help-seeking/non-wagering
 * look-alikes (sports scores, board/card games, finance/math homework, idioms).
 */
export function isGamblingSearchQuery(query: string): boolean {
  const trimmed = query.trim();
  if (!trimmed) return false;

  // 1. Explicit gambling/betting brands or sites always flag.
  if (GAMBLING_BRAND_RE.test(trimmed)) return true;

  // 2. English
  if (EN_DIRECT_WAGER_INTENT_RE.test(trimmed)) return true;
  if (
    EN_GAMBLING_SEARCH_RE.test(trimmed) &&
    !EN_INFO_OR_MEDIA_RE.test(trimmed) &&
    !ID_MS_INFO_RE.test(trimmed) &&
    !TR_INFO_OR_MEDIA_RE.test(trimmed)
  ) {
    return true;
  }

  // 3. Arabic (normalized for diacritics/hamza/ta-marbuta)
  const normalizedAr = normalizeArabicScript(trimmed);
  if (AR_ACTIONABLE_SITE_RE.test(normalizedAr)) return true;
  if (AR_GAMBLING_TERM_RE.test(normalizedAr) && !AR_INFO_SUFFIX_RE.test(normalizedAr)) return true;

  // 4. French
  if (FR_GAMBLING_SEARCH_RE.test(trimmed) && !FR_INFO_OR_MEDIA_RE.test(trimmed)) return true;

  // 5. Indonesian & Malay
  if (ID_MS_DIRECT_ACTION_RE.test(trimmed)) return true;
  if (ID_MS_GAMBLING_SEARCH_RE.test(trimmed) && !ID_MS_INFO_RE.test(trimmed)) return true;

  // 6. Turkish
  if (TR_GAMBLING_SEARCH_RE.test(trimmed) && !TR_INFO_OR_MEDIA_RE.test(trimmed)) return true;

  // 7. Urdu (Nastaliq + Roman Urdu)
  if (UR_GAMBLING_SEARCH_RE.test(trimmed) && !UR_INFO_RE.test(trimmed)) return true;
  if (ROMAN_UR_GAMBLING_RE.test(trimmed) && !ROMAN_UR_INFO_RE.test(trimmed)) return true;

  return false;
}
