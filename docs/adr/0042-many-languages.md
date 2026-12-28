# ADR-0042 — Ready for many languages: one language registry, a translation pipeline with gates, a language-neutral scorer with a per-language eval gate, and country packs for web blocking

- **Status:** proposed (2026-11-13), amended 2026-11-16. Architecture is Claude's call. The items marked
  **M1–M4** are the maintainer's (money, legal, launch scope).
- **Amendment 2026-11-16:** the maintainer decided *"we will launch with all"*: Public 1 (12 Jan 2027)
  ships English and Arabic plus **Turkish, Indonesian, Malay, French and Urdu**, each country switched on
  only after its lawyer clears it. Beta A (2 Dec) stays English and Arabic; the five reach beta testers
  about 15 Dec; text freezes 5 Jan. So rows 4–7 below move before Public 1, and D1 gains a testers-only
  switch that does not depend on a separate build (D1a). See *Launch sequence* after the change table.
- **Date:** 2026-11-13
- **Deciders:** Claude (architecture, QA); Karim (money, legal, which language and when). Built by Kimi and
  K31; Ahmed for iPhone, Mac and the security review of the blocklist pipeline.
- **Related:** ADR-0006 (snippets), ADR-0015 (Android DNS filter), ADR-0020 (family timezone), ADR-0033
  (scoring on Bedrock in the EU), ADR-0034 (capability report), ADR-0036 (Mac agent), ADR-0041 (seven
  clients). `docs/LOCALIZATION.md`, `services/ai-engine/EVAL.md`. Roadmap rows 3.1, 3.21, 3.27 (Arabic Language Bureau), 4.1–4.3.

## Context

The maintainer, 2026-11-13 12:26Z: *"no next language decision for now but the app should be built from an
architecture point of view to support many languages … in an efficient and cost effective way, and what are
the changes needed if any to our current architecture."* His working assumption: a list of bad words per
language is easy to get, the list of domains to block is public knowledge, and the rest is interface text
that can follow Samsung's, Apple's and Google's own translations, so new markets should be cheap.

This ADR tests that assumption against the repository (`main@9f9ad8a`) and records what has to change.

### What exists today

| Surface | How it holds text today | Ready for a third language? |
|---|---|---|
| Parent app (Flutter, Android + iPhone) | 835 keys in `app_en.arb` / `app_ar.arb`, ICU plurals, a parity and RTL-overflow test (`localization_test.dart`), language picker | **Mostly.** The picker, `appLocaleFromName` and the parity test name `en` and `ar` by hand. |
| Android child (Play + Full) | `values/strings.xml` (66) and `values-ar` (63), one `<plurals>` | **Partly.** `sos_tile_label` has no Arabic. Seven notification lines and the SOS screen buttons are English literals in Kotlin (`FilterVpnService`, `LocationService`, `CommandPollWorker`, `CommandDispatcher`, `SosActivity`). The manifest does not set `android:supportsRtl`. |
| OSRA Kids (iPhone child) | `Localizable.strings` + `.stringsdict`, EN and AR, 95 lines each, all through `L10n.tr` | **Yes.** The cleanest client. |
| Windows agent | No resource files. Every line a child or parent reads (`PairingDialog`, `LockOverlay`, block notices) is an English literal in C# | **No.** It is English-only, **including for Arabic**, the first launch language. |
| Mac agent | Not built yet (ADR-0036: shares the iPhone Swift core) | Build it on `L10n` from the first line. |
| Server: email | `templates.ts` carries English and Arabic side by side in code and sends **both** in one message, because the server does not know a parent's language (`Locale = "en" | "ar" | "both"`) | **No.** A third language cannot be added to a two-language-in-one email. |
| Server: alerts | The alert **title** is translated in the app from the category. The alert **body** is an English sentence, stored and shown as written. Some are written by the server (`"A concerning search was conducted on …"`, `"… sent a flagged message on …"`); the rest by the **child's device** through `POST /v1/alerts` (`"Child requested access to …"`, `"A VPN is routing this device's traffic around the filter"`, on Android, iPhone and Windows; #722) | **No.** An Arabic parent reads an English body today, in the list and in the push. |
| Server: push | iPhone alerts use loc-keys from the app bundle; Android is data-only and built in the app | **Yes.** |
| Database | `Family.region` (a market) and `Family.timezone`. No language anywhere | **No.** |
| Website | `scripts/site/marketing/build.mjs` + `copy.en.mjs` / `copy.ar.mjs`; privacy, terms and delete-account are single English pages | **Partly.** The builder assumes exactly two languages (`c.other`). |
| Store listings | `app-store/renderer` takes a caption file per language | **Yes.** |
| Message scorer | The prompt says "in English or Arabic"; the eval harness hard-codes `LANGS = ("en", "ar")` and `positives_ar`-style fields | **No**, but the design is right (see below). |
| Web blocking | `data/blocklists/pack.json`: 13 categories, **121 domains typed by hand**, served whole as JSON | **No**, in any language. |

