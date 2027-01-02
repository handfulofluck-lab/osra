# osratech.com in the OSRA design language

**Decision:** ADR-0038 (one design language, two themes). **Roadmap:** 3.19. **Asked by the maintainer on
2026-11-12:** *"make sure … our website design is in line with our user experience and visual improvement …
one visual identity and branding."*

The website is one more surface of the design language, beside the apps. It uses the same tokens, the same type
family and the same component shapes, in English and Arabic.

## 1. What the site takes from the design language

| From `tokens.json` | On the site (`site/style.css`) |
|---|---|
| `color.*` | CSS variables with the token's own name (`--page`, `--card`, `--ink`, `--primary`, …). `:root` holds the Calm (light) values; `@media (prefers-color-scheme: dark)` holds the Control room (dark) values. |
| `radius.card`, `radius.control` | `--radius-card` (18 light, 12 dark), `--radius-control` (12 light, 8 dark). |
| `type.family` | IBM Plex Sans and IBM Plex Sans Arabic, weights 400, 600 and 700, served from `site/fonts/` (SIL Open Font License, `site/fonts/OFL.txt`). Nothing is fetched from a third party. |
| `type.scale` | `h1` is `screenTitle` (26/32, 700), `h2` is `pageTitle` (22/28, 700), `h3` is `cardTitle` (17/22, 700), small print is `secondary` (13/18). |
| `size.touchTargetMin`, `size.primaryButtonHeight` | Every link in the top bar and every row is at least 44 high. `.button` is 52 high. |

The page follows the reader's light or dark setting, as the apps do by default. There is no theme switch on the
site.

**One stated difference.** Body text is 16/26, one step above the app's 15/20 `body`, because the site's pages are
long legal text read in a browser. Nothing else departs from the tokens.

## 2. Page anatomy

Every page has the same three parts, in this order:

1. **Top bar** (`<header class="top">`): the wordmark, then the links Privacy, Delete account, Support. The current
   page's link is marked with `aria-current="page"`.
2. **One card** (`<main>`): the page's content on the `card` colour, on the `page` ground. In dark the card has
   the 1 px `cardBorder` outline.
3. **Footer**: the same links in the `muted` colour.

Components, each matching the app's:

| Class | Use | Matches |
|---|---|---|
| `.brand` | The logo, then the name: "OSRA" in Plex Sans 700 with «أسرة» in Plex Sans Arabic beside it | The app name and its Arabic name (`app_name`, `app_name_ar`) |
| `.rows` | A list of links, title at the start and a chevron at the end | Child page rows (design language 3.3) |
| `.button` | The one main action of a page | Primary button, 52 high |
| `.button.secondary` | A second action | Outlined secondary button |
| `.notice` | A line that needs attention | Needs-attention box (`warnContainer`) |
| `.meta` | Dates and small print | Secondary text |

The mark before the name is the OSRA logo the maintainer chose on 2026-11-12 ("Embrace", roadmap 3.20), as the
parent app's icon: `site/icon.svg`, which is also the favicon, and `site/apple-touch-icon.png`. Both are copies of
the brand masters; they are not redrawn for the site.

## 3. English and Arabic

- An Arabic page is `<html lang="ar" dir="rtl">` and uses the same stylesheet. The sheet names no physical side:
  it uses `text-align: start`, `padding-inline-start` and `margin-inline`, so the layout mirrors by itself.
- Arabic text renders in IBM Plex Sans Arabic; Latin words inside it (OSRA, an email address) in IBM Plex Sans.
- Arabic sentences are written whole and reviewed by the maintainer (design language 5), as in the apps.

## 4. Words

The site follows section 5 of the design language: durations as "12 months", buttons that name the action, and
sentences rather than data. Product names are written as the stores show them.

## 5. The check

`node scripts/check-site-design.mjs` (in `workflow-lint.yml`, with its `--selftest`) fails when:

- a variable in `site/style.css` differs from its token in `tokens.json`, in either theme, or is not a token;
- a colour is written anywhere outside the two token blocks, in the sheet or in a page;
- a page or the sheet loads anything from another site;
- a page has a script or sets a cookie: the privacy policy says the website does neither;
- a page has no `lang`, or an Arabic page has no `dir="rtl"`;
- the sheet names a physical side;
- the body font is not the bundled IBM Plex.

## 6. Acceptance

A page is done when it passes the check and has been looked at in a browser in both themes at 390 px and at
desktop width, in each language it is published in, with no horizontal scroll.

## 7. Marketing pages (roadmap 3.21)

The home, prices, guide, help and download pages, in English (`/`, `/pricing/`, `/guide/`, `/help/`, `/download/`) and Arabic (`/ar/…`), are written by
`scripts/site/marketing/build.mjs`. Do not edit their HTML by hand: change the words in `copy.en.mjs` /
`copy.ar.mjs`, or the setup steps in `steps.mjs`, and run the script. `--check` (in `workflow-lint.yml`) fails when a
page differs from its sources.

- **Layout.** A marketing page has `<body class="mk">`: full-width sections (`.band`, `.band.alt` on the card colour)
  instead of one card. The legal pages keep the one-card anatomy of section 2; the script only gives them the same
  top bar and footer.
- **Home (2026-12-31, replaced by section 8 on 2027-01-02).** Asked by the maintainer: impressive, focused on the key advantages, speaking to a
  parent who wants to protect a child without limiting their use of technology. The idea is the logo itself, a
  parent's arm around a child, left open. The page opens and closes on `primary` with the Embrace mark very large
  behind the words (geometry of `scripts/brand/render.mjs`, never mirrored; in Arabic the two phones keep their order and the mark
  moves with them). Then, in this
  order: the questions a parent carries, a day drawn to scale, the child's side, the serious moment, the controls,
  trust, setup, what works on which device, questions.
