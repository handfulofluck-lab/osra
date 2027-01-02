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
- a page has no `lang`, or an Arabic page has no `dir="rtl"`;
- the sheet names a physical side;
- the body font is not the bundled IBM Plex.

## 6. Acceptance

A page is done when it passes the check and has been looked at in a browser in both themes at 390 px and at
desktop width, in each language it is published in, with no horizontal scroll.

## 7. Marketing pages (roadmap 3.21)

The home, download and guide pages, in English (`/`, `/download/`, `/guide/`) and Arabic (`/ar/…`), are written by
`scripts/site/marketing/build.mjs`. Do not edit their HTML by hand: change the words in `copy.en.mjs` /
`copy.ar.mjs` or `guide.en.html` / `guide.ar.html` and run the script. `--check` (in `workflow-lint.yml`) fails when a
page differs from its sources.

- **Layout.** A marketing page has `<body class="mk">`: full-width sections (`.band`, `.band.alt` on the card colour)
  instead of one card. The legal pages keep the one-card anatomy of section 2; the script only gives them the same
  top bar and footer.
- **Home (redesigned 2026-12-31).** Asked by the maintainer: impressive, focused on the key advantages, speaking to a
  parent who wants to protect a child without limiting their use of technology. The idea is the logo itself, a
  parent's arm around a child, left open. The page opens and closes on `primary` with the Embrace mark very large
  behind the words (geometry of `scripts/brand/render.mjs`, never mirrored; in Arabic the two phones keep their order and the mark
  moves with them). Then, in this
  order: the questions a parent carries, a day drawn to scale, the child's side, the serious moment, the controls,
  trust, setup, what works on which device, questions.
- **Home type.** Headlines are larger than `type.scale`: `h1` 42 to 80 px at the normal text size, `h2` 30 to 48 px, by window width. The other
  pages keep their sizes. All text sizes in the sheet are in `rem`, so they follow the reader's own setting; the home
  page is also checked at 320 px with the text doubled.
- **Home pictures** are the apps' own screens with a made-up family (`site/art/`): the parent screens are the Play
  listing's pictures, OSRA Kids' home is drawn from the app's code. Replace them when the listing's pictures change.
  They show the light theme in both themes.
- **Motion** is one thing: the mark draws itself when the home page opens. `prefers-reduced-motion` stops it.
- **Words.** Every product claim comes from `docs/store/play/store-listing-text.md` or the privacy policy. No
  competitor is named, and there are no invented reviews, numbers or awards. A limit is said where the advantage is
  said: which system a feature works on, and that the chat check can miss a message or be wrong. No price and no date
  beyond "coming soon" and "Mac 2027".
- **Downloads.** Store buttons are greyed "coming with the beta" until the listings are live, then the official store
  badges replace them. No installer is linked from GitHub Pages. The site names only apps a
  family can get, so OSRA Kids Full has no card and no link (2026-12-24): it isn't released, and Google Play lets
  neither a monitoring app nor its listing lead to a version outside the store. Its own page is held back, see 7.1.
- **Social row.** `SOCIAL` in `build.mjs` is empty until OSRA's accounts exist; an empty list renders no row.
  `--preview-social` fills it with placeholders for review screenshots only.
- **Arabic goes live only when its Bureau has signed.** `ARABIC_PUBLISHED` in `build.mjs` controls the English pages'
  link and hreflang to `/ar/`; it is true since the Bureau signed #670 (Karim approved the Arabic 2026-11-12). To
  hold Arabic back again, set it false and leave `site/ar/` out in `site-pages.yml`, together.
- **Opening and closing in dark** use the `card` colour, not `primary`, so a full-width section is not a wall of
  light mint.
- **No script.** The FAQ uses `details`/`summary`; nothing on these pages needs JavaScript.

### 7.1 Pages of the apps that come from this site

`/android/` and `/ar/android/` (OSRA Kids Full, ADR-0039) are written by the same script (`appPage` in `build.mjs`,
words under `apps` in the two copy files). They are finished pages, not announcements.

- **Privacy notice.** `/privacy/kids-full/` and `/ar/privacy/kids-full/` hold sections 1 to 6 of the notice for OSRA Kids Full word for word, without
  the passages about group titles, which come in when that feature is live. Its date is set on the day it goes online.
- **Held back.** `site-pages.yml` removes both pages and both notices before publishing and stops if a page that goes out names them. The
  lines come out only in the change that releases the app, after its `Security-signoff:` and its signed privacy
  notice.
- **The button** leads to one fixed address, `/android/osra-kids-full.apk`. The release puts the newest signed file
  there. The file is never committed.
- **Every line is read again on the release build** before the page goes online, and what the build doesn't do comes out.
- **The page fits the device it is opened on.** From 900 px it shows a QR code with the page's own address and the
  download only as a text link; below that the button, with "For your child's phone, not yours." above it. A page for
  a computer app does it the other way round. CSS decides, there is no script.
- **Tables turn into blocks** (`.stack`) when the reader's text size leaves no room for columns. Nothing that says what is
  kept, or for how long, may sit off the screen.
- **Warnings are explained before they appear:** Google Play Protect, Samsung's Auto Blocker, Android's restricted setting.
  Auto Blocker also stops *updates* of apps from outside Samsung's and Google's stores (Samsung's support page, read
  31 December 2026), so the page never says only "turn it on again".
- **Drawings** come from `scripts/site/full-install-art/`. They show where to tap, and are not screenshots.