Text-handling traps checked: the C# agent uses `OrdinalIgnoreCase` / invariant casing everywhere (35 uses,
no culture-sensitive `ToLower()`), so the Turkish dotted-i problem does not bite host matching. Kotlin,
Dart and Swift casing calls are locale-independent by default.

### The assumption, tested

**1. "A bad-word list per language is easy to get."** Getting one is easy. It is the wrong tool, and our own
numbers say so:

- `EVAL.md`: the English keyword rules in `model.py` flag **30 %** of harmful English messages and **5 %**
  of self-harm ones. Grooming, self-harm and bullying are said in ordinary words ("don't tell your mum",
  "nobody would miss me"). Word lists find swearing, which is the least dangerous category.
- A list also raises false alarms on innocent words, and children defeat it with spelling tricks and by
  writing their language in Latin letters (Arabizi, Roman Urdu, Hinglish).
- The public lists are thin and unevenly licensed. LDNOOBW (CC BY 4.0) has 28 languages and no Urdu,
  Indonesian, Malay or Bengali; its authors call it a "best guess". HurtLex covers 50+ languages but is
  **non-commercial** (CC BY-NC-SA), so we cannot ship it.

The good news is that OSRA does not depend on word lists. ADR-0033 already scores messages with a large
model, and such a model reads most major languages without a per-language rebuild. So content safety in a
new language costs **a test set and a measurement, not an engineering project**. That is cheaper than the
maintainer feared on engineering and dearer than he hoped on review: about 2–4 weeks of team time and
$1–3K of native review per language (earlier estimate, `strategy/2026-11-13-next-languages-markets.md`).

**2. "The domain list is public knowledge."** True, with three corrections:

- **Licences.** UT1 (University of Toulouse, ~4.6 M adult entries) is CC BY-SA 4.0: usable commercially, with
  attribution, and our compiled list must be offered under the same licence. HaGeZi (78 K adult, up to 633 K
  gambling) is GPL-3.0, which is a harder fit inside a closed app. Cloudflare's family resolver publishes no
  permission to build a paid product on it. A lawyer reads the chosen licences once (**M2**).
- **It is mostly not a language problem.** Adult sites are global, so one worldwide list does most of the
  work in every market, and SafeSearch does much of the rest. What differs by **country** is betting,
  dating and local sites, where public lists are weakest, and what is legal (betting is lawful in the UK
  and banned in Türkiye and the Gulf).
- **Our architecture cannot carry such a list today.** 121 hand-typed domains in one JSON file is a demo.
  The real work is the pack format and pipeline (D8), needed for English and Arabic too.