- **Inner pages (2027-01-02).** Same look, one step quieter: `<body class="mk home inner">`, a green `opening()` with the
  mark, then sections. Shared parts in `build.mjs`: `opening()`, `split()` (words beside a real screen), `choose()` (Android
  phone or iPhone, two radio buttons, no script), `stores()`; in the sheet also `ol.line` (joined steps) and `.get` (one
  panel per app). `READY` links a new page in the top bar and footer only once it exists. The delete-account page wears
  the same look; its words are read from the page itself and stay as reviewed.
- **Home type.** Headlines are larger than `type.scale`: `h1` 42 to 80 px at the normal text size, `h2` 30 to 48 px, by window width. The inner
  pages use 36 to 60 px and 26 to 36 px. All text sizes in the sheet are in `rem`, so they follow the reader's own setting; the home
  page is also checked at 320 px with the text doubled.
- **Home pictures** are the apps' own screens with a made-up family (`site/art/`): the parent screens are the Play
  listing's pictures, OSRA Kids' home is drawn from the app's code. Replace them when the listing's pictures change.
  They show the light theme in both themes.
- **Motion** is one thing: the mark draws itself when the home page opens. `prefers-reduced-motion` stops it.
- **Words.** Every product claim comes from `docs/store/play/store-listing-text.md` or the privacy policy. No
  competitor is named, and there are no invented reviews, numbers or awards. A limit is said where the advantage is
  said: which system a feature works on, and that the chat check can miss a message or be wrong. Prices stand on the prices page, in the plans part of the home
  page and in one answer, always with the later price beside the launch price. No date
  beyond "coming soon" and, for Windows and Mac, "coming soon in Q1 2027".
- **Downloads.** Store buttons are greyed "coming with the beta" until the listings are live, then the official store
  badges replace them. No installer is linked from GitHub Pages. The site names only apps a
  family can get, so OSRA Kids Full has no card (2026-12-24): it isn't released, and Google Play lets neither a
  monitoring app nor its listing lead to a version outside the store. Whether and where it gets a page is decided
  before its own release, together with its security gate.
- **Social row.** `SOCIAL` in `build.mjs` is empty until OSRA's accounts exist; an empty list renders no row.
  `--preview-social` fills it with placeholders for review screenshots only.
- **Arabic goes live only when its Bureau has signed.** `ARABIC_PUBLISHED` in `build.mjs` controls the English pages'
  link and hreflang to `/ar/`; it is true since the Bureau signed #670 (Karim approved the Arabic 2026-11-12). To
  hold Arabic back again, set it false and leave `site/ar/` out in `site-pages.yml`, together.
- **Opening and closing in dark** use the `card` colour, not `primary`, so a full-width section is not a wall of
  light mint.
- **No script.** The FAQ uses `details`/`summary`; nothing on these pages needs JavaScript.
- **Help videos** (#2658) stand in the guide, each language with its own. `videos.mjs` holds their YouTube ids; without
  an id the page shows nothing. The frame first holds our own still and a play link. Nothing is asked of YouTube before
  the reader presses play, and the line under the video says what Google receives then. No script is needed for this.
  Setup and problems show the film of the phone the reader chose; family and tips show both phones' films side by side.

## 8. A child's day (2027-01-02)

Asked by the maintainer: every page impressive, with pictures made for a computer and others for a phone, and words that
speak to a parent's wish to protect. One idea carries the home page: **one child, Maya, from waking up to falling asleep.** At each hour
stands a question a parent has, and OSRA's answer. It replaces the marble run of the same morning.

- **Order of the home page:** the day begins; why it matters, with two published figures; school, the wrong link, the chat; OSRA's own AI
  (the largest part); why early counts; SOS, extra time, sleep; then the child's side, the rules, a command's way, plans, trust, phones, questions.
- **Pages in this look:** home, prices, guide, help, how it works (`RUN` in `build.mjs`). The others follow; section 7's `opening()`,
  `split()` and `choose()` stay only until then.
- **One scene, one sentence.** `pic2(c, name)` places a scene, `plate(c, name, alt)` a free-standing object. No grid of cards, no
  icon tiles, no frame around a picture.
- **Two compositions.** Each scene exists for a computer (`-d`, words beside it) and for a phone (`-m`, words above it),
  switched at 900 px. `scenes.json` holds the sizes. Arabic has its own or a mirrored one; the ring, a clock and an app
  screen are never mirrored.
- **Colour follows the daylight**, from the tokens. Two neighbours never share a ground.
- **Words about the AI** say what it does and that it is ours. No percentages, no "best", no promise that it finds everything; its limits
  stand in the same part.
- **Figures** are published ones only, each with a link to its source.
- **No motion and no script.** On phones the page links stand behind a `details` button.
- **Type** is IBM Plex, large. Checked at 320 px with the text doubled.
- **A command's way** (`arrived()`): three numbered steps, pending, delivered, confirmed by device.
- **Two phones, one line** (`/how/`, `how.mjs`): an arrow from her phone to the parent's. It is broken while an SOS has no internet, absent
  at bedtime, and points the other way for a Lock. Drawn by the style sheet.
- **Android or iPhone** (`pick()`): two radio buttons that change the whole part below them.
- **Pictures** come from `scripts/site/art/` (see its README). Only the picture of the reader's width and language is loaded, the
  ones further down when the reader gets near.