**3. "The rest is interface text; follow Samsung, Apple and Google."** Right for the words those systems
own, and we already do it for Arabic (the Bureau's Samsung «الضبط» vs stock «الإعدادات» table):

- Google: the Android source is Apache-2.0 and carries every Settings string in 80+ languages. Automatable.
- Apple: glossaries are downloadable with a developer account. Use as reference; do not commit them to a
  public repository (redistribution terms are unclear).
- Microsoft: the Terminology Collection is a free download.
- Samsung: no public glossary. Read off a device set to that language, as the Arabic Bureau does.

But system terms are a small share of our text. The maintainer's 75 % rating of the Arabic download page
was about long sentences, not labels: consent wording, block screens, alert text, the guide, store pages.
That prose needs a native reader in every language. Machine drafting makes it cheap, not free.

**What the assumption leaves out** is the largest cash line: local law per country (privacy notice, terms,
registrations, child-consent age), then store listings and support. From the earlier estimate, legal is
$1–6K per country against $1.5–5K for all native review.

**Verdict.** The direction is right: with the changes below, a new Latin-script language is roughly 1–2
team-weeks and $4–16K, most of it lawyers and reviewers, not engineering. The reason is a multilingual
model and a pipeline, not word lists.

## Decision

### D1. One language registry

A single file, `packages/shared-types/locales.json`, lists every language OSRA knows: BCP-47 tag (`ar`,
`tr`, `pt-BR`), the **tag each platform uses where it differs** (Android's resource folder for Indonesian
is `values-in`, not `values-id`; Hebrew is `iw`), direction, script, CLDR plural categories, a line-height
multiplier for the script (D6), and a **status per surface**: `draft`, `beta` or `released` for each of
the seven clients, email, site, store, and the scorer.

- `draft`: the catalog may sit in the repository but is **not compiled into any build**. Flutter builds
  `supportedLocales` from every ARB file it finds, so a `draft` ARB lives outside `lib/l10n/` (or is
  excluded by the build) until its status changes.
- `beta`: compiled into internal and closed-test builds only, never a production store build. This is the
  "testers only" state.
- `released`: in every build.

A check fails when a build offers a language the registry does not allow for that client and build type. Pickers, parity tests and the site builder read the
registry instead of naming `en` and `ar`.

### D1a. The testers-only switch is served, not compiled

A beta language must reach named testers and nobody else, on the **same build** that later goes to
production (Play and TestFlight promote a tested build; rebuilding per audience would test one binary and
ship another). So:

- Every client compiles in all catalogs it has, but offers a language only if it is in its **enabled
  list**. The compiled-in default is the `released` languages only.
- The API serves the enabled list per family (`GET /v1/me` for the parent app, the rule-sync payload for
  child clients): `released` languages for everyone, plus `beta` languages for families flagged as
  testers. A tester flag is set by an operator, never by the family.
- A device whose language is not enabled shows the base language's fallback (D4), never a half-enabled
  screen. The parent app's picker and `supportedLocales` read the enabled list; Android and iPhone child
  apps choose their strings from it in code rather than trusting the system locale alone.
- Emails use the same list: a parent's `locale` that is not enabled for their family sends English
  (or English + Arabic as today).
- The website's language menu and the store listings are not gated by this switch: a page or listing in a
  language is published only when that language is `released` for site or store.

This replaces "a `draft` ARB lives outside `lib/l10n/`" for the five launch languages: their catalogs can
land on `main` as soon as the switch exists, which also lets the CI gates (D5) run on them.

### D2. Each platform keeps its native catalog; nothing user-visible is a literal

ARB (Flutter), `strings.xml` + `<plurals>` (Android), `.strings` + `.stringsdict` (iPhone and Mac), and new
`.resx` resources for the Windows agent. A lint per client fails the build on a user-visible literal, on
code that changes the letter case of interface text (Turkish `i`/`ı`: casing is the translator's choice,
written in the catalog), and on a word ending glued to a placeholder (`{name}'s`, `{count}s`): the whole
sentence, with its plural or select form, belongs in the catalog.
Counted text always uses the platform's plural form. Names and times inside a sentence are
direction-isolated (the #506 rule) on every client.

A script, `tools/l10n`, exports all catalogs to one sheet per language (key, English, context note,
screenshot link, current translation) and imports the result. That sheet is what a Bureau and a paid
reviewer work on. No hosted translation service for now (see Alternatives).

### D3. The server learns each parent's language and stops writing sentences

- `Parent.locale` (BCP-47, nullable), sent by the parent app at login and whenever the picker changes, the
  way ADR-0020 handles the timezone. `null` keeps today's English + Arabic email.
- Emails move from two-languages-in-code to one template set per language, chosen by `Parent.locale`.
  Each email is a set of keyed lines in ICU form, in a JSON catalog per language beside the API, not text
  inside TypeScript. No sentence is glued from pieces: counts use plural forms, lists use the language's
  own separator (`Intl.ListFormat`), a role or other wire value is mapped to a phrase, and punctuation
  around a link (French's no-break space before the colon) is part of the translated line. The subject is
  in one language. The key layout is the one the Language Bureaus drafted (41 lines for the six emails as of `main@77a5e4f9`,
  `language-bureaus/outside/en/emails.en.json`). Faults this exposed in English and Arabic today are
  #796.
- **Text is written on the device where it is read, in that reader's language.** An alert carries a
  **type and parameters** (`search_flagged`, `{engine}`; `access_requested`, `{app}`), whoever raises it:
  the server or a child's device. The parent app renders the sentence, the way it already renders the
  title. A child's device never writes a sentence for a parent: its language is the child's, a family can
  have parents in two languages, and device-side text would have to be translated again in every client
  for every new language (#722, raised by the Arabic Language Bureau). `InternalAlertSchema` gains
  `bodyKey` and `bodyParams` from one enum in `shared-types`; the English `body` stays as the fallback
  for older apps and is never translated on the device.
- The child device reports its language on telemetry (ADR-0034), so a parent screen can say which language
  a child's phone is in.

### D4. Fallback

Exact tag, then the base language, then English (`pt-BR` → `pt` → `en`). One screen never mixes two
languages: a catalog is `released` on a client only when every key is present.

### D5. Translation pipeline and its gates

1. **Source.** English, with a context note on every key.
2. **Platform terms.** A script pulls the matching Android source strings for the language; Apple, Microsoft
   and Samsung terms are looked up by the Bureau. The result is a machine-readable glossary,
   `docs/l10n/<tag>/glossary.json`, in the shape the Language Bureaus thread already uses:
   `terms[{en, term, source, note, enPattern?, forms?}]` and `banned[{pattern, why}]`. Its
   `tools/build-pack.mjs` (key and placeholder parity, CLDR plural categories, style rules, banned and
   required terms) is the starting point for the CI gates in step 6. Signature lines are
   `<Language>-Bureau: reviewed <sha>` (`Turkish-Bureau`, `Indonesian-Bureau`, `Malay-Bureau`,
   `French-Bureau`, `Urdu-Bureau`, beside `Arabic-Bureau`).
3. **Machine draft**, with the glossary and the Bureau's rules.
4. **Language Bureau** (one thread per language, the Arabic model) reviews and signs
   `<Language>-Bureau: reviewed <sha>`.
5. **Paid native reader**, by tier. Tier A (consent, legal, purchase, block screens, alert text, store
   listing): every word. Tier B (main screens): every word once, then changes only. Tier C (rare and
   technical lines): a sample.
6. **CI gates**, per language in the registry: identical key sets; identical placeholders; every CLDR plural
   category present; glossary terms respected; no overflow at 320 px, in RTL for RTL languages and at the
   tall line height for tall scripts; a **pseudo-language** build (longer, accented text) that exposes
   literals and clipped layouts before any real translation exists.
7. The UI/UX Bureau signs screenshots in the new language, as it does today.

### D6. Fonts and layout

System fonts in the apps; a bundled font only where the system has none worth using (the site already
bundles IBM Plex Sans Arabic). Text heights come from line-height tokens, never a fixed pixel height, so a
tall script grows the row instead of clipping. The token is a base value times the registry's per-script
multiplier, not one fixed number: Urdu in Nastaliq needs about 2.0 to 2.2 (Urdu Bureau's figure, to be
confirmed on devices), which today's fixed tokens would clip. The typeface for each script is the UI/UX
Bureau's choice.

### D6a. Digits typed by a person are normalised once

Screens show 0-9. What a person types is accepted as 0-9, Arabic-Indic ٠-٩ (U+0660-0669) or Extended
Arabic-Indic ۰-۹ (U+06F0-06F9, Urdu and Farsi) and turned into 0-9 before any check, hash, comparison or
request. Nothing else counts as a digit. One helper per platform (Kotlin, Swift, Dart, C#), used by every
field that takes a code, a PIN or a number. This is the Arabic Language Bureau's decision (#771,
`docs/LOCALIZATION.md` R9); Urdu follows it.

Today each field has its own rule (table in #771): the Android PIN accepts any Unicode digit and hashes it
as typed, the iPhone and Windows PINs refuse anything but ASCII, the parent app's code fields refuse or
ignore Arabic digits. One trap for tests: `\d` in a Kotlin `Regex` matches any Unicode digit on an
Android device and only 0-9 in a JVM unit test, so the helper must not rely on `\d`.

A PIN stored before the fix was hashed as typed. Verification therefore tries the normalised entry first,
then the entry as typed, and on a match through the second path re-stores the hash from the normalised
form. **Read from the code, not yet tried on a phone**: #771 starts with a device check.

**The same rule covers every character a keyboard changes, not only digits.** Typed input is normalised
before it is parsed: list separators (`,` and the Arabic comma `،` U+060C, `;` and `؛` U+061B, line
breaks), and invisible direction marks stripped from domains and email addresses. Today the parent app's
four list fields split on the Latin comma only, so `example.com، example.org` is saved as one item and the
block silently matches nothing (#794, found by the Language Bureaus). The pseudo-language build cannot
catch this class; each client needs a test that feeds its input fields the keyboard characters of every
`beta` or `released` language.

### D7. The scorer is language-neutral, and each language passes its own gate

- The prompt stops naming languages. Categories and the JSON contract do not change.
- The eval harness takes languages from a list. Banks move from `positives_ar` fields to one directory per
  language. The Phase 4 gate (recall ≥ 0.85 on self-harm and grooming at precision ≥ 0.6, hard-negative
  false positives ≤ 0.05) applies **per language, and per writing form**: Latin-letter Arabic, Roman Urdu
  and code-mixed text get their own rows. The Arabic set forbids transliteration today (`eval/README.md`),
  so **Arabizi is unmeasured now**, in our first market.
- The scorer's row in the registry is `released` for a language only after its gate passes. A message in a
  language that has not passed is **still scored** (a child is not less protected for writing in French),
  but OSRA does not claim that language, and `EVAL.md` shows which languages are measured.
- **Word lists have one job:** the offline floor when Bedrock cannot answer. Per language, a short list of
  high-precision phrases (self-harm first), drafted by the model, checked by the native reader, and
  measured by the same eval. Never the main detector.

### D8. Web blocking: a compiled base pack plus country packs

- **Pack v2.** A build job pulls the chosen sources, records each source's licence and date, and compiles
  a compact binary pack: one worldwide base (adult, proxies, malware-style categories) and small
  **per-country** add-ons (betting, dating, local sites). Devices fetch the base plus the family's country
  pack, with delta updates. The on-device format must hold at least a million names within a few
  megabytes; the exact structure is a spike for Kimi with a memory and lookup-time budget on the Flip4.
- **Category defaults by country**, not by language (`Family.region` is too coarse; a country field is
  needed, **M3**).
- **iPhone:** Apple's own adult filter is the base there; our list is the supplement.
- **Growth loop:** a parent's "report a site", the Bureau reader's local list, and later the scorer
  classifying unknown domains.
- A registry of **messaging apps and search engines per market**: today the agents know WhatsApp,
  Instagram, Snapchat, TikTok, Discord, Telegram and LINE, and Google, Bing, DuckDuckGo. Yandex (Türkiye),
  imo (Gulf, South Asia), BiP, Zalo, KakaoTalk and VK are absent.
- Phone-number and address redaction (`TextRedaction.kt`) is checked against each market's formats.

### D9. Legal and store are per country, tracked in the registry's release checklist

A language is `released` on the store and site surfaces only with: privacy notice and terms in that
language reviewed by a local lawyer; the country's child-consent age in the consent flow; registrations
where the law asks for them; store listing through the renderer; a support answer path in that language.

## What changes, in order

| # | Change | Who | Size (estimate) | When |
|---|---|---|---|---|
| 1 | Android child: move the English literals to resources, add the missing Arabic key, `supportsRtl` | Kimi/K31 | 2–3 days | **Before closed beta A.** These are Arabic defects today |
| 2 | Windows agent: `.resx` resources, Arabic catalog, RTL dialogs | K31 | 1 week | **Before the Windows closed beta (22 Jan).** Same reason |
| 3 | Alerts carry type + parameters, from the server (#711) and from every child client (#722); the parent app renders the body | Kimi (server, Android, parent app), Ahmed (iPhone), K31 (Windows) | about 1 week | Before Public 1 if it fits, else first after |
| 4 | `Parent.locale`; emails per language from the D3 catalog | Kimi | 3–4 days | **By 12 Dec** (amended 16 Nov) |
| 5 | Registry (D1) and the served testers-only switch (D1a); pickers and tests read it; site builder and language menu take N languages | K31 (clients), Kimi (API) | 1–1.5 weeks | **By 5 Dec** (amended 16 Nov): the 15 Dec tester date depends on it |
| 6 | CI gates for every catalog (key and placeholder parity, plural categories, glossary terms, RTL and tall-script overflow) first, built from the Bureaus' `build-pack.mjs`; export/import and pseudo-language after | K31, Claude verifies | 1 week for the gates | **Gates by 12 Dec** (amended 16 Nov); the rest after Public 1 |
| 7 | Eval harness per language; neutral prompt; per-language gate for tr, id, ms, fr, ur; Arabizi rows | the AI scoring thread (own model and Bedrock runs already cover the five), K31 authors | 1 week + rows | **Gate result per language by 5 Jan** (amended 16 Nov) |
| 8 | Pack v2 pipeline and on-device format (spike first) | Kimi, Ahmed reviews | 2 weeks | After Public 1; needed for EN/AR quality too |
| 9 | Mac agent on `L10n` from the start | Ahmed | no extra cost | With the Mac build |
| 10 | Coach cards move from `coach_content.dart` (EN/AR in code) to a per-language catalog the Bureaus can write | Kimi | 2–3 days | By 12 Dec (added 16 Nov) |
| 11 | Fonts: Turkish needs Latin Extended in every bundled face (site's IBM Plex subset is `latin` only); Urdu needs Noto Nastaliq Urdu and the per-script line height (D6) on all clients | K31, UI/UX Bureau picks faces | 3–4 days + a layout round | By 12 Dec (added 16 Nov) |

Rows 1–3 are not "many languages" work: they are places where the first launch language, Arabic, still
shows English. Rows 4–8 are about 5–7 team-weeks, once. Rows 1–3 are on the release-readiness list by
the maintainer's decision (**M1**); rows 4–8 move no date in the 13 November re-plan.

### Launch sequence (amended 16 Nov)

| Date | What must be true |
|---|---|
| 2 Dec | Beta A, English and Arabic only. Rows 1 and 3 on track |
| 5 Dec | Row 5: the served switch works on the parent app and both phone child apps; the five catalogs can land on `main` behind it |
| 12 Dec | Rows 4, 6 (gates), 10, 11; the five catalogs on `main` and green in CI |
| ~15 Dec | Tester families flagged; the five languages reach them only |
| 5 Jan | Text freeze; row 7 gate result per language; lawyer sign-off per country |
| 12 Jan | Public 1: each language `released` per surface **only** with its native review, its country's legal text and its scorer result |

**What a missed gate means.** If a language's scorer gate (D7) has not passed by 5 Jan, the app can still
ship in that language, but OSRA must not claim message-safety in it: the store listing and site in that
language say so, and `EVAL.md` shows it unmeasured. If a country's lawyer has not cleared it, that country
is left out of the store's availability list; the language can still serve that language's speakers
elsewhere. Neither case needs a code change, only the registry's per-surface status.

After that, a new language is: catalogs drafted and reviewed (D5), eval set authored and gate passed (D7),
country pack and app registry checked (D8), legal and store (D9). For a Latin-script language that is about
1–2 team-weeks plus 3–4 calendar weeks of review, and $4–16K cash, mostly legal. RTL languages reuse the
Arabic work. Urdu, Thai, Hindi and similar scripts add a layout pass on all seven clients.

## What Karim decides

- **M1. Decided 2026-11-13 12:42Z: yes.** Rows 1–3 join the release-readiness list (decision card, option
  "Yes, add them to release readiness"). Issues #709 (Android child), #710 (Windows), #711 (alert text).
- **M2.** A one-time lawyer's read of the blocklist licences (CC BY-SA, GPL) before pack v2 ships, or
  instead a paid commercial category feed (needs quotes; expect a yearly fee).
- **M3.** Storing the family's country (for the country pack, consent age and legal text), with the privacy
  wording that goes with it.
- **M4.** The per-language budget, when a language is chosen. Not needed now.

## Alternatives considered

- **Per-language word lists as the detector.** Rejected on our own measurements (30 % English, 0 % Arabic)
  and on licences.
- **A hosted translation platform (Crowdin, Lokalise and similar).** Useful beyond about five languages;
  today it adds a monthly fee and a second source of truth for two languages. The export/import sheet keeps
  the door open.
- **One shared catalog for all clients.** Rejected: each platform's plural and resource system is
  different, and the native formats are what the tools, stores and tests understand.
- **The server renders all text.** Rejected: agents must show a block screen offline.
- **A DNS filtering service instead of our own pack** (Cloudflare family resolver, CleanBrowsing, NextDNS).
  Rejected as the base: the child's lookups would go to a third party, the terms for paid products are
  unclear or priced per user, and the parent's own allow/block rules must still work on the device.
- **Score only languages that passed the gate.** Rejected: it lowers protection for exactly the bilingual
  children OSRA serves.

## Consequences

- Good: a new language becomes a checklist, not a project; Arabic gets fixes it needs anyway; the claim
  "supported language" has a measured meaning.
- Bad: 5–7 team-weeks that ship no visible feature; every new key now needs a context note; each language
  adds standing work on every release (reviewer, eval upkeep, support); a share-alike source would oblige
  us to publish our compiled list; storing a country is one more personal data field.
- Not solved here: image and voice content; a model for languages the Bedrock candidates read poorly
  (measured per language when one is chosen).

## Evidence

- Repository at `main@9f9ad8a`: files named in the table above; `services/ai-engine/EVAL.md` for the
  30 % / 0 % figures; `services/api/data/blocklists/pack.json` for the 121 domains.
- Licences read 2026-11-13: [LDNOOBW](https://github.com/LDNOOBW/List-of-Dirty-Naughty-Obscene-and-Otherwise-Bad-Words)
  (CC BY 4.0, 28 languages), [HurtLex](https://github.com/valeriobasile/hurtlex) (CC BY-NC-SA 4.0),
  [UT1](https://github.com/olbat/ut1-blacklists) (CC BY-SA 4.0), [HaGeZi](https://github.com/hagezi/dns-blocklists)
  (GPL-3.0), [Cloudflare 1.1.1.1 terms](https://developers.cloudflare.com/1.1.1.1/terms-of-use/).
- Sizes, weeks and dollar figures are Claude's estimates, not quotes.

## Claims a verifier can test

1. On `main@9f9ad8a`, `apps/agent-desktop` contains no `.resx` file and no Arabic text.
2. `values-ar/strings.xml` lacks `sos_tile_label`; the child manifest has no `android:supportsRtl`.
3. `services/api/src/routes/content.ts` and `social.ts` write English alert bodies, and so do the child
   clients (`grep -rn 'body = "' apps/child-android/app/src/main`, 9 hits).
4. `eval/run_eval.py` hard-codes `LANGS = ("en", "ar")`; `eval/README.md` forbids transliterated Arabic.
5. `pack.json` holds 121 domains across 13 categories.
