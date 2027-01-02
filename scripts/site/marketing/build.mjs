#!/usr/bin/env node
/**
 * Builds osratech.com's marketing pages (roadmap 3.21) from one template and two sets of words:
 *
 *   site/index.html            site/ar/index.html            home
 *   site/download/index.html   site/ar/download/index.html   downloads
 *   site/install/index.html    site/ar/install/index.html    where the Parent app's "Send install link" leads
 *   site/guide/index.html      site/ar/guide/index.html      the public guide
 *
 * and gives the legal pages (privacy, terms, delete-account in both languages) the same top bar and footer, leaving their text
 * untouched. Words live in copy.en.mjs / copy.ar.mjs and guide.en.html / guide.ar.html; style in site/style.css
 * (tokens only, checked by scripts/check-site-design.mjs). No script, tracker or third-party file on any page.
 *
 * Usage: node scripts/site/marketing/build.mjs [--check] [--preview-social]
 *   --check            write nothing; exit 1 if any page differs from what this script would write
 *   --preview-social   fill the social row with placeholder handles, for review screenshots only (never commit)
 */
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { icons } from "./icons.mjs";
import en from "./copy.en.mjs";
import ar from "./copy.ar.mjs";
import pricingEn from "./pricing.en.mjs";
import pricingAr from "./pricing.ar.mjs";
import downloadEn from "./download.en.mjs";
import downloadAr from "./download.ar.mjs";
import VIDEOS from "./videos.mjs";
import { SETUP, PROBLEMS } from "./steps.mjs";
import how from "./how.mjs";
import features from "./features.mjs";

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(HERE, "../../..");
const SITE = join(ROOT, "site");
const args = process.argv.slice(2);
const CHECK = args.includes("--check");
const PREVIEW_SOCIAL = args.includes("--preview-social");
for (const a of args) if (!["--check", "--preview-social"].includes(a)) { console.error(`unrecognised argument: ${a}`); process.exit(2); }

// OSRA's own social accounts. Empty until the maintainer creates them and gives the handles: an empty list
// renders no social row at all, so the live site never links to an account that does not exist.
const SOCIAL = PREVIEW_SOCIAL
  ? [
      { net: "instagram", name: "Instagram", href: "#social-placeholder" },
      { net: "tiktok", name: "TikTok", href: "#social-placeholder" },
      { net: "x", name: "X", href: "#social-placeholder" },
      { net: "youtube", name: "YouTube", href: "#social-placeholder" },
      { net: "linkedin", name: "LinkedIn", href: "#social-placeholder" },
    ]
  : [];

// The Arabic pages are built and reviewed, but published only after the Arabic Language Bureau signs them
// (site-pages.yml leaves site/ar/ out until then). While this is false, the English pages carry no link or
// hreflang to /ar/, so the live site never points at a page that is not there.
const ARABIC_PUBLISHED = true;
const showOther = (c) => c.lang === "ar" || ARABIC_PUBLISHED;

// Pages in the top bar and footer. A page is linked only when it stands here as true, so nothing leads to an empty address.
// Set it to true in the same commit that adds the page.
const READY = { features: true, how: true, help: true };

const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
const p = (c, path) => (c.lang === "ar" ? `/ar${path}` : path); // a marketing page in the reader's language

function head(c, { title, description, path, alt }) {
  return `<!doctype html>
<html lang="${c.lang}"${c.dir === "rtl" ? ' dir="rtl"' : ""}>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="theme-color" content="#F4F8F6" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#0E1417" media="(prefers-color-scheme: dark)">
<title>${esc(title)}</title>
<meta name="description" content="${esc(description)}">
<meta property="og:title" content="${esc(title)}">
<meta property="og:description" content="${esc(description)}">
<meta property="og:type" content="website">
<meta property="og:url" content="https://osratech.com${path}">
<meta property="og:image" content="https://osratech.com/apple-touch-icon.png">
<link rel="canonical" href="${path}">
<link rel="alternate" hreflang="${c.lang}" href="${path}">
${showOther(c) ? `<link rel="alternate" hreflang="${c.other.lang}" href="${alt}">\n` : ""}<link rel="icon" href="/icon.svg" type="image/svg+xml">
<link rel="apple-touch-icon" href="/apple-touch-icon.png">
<link rel="stylesheet" href="/style.css">
</head>
`;
}

const navLinks = (c) => [
  ["features", READY.features ? p(c, "/features/") : `${c.root}#features`, c.nav.features],
  ...(READY.how ? [["how", p(c, "/how/"), c.nav.how]] : []),
  ["guide", p(c, "/guide/"), c.nav.guide],
  ...(READY.help ? [["help", p(c, "/help/"), c.nav.help]] : []),
  ["pricing", p(c, "/pricing/"), c.nav.pricing],
  ["download", p(c, "/download/"), c.nav.download],
];

function topbar(c, current, alt) {
  const link = (href, label, key) => `<a class="wide" href="${href}"${current === key ? ' aria-current="page"' : ""}>${esc(label)}</a>`;
  return `<a class="skip" href="#content">${esc(c.nav.skip)}</a>
<header class="top">
<a class="brand" href="${c.root}" aria-label="OSRA"><img src="/icon.svg" alt="" width="32" height="32">OSRA <span lang="ar" dir="rtl">أسرة</span></a>
<nav aria-label="${esc(c.nav.site)}">${navLinks(c).map(([key, href, label]) => link(href, label, key)).join("")}${showOther(c) ? `<a href="${alt}" hreflang="${c.other.lang}" lang="${c.other.lang}">${esc(c.other.label)}</a>` : ""}<a class="cta" href="${c.beta}">${esc(c.nav.join)}</a></nav>
<details class="menu"><summary>${esc(c.nav.menu)}</summary><ul>${navLinks(c).map(([key, href, label]) => `<li><a href="${href}"${current === key ? ' aria-current="page"' : ""}>${esc(label)}</a></li>`).join("")}</ul></details>
</header>
`;
}

function footer(c) {
  const f = c.foot;
  const li = (href, label, extra = "") => `<li><a href="${href}"${extra}>${esc(label)}</a></li>`;
  const enOnly = c.lang === "ar" ? ' hreflang="en"' : "";
  const social = SOCIAL.length
    ? `<div class="social" aria-label="${esc(f.follow)}">${SOCIAL.map((s) => `<a href="${s.href}" aria-label="${esc(s.name)}" rel="me noopener">${icons[s.net]}</a>`).join("")}</div>`
    : "";
  return `<footer>
<div class="foot">
<div><a class="brand" href="${c.root}" aria-label="OSRA"><img src="/icon.svg" alt="" width="32" height="32">OSRA <span lang="ar" dir="rtl">أسرة</span></a><p>${esc(f.tagline)}</p>${social}</div>
<div><h4>${esc(f.product)}</h4><ul>${li(READY.features ? p(c, "/features/") : `${c.root}#features`, f.links.features)}${li(READY.how ? p(c, "/how/") : `${c.root}#how`, f.links.how)}${li(p(c, "/pricing/"), c.nav.pricing)}${li(p(c, "/download/"), f.links.download)}${li(p(c, "/guide/"), f.links.guide)}</ul></div>
<div><h4>${esc(f.support)}</h4><ul>${READY.help ? li(p(c, "/help/"), c.nav.help) : ""}${li("mailto:support@osratech.com", f.links.email)}${li(p(c, "/delete-account"), f.links.del)}</ul></div>
<div><h4>${esc(f.legal)}</h4><ul>${li("/privacy", f.links.privacy, enOnly)}${li("/terms", f.links.terms, enOnly)}</ul></div>
</div>
<div class="legal"><span dir="ltr">${esc(f.copy)} · osratech.com</span><span>${esc(f.notAffiliated)}</span></div>
</footer>
`;
}

// Pages in the look of the day (WEBSITE.md section 8). The others follow one by one.
const RUN = new Set(["home", "pricing", "download", "guide", "help", "how", "features"]);
const pricingCopy = (c) => (c.lang === "ar" ? pricingAr : pricingEn);
const downloadCopy = (c) => (c.lang === "ar" ? downloadAr : downloadEn);
function page(c, { key, path, alt, title, description, body }) {
  return `${head(c, { title, description, path, alt })}<body class="mk home${RUN.has(key) ? " run" : " inner"}">
${topbar(c, key, alt)}<main id="content">
${body}</main>
${footer(c)}</body>
</html>
`;
}

// A real screen of the shipped apps in a plain phone frame. The pictures are the store listing's own
// (docs/store/play/images/) and OSRA Kids' home, drawn from the apps' code with a made-up family.
const shot = (c, name, alt, { w = 720, h = 1440, eager = false } = {}) =>
  `<span class="dev"><img src="/art/${name}-${c.lang}.webp" alt="${esc(alt)}" width="${w}" height="${h}"${eager ? "" : ' loading="lazy"'}></span>`;
const KIDS = { w: 720, h: 1560 };

// The Embrace mark (docs/design/BRAND.md, geometry of scripts/brand/render.mjs unchanged), large, behind the words.
const RING = '<svg class="ring" viewBox="16 16 68 68" aria-hidden="true"><path pathLength="1" d="M76 50 A26 26 0 1 1 50 24" fill="none" stroke-width="12" stroke-linecap="round"/><circle cx="68.4" cy="31.6" r="7.5" fill="#FFB454"/></svg>';

// The green opening of every page but the home page: one headline, one sentence, at most two buttons, and one or two
// real screens that rise from its lower edge. pics = ready shot(...) strings; the first one stands behind.
const opening = ({ h1, lede = "", actions = "", fine = "", pics = [] }) => `<section class="open sub${pics.length ? "" : " plain"}">${RING}<div class="wrap">
<div class="say">
<h1>${esc(h1)}</h1>${lede ? `\n<p class="lede">${esc(lede)}</p>` : ""}${actions ? `\n<div class="actions">${actions}</div>` : ""}${fine ? `\n<p class="fine">${esc(fine)}</p>` : ""}
</div>${pics.length ? `\n<div class="pair">${pics.map((x, i) => `<figure class="${i ? "b" : "a"}">${x}</figure>`).join("")}</div>` : ""}
</div></section>
`;
const store = (label, top) => `<span class="store" aria-disabled="true"><span><small>${esc(top)}</small>${esc(label)}</span></span>`;
const stores = (d) => `<div class="actions">${store(d.play, d.getOn)}${store(d.appstore, d.downloadOn)}</div>`;

// Words on one side, a real screen on the other. Put several below each other and the sides change by themselves.
// body = ready HTML; pic = a ready shot(...) string.
const split = (body, pic) => `<div class="split"><div>${body}</div><div class="pic">${pic}</div></div>`;

// "Android phone" or "iPhone": two radio buttons, no script. Both parts are in the page; without the style sheet both show.
// Use it once per page (id makes the names unique if a page needs two).
const choose = (legend, [aLabel, aHtml], [bLabel, bHtml], id = "phone") => `<div class="choose" role="group" aria-label="${esc(legend)}">
<input type="radio" name="${id}" id="${id}-a" checked><label for="${id}-a">${esc(aLabel)}</label><input type="radio" name="${id}" id="${id}-b"><label for="${id}-b">${esc(bLabel)}</label>
<div class="part a">${aHtml}</div>
<div class="part b">${bHtml}</div>
</div>`;

// The scenes (docs/design/WEBSITE.md section 8): one child's day, drawn by scripts/site/art/. Each scene is composed twice,
// wide (-d) and for a phone (-m), and once per direction of reading. scenes.json holds their sizes.
const SCENES = JSON.parse(readFileSync(join(HERE, "scenes.json"), "utf8"));
const pic2 = (c, name, alt = "", eager = false) => {
  const { d, m } = SCENES[name];
  const src = (k) => `/art/run/${name}-${k}-${c.lang}.webp`;
  return `<div class="art s-${name}"><picture><source media="(max-width: 899px)" srcset="${src("m")}" width="${m[0]}" height="${m[1]}"><img src="${src("d")}" alt="${esc(alt)}" width="${d[0]}" height="${d[1]}"${eager ? ' fetchpriority="high"' : ' loading="lazy"'}></picture></div>`;
};
// One picture for every width (a plate with phones or houses on it).
const plate = (c, name, alt, { lang = c.lang, h = 1100 } = {}) => `<img class="plate" src="/art/run/${name}-${lang}.webp" alt="${esc(alt)}" width="1200" height="${h}" loading="lazy">`;
// The way of a command in three steps: sent, received, done.
const arrived = (c) => `<section class="band deep2" id="commands"><div class="wrap">
<h2>${esc(c.guide.sent.h2)}</h2><p class="lede">${esc(c.guide.sent.lede)}</p>
<ol class="sent">
${c.guide.sent.items.map((y) => `<li><h3>${esc(y[0])}</h3><p>${esc(y[1])}</p></li>`).join("\n")}
</ol>
</div></section>`;
function home(c) {
  const h = c.hero, w = c.worries.rows, m = c.day.moments;
  // One stop of the day: the hour, the question a parent has at that hour, the answer, and its scene.
  const stop = (name, time, title, text, more = "") => `<section class="stop ${name}" id="${name}"><div class="wrap"><div class="say">
<h2>${time ? `<time>${time}</time> ` : ""}${esc(title)}</h2>
<p>${esc(text)}</p>${more}
</div></div>
${pic2(c, name)}
</section>
`;
  const alert = `<div class="talk"><div class="note"><span class="ic">${icons.bell}</span><p><small>${esc(c.alert.cardLabel)}</small><b>${esc(c.alert.cardTitle)}</b><span>${esc(c.alert.cardMeta)}</span></p></div></div>`;
  const list = (items, cls = "say2") => `<ul class="${cls}">\n${items.map((x) => `<li><h3>${esc(x.title)}</h3><p>${esc(x.text)}</p></li>`).join("\n")}\n</ul>`;
  const body = `<section class="stop dawn" id="top"><div class="wrap"><div class="say">
<h1>${esc(h.h1)}</h1>
<p class="lede">${esc(h.lede)}</p>
<div class="actions"><a class="button" href="${c.beta}">${esc(h.primary)}</a><a class="button ghost" href="#school">${esc(h.secondary)}</a></div>
<p class="fine">${esc(h.fine)}</p>
</div></div>
${pic2(c, "wake", "", true)}
</section>

<section class="band" id="why"><div class="wrap">
<h2>${esc(c.need.h2)}</h2><p class="lede">${esc(c.need.lede)}</p>
<ul class="figures">
${c.need.facts.map((x) => `<li><p><b>${esc(x.n)}</b> ${esc(x.text)}</p><a href="${x.href}" rel="noopener"${c.lang === "ar" && !x.href.includes("/ar/") ? ' hreflang="en"' : ""}>${esc(x.source)}</a></li>`).join("\n")}
</ul>
</div></section>

${stop("school", m[0].time, w[0].q, w[0].a)}
${stop("link", m[1].time, w[2].q, w[2].a)}
${stop("chat", "16:20", w[1].q, w[1].a, alert)}
<section class="stop ai" id="ai"><div class="wrap"><div class="say">
<h2>${esc(c.ai.h2)}</h2>
<p class="lede">${esc(c.ai.lede)}</p>
</div></div>
${pic2(c, "ai")}
<div class="wrap below">
${list(c.ai.items, "four")}
<p class="fine">${esc(c.ai.fine)}</p>
</div></section>

<section class="band sand" id="alerts"><div class="wrap">
<h2>${esc(c.alert.h2)}</h2>
<div class="cols"><p class="lede">${esc(c.alert.lede)}</p>
<figure class="coach"><blockquote>${esc(c.alert.coach)}</blockquote><figcaption>${esc(c.alert.coachNote)}</figcaption></figure></div>
${list(c.alert.facts, "three")}
</div></section>

${stop("sos", "17:40", w[4].q, w[4].a)}
${stop("ask", m[2].time, m[2].title, m[2].text)}
${stop("sleep", m[3].time, w[3].q, w[3].a)}
<section class="band kids" id="room"><div class="wrap side">
<div><h2>${esc(c.room.h2)}</h2><p class="lede">${esc(c.room.lede)}</p>${list(c.room.items)}</div>
${plate(c, "duo-m", `${c.hero.parentAlt} ${c.hero.kidsAlt}`)}
</div></section>

<section class="band" id="features"><div class="wrap">
<div class="side flip"><div><h2>${esc(c.control.h2)}</h2><p class="lede">${esc(c.control.lede)}</p>${list([c.control.rules, c.control.web])}</div>
${plate(c, "rules-m", `${c.control.rules.alt} ${c.control.web.alt}`)}</div>
${list(c.control.small, "four")}
</div></section>

${arrived(c)}

<section class="band dusk" id="plans"><div class="wrap">
<h2>${esc(c.pricing.h2)}</h2><p class="lede">${esc(c.pricing.short)}</p>
${plans(c)}
<p class="more"><a href="${p(c, "/pricing/")}">${esc(c.pricing.link)}</a></p>
</div></section>

<section class="band dark" id="trust"><div class="wrap">
<h2>${esc(c.trust.h2)}</h2><p class="lede">${esc(c.trust.lede)}</p>
${list(c.trust.items, "four")}
<p class="more"><a href="/privacy"${c.lang === "ar" ? ' hreflang="en"' : ""}>${esc(c.trust.link)}</a></p>
</div></section>

<section class="band" id="platforms"><div class="wrap">
<h2>${esc(c.platforms.h2)}</h2><p class="lede">${esc(c.platforms.lede)}</p>
<div class="systems">
${c.platforms.items.map((x) => `<section><h3>${esc(x.title)}</h3><p class="when">${esc(x.status)}</p><ul>${x.lines.map((l) => `<li>${esc(l)}</li>`).join("")}</ul></section>`).join("\n")}
</div>
<p class="more"><a href="${p(c, "/download/")}">${esc(c.platforms.link)}</a></p>
</div></section>

<section class="band kids" id="faq"><div class="wrap ask2">
<h2>${esc(c.faq.h2)}</h2>
<div class="faq">
${c.faq.items.map((x) => `<details><summary>${esc(x.q)}</summary><p>${esc(x.a)}</p></details>`).join("\n")}
</div>
</div></section>

<section class="stop close" id="join"><div class="wrap"><div class="say">
<h2>${esc(c.closing.h2)}</h2>
<p class="lede">${esc(c.closing.lede)}</p>
<div class="actions"><a class="button" href="${c.beta}">${esc(c.closing.primary)}</a><a class="button ghost" href="${p(c, "/pricing/")}">${esc(c.closing.secondary)}</a></div>
</div></div>
${pic2(c, "close")}
</section>
`;
  return page(c, { key: "home", path: c.root, alt: c.other.href, title: c.title, description: c.description, body });
}

// The two plans. Prices decided by the maintainer on 2 Jan 2027; monthly only. Nothing can be bought yet, so no buy button.
function plans(c) {
  const t = c.pricing;
  return `<div class="plans">
${t.plans.map((x, i) => `<section class="plan">${plate(c, `plan${i + 1}-m`, x.alt, { lang: "en", h: 800 })}<h3>${esc(x.name)}</h3>
<p class="price"><b dir="ltr">${esc(x.price)}</b> <span>${esc(t.per)}</span></p>
<p class="then">${esc(x.then)}</p>
<p>${esc(x.fits)}</p>
<p class="year">${esc(x.year)}</p></section>`).join("\n")}
</div>
<p class="until">${esc(t.until)}</p>`;
}

function pricing(c) {
  const pr = pricingCopy(c);
  const enOnly = c.lang === "ar" ? ' hreflang="en"' : "";
  const tiersHtml = pr.hero.tiers
    .map(
      (t) => `<article class="plan-tier${t.featured ? " featured" : ""}">
${plate(c, t.plate, t.alt, { lang: "en", h: 800 })}
<h2>${esc(t.name)}</h2>
<ul class="plan-limits"><li>${esc(t.children)}</li><li>${esc(t.devices)}</li></ul>
<div class="plan-prices">
${t.rows
  .map(
    (r) => `<div class="plan-row">
<span class="plan-kind">${esc(r.kind)}</span>
<div class="plan-pair">
<div class="plan-cell launch"><span class="plan-cell-label">${esc(pr.hero.colLaunch)}</span><strong class="plan-val" dir="ltr">${esc(r.launchPrice)}</strong><span class="plan-sub">${esc(r.launchSub)}</span></div>
<div class="plan-cell full"><span class="plan-cell-label">${esc(pr.hero.colFull)}</span><strong class="plan-val" dir="ltr">${esc(r.fullPrice)}</strong><span class="plan-sub">${esc(r.fullSub)}</span></div>
</div>
</div>`
  )
  .join("\n")}
</div>
<p class="plan-note">${esc(t.note)}</p>
</article>`
    )
    .join("\n");

  const body = `<section class="stop dawn price" id="top"><div class="wrap"><div class="say">
<h1>${esc(pr.hero.h1)}</h1>
<p class="lede">${esc(pr.hero.lede)}</p>
<p class="fine">${esc(pr.hero.status)}</p>
</div>
<div class="plan-tiers">
${tiersHtml}
</div>
<div class="plan-offer">
<div><h3>${esc(pr.hero.offerTitle)}</h3><p>${esc(pr.hero.offerText)}</p><p class="plan-down">${esc(pr.hero.changeDown)}</p></div>
<p class="plan-tax">${esc(pr.hero.taxNote)}</p>
</div>
</div></section>

<section class="band dusk" id="trial"><div class="wrap">
<h2>${esc(pr.trial.h2)}</h2>
<p class="lede">${esc(pr.trial.lede)}</p>
<div class="trial-strip" aria-hidden="true">
<span class="trial-free">${esc(pr.trial.bar.free)}</span>
<span class="trial-check">${esc(pr.trial.bar.check)}</span>
<span class="trial-after">${esc(pr.trial.bar.after)}</span>
</div>
<ol class="trial-steps">
${pr.trial.steps.map((s) => `<li><span class="trial-label">${esc(s.label)}</span><h3>${esc(s.title)}</h3><p>${esc(s.text)}</p></li>`).join("\n")}
</ol>
<p class="notice trial-notice">${esc(pr.trial.usNote)}</p>
</div></section>

<section class="band" id="included"><div class="wrap">
<div class="side flip">
<div><h2>${esc(pr.included.h2)}</h2><p class="lede">${esc(pr.included.lede)}</p></div>
${plate(c, "duo-m", `${c.hero.parentAlt} ${c.hero.kidsAlt}`)}
</div>
<ul class="four plan-ledger">
${pr.included.items.map((x) => `<li><h3>${esc(x.title)}</h3><p>${esc(x.text)}</p></li>`).join("\n")}
</ul>
</div></section>

<section class="band sand" id="billing"><div class="wrap">
<h2>${esc(pr.billing.h2)}</h2>
<p class="lede">${esc(pr.billing.lede)}</p>
<dl class="fixes plan-fixes">
${pr.billing.rows.map((r) => `<div><dt>${esc(r.q)}</dt><dd>${esc(r.a)}</dd></div>`).join("\n")}
</dl>
</div></section>

<section class="band kids" id="pricing-faq"><div class="wrap ask2">
<div>
<h2>${esc(pr.faq.h2)}</h2>
<p class="fine">${esc(pr.faq.termsPrefix)}<a href="/terms"${enOnly}>${esc(pr.faq.termsLink)}</a>.</p>
</div>
<div class="faq">
${pr.faq.items.map((x) => `<details><summary>${esc(x.q)}</summary><p>${esc(x.a)}</p></details>`).join("\n")}
</div>
</div></section>

<section class="stop close" id="join"><div class="wrap"><div class="say">
<h2>${esc(c.closing.h2)}</h2>
<p class="lede">${esc(c.closing.lede)}</p>
<div class="actions"><a class="button" href="${p(c, "/download/")}">${esc(pr.closing.primary)}</a><a class="button ghost" href="${c.beta}">${esc(pr.closing.secondary)}</a></div>
</div></div>
${pic2(c, "close")}
</section>
`;
  return page(c, { key: "pricing", path: p(c, "/pricing/"), alt: c.lang === "ar" ? "/pricing/" : "/ar/pricing/", title: pr.title, description: pr.description, body });
}

function download(c) {
  const d = c.download;
  const x = downloadCopy(c);
  const app = (a, req, pic) => `<article class="get"><div><h2>${esc(a.title)}</h2><p class="req">${esc(a.sub)}</p>
<p>${esc(a.text)}</p>
<p class="get-req">${esc(req)}</p>
<span class="status">${esc(x.soon)}</span>
${stores(d)}</div>${pic}</article>`;
  const platCol = (pl) => `<section class="plat-col"><div class="plat-head"><span class="tile">${icons[pl.icon]}</span><div><h3>${esc(pl.title)}</h3><p class="req">${esc(pl.req)}</p></div></div>
<ul class="plat-list">${pl.lines.map((l) => `<li>${esc(l)}</li>`).join("")}</ul></section>`;

  const body = `<section class="stop dawn dl-open" id="top"><div class="wrap"><div class="say">
<h1>${esc(d.h1)}</h1>
<p class="lede">${esc(x.lede)}</p>
<p class="fine">${esc(c.hero.fine)}</p>
</div></div>
${pic2(c, "setup", "", true)}
</section>

<section class="band" id="apps"><div class="wrap gets">
${app(d.parent, x.parentReq, shot(c, "parent-home", c.hero.parentAlt, { eager: true }))}
${app(d.kids, x.kidsReq, shot(c, "kids-home", c.hero.kidsAlt, { ...KIDS, eager: true }))}
</div></section>

<section class="band kids" id="platforms"><div class="wrap">
<h2>${esc(x.compare.h2)}</h2>
<p class="lede">${esc(x.compare.lede)}</p>
<div class="plat-split">
${platCol(x.compare.android)}
${platCol(x.compare.ios)}
</div>
<p class="comp-note">${esc(x.compare.sosNote)}</p>
</div></section>

<section class="band dusk" id="computers"><div class="wrap">
<h2>${esc(d.computers.h2)}</h2>
<p class="lede">${esc(d.computers.lede)}</p>
<p class="comp-note"><strong>${esc(x.q1Note)}</strong></p>
<p class="comp-note">${esc(x.computersNote)}</p>
<dl class="fixes dl-comp">
<div><dt>${esc(d.windows.title)} <span class="status later">${esc(d.windows.status)}</span></dt><dd><strong>${esc(x.windowsReq)}</strong><br>${esc(d.windows.text)}</dd></div>
<div><dt>${esc(d.mac.title)} <span class="status later">${esc(d.mac.status)}</span></dt><dd><strong>${esc(x.macReq)}</strong><br>${esc(d.mac.text)}</dd></div>
</dl>
</div></section>

<section class="band sand" id="setup"><div class="wrap side">
<div>
<h2>${esc(x.after.h2)}</h2>
<p class="lede">${esc(x.after.lede)}</p>
<ol class="route">
${c.how.steps.map((s) => `<li><b>${esc(s.title)}</b>${esc(s.text)}</li>`).join("\n")}
</ol>
<p class="more dl-more"><a href="${p(c, "/guide/")}">${esc(c.how.link)}</a><a href="${p(c, "/pricing/")}">${esc(x.after.pricingLink)}</a></p>
</div>
<div class="dl-pic">${shot(c, "kids-see", x.after.picAlt, KIDS)}</div>
</div></section>

<section class="band dark" id="authentic"><div class="wrap dl-safe">
<div>
<span class="safe-ic">${icons.shield}</span>
<h2>${esc(d.safe.h2)}</h2>
<p class="lede">${esc(d.safe.text)}</p>
</div>
<div class="dl-beta">
<h3>${esc(d.beta.h2)}</h3>
<p>${esc(d.beta.lede)}</p>
<div class="actions"><a class="button" href="${c.beta}">${esc(d.beta.button)}</a></div>
</div>
</div></section>
`;
  return page(c, { key: "download", path: p(c, "/download/"), alt: c.lang === "ar" ? "/download/" : "/ar/download/", title: d.title, description: d.description, body });
}

// The address the Parent app shares ("Send install link", pair_p05_screen.dart). It is opened on the child's phone,
// so it names OSRA Kids only. The store badges become links when each store has the app.
function install(c) {
  const i = c.install;
  const d = c.download;
  const body = `${opening({ h1: i.h1, lede: i.lede, pics: [shot(c, "kids-home", c.hero.kidsAlt, { ...KIDS, eager: true })] })}
<section class="band"><div class="wrap">
<ol class="line">
<li><h2>${esc(i.steps[0].title)}</h2><p>${esc(i.steps[0].text)}</p>
<span class="status">${esc(d.soon)}</span>
${stores(d)}</li>
${i.steps.slice(1).map((s) => `<li><h2>${esc(s.title)}</h2><p>${esc(s.text)}</p></li>`).join("\n")}
</ol>
<p class="more"><a href="${p(c, "/guide/")}">${esc(i.link)}</a></p>
</div></section>
`;
  return page(c, { key: "install", path: p(c, "/install/"), alt: c.lang === "ar" ? "/install/" : "/ar/install/", title: i.title, description: i.description, body });
}

// A help video from YouTube, without any script. The frame first holds a page of our own: our still and a play link.
// Only that link leads to YouTube, so nothing is asked of YouTube, and nothing stored for it, before the reader
// presses play. The frame starts on our own page, so its rights name YouTube's player: without the
// name one press would not start the film and full screen would stay off. The line under the video says so. Without an id
// in videos.mjs the page shows nothing here.
function video(c, phone, name, named = false) {
  const v = c.guide.videos, id = VIDEOS[phone]?.[name]?.[c.lang];
  if (id === undefined || !v[name]) throw new Error(`no video named ${phone}/${name} for ${c.lang}`);
  if (!id) return "";
  if (!/^[\w-]{11}$/.test(id)) throw new Error(`videos.mjs: ${phone}.${name}.${c.lang} is not a YouTube id`);
  const title = named ? `${c.guide[phone]}: ${v[name]}` : v[name];
  const still = `/guide/img/video-${phone}-${name}-${c.lang}.webp`;
  if (!existsSync(join(SITE, still))) throw new Error(`site${still} is missing`);
  const inner = `<!doctype html><html lang="${c.lang}" dir="${c.lang === "ar" ? "rtl" : "ltr"}"><meta charset="utf-8"><title>${esc(title)}</title><link rel="stylesheet" href="/style.css"><body class="still"><a href="https://www.youtube-nocookie.com/embed/${id}?autoplay=1&amp;playsinline=1&amp;rel=0&amp;hl=${c.lang}"><img src="${still}" alt=""><span class="button">${esc(v.play)}</span></a></body></html>`;
  return `<figure class="video"><iframe title="${esc(title)}" srcdoc="${inner.replace(/&/g, "&amp;").replace(/"/g, "&quot;")}" allow="${["autoplay", "encrypted-media", "fullscreen", "picture-in-picture"].map((f) => `${f} https://www.youtube-nocookie.com`).join("; ")}" allowfullscreen referrerpolicy="strict-origin-when-cross-origin"></iframe>
<figcaption><strong>${esc(title)}</strong> ${esc(v.note)} <a href="https://policies.google.com/privacy?hl=${c.lang}">${esc(v.policy)}</a></figcaption></figure>
`;
}

// Where a part of a page speaks about both phones, its two films stand side by side, each with its phone's name.
function films(c, name) {
  const both = ["android", "iphone"].map((phone) => video(c, phone, name, true)).join("");
  return both && `<div class="films">${both}</div>\n`;
}

// "Android" or "iPhone" for a whole part of a page: two radio buttons, no script. Each part may hold full-width sections.
const pick = (c, a, b) => `<div class="pick" role="group" aria-label="${esc(c.guide.which)}">
<input type="radio" name="phone" id="phone-a" checked><input type="radio" name="phone" id="phone-b">
<div class="tabs"><p>${esc(c.guide.which)}</p><div><label for="phone-a">${esc(c.guide.android)}</label><label for="phone-b">${esc(c.guide.iphone)}</label></div></div>
<div class="part a">${a}</div>
<div class="part b">${b}</div>
</div>`;
// The opening of an inner page: the words in the free corner, a scene behind them.
const open2 = (c, { h1, lede, more = "", scene }) => `<section class="stop dawn" id="top"><div class="wrap"><div class="say">
<h1>${esc(h1)}</h1>
<p class="lede">${esc(lede)}</p>${more}
</div></div>
${pic2(c, scene, "", true)}
</section>
`;
const L = (c) => (c.lang === "ar" ? 2 : 1);

function guide(c) {
  const g = c.guide;
  const GROUND = { first: "", switches: "kids", pair: "sand", rules: "dusk" };
  const setup = (phone) => {
    let n = 0;
    const film = video(c, phone, "setup");
    return (film ? `<section class="band"><div class="wrap">${film}</div></section>\n` : "") + SETUP[phone].map((stage, i) => {
      let who = "";
      const first = n + 1;
      const steps = stage.steps.map((st) => {
        n++;
        const label = st[0] === who ? "" : `<b>${esc(g.who[st[0]])}</b>`;
        who = st[0];
        return `<li>${label}${esc(st[L(c)])}</li>`;
      }).join("\n");
      return `<section class="band ${GROUND[stage.key]}"><div class="wrap side${i % 2 ? " flip" : ""}">
<div><h2>${esc(g.stages[stage.key])}</h2>
<ol class="route" start="${first}" style="counter-reset: n ${first - 1}">
${steps}
</ol>${stage.note ? `<p class="hint">${esc(stage.note[c.lang === "ar" ? 1 : 0])}</p>` : ""}</div>
${plate(c, `${stage.key}-m`, g.alts[stage.key])}
</div></section>`;
    }).join("\n");
  };
  const items = (x) => x.map((y) => `<li><h3>${esc(y[0])}</h3><p>${esc(y[1])}</p></li>`).join("\n");
  const body = `${open2(c, { h1: g.h1, lede: g.lede, scene: "setup", more: `\n<ul class="jump">${g.jump.map(([id, t]) => `<li><a href="#${id}">${esc(t)}</a></li>`).join("")}</ul>` })}
<div id="setup">${pick(c, setup("android"), setup("iphone"))}</div>

<section class="band" id="daily"><div class="wrap">
<h2>${esc(g.daily.h2)}</h2>
${films(c, "tips")}<ul class="three wide3">
${items(g.daily.items)}
</ul>
</div></section>

${arrived(c)}

<section class="band kids" id="devices"><div class="wrap">
<h2>${esc(g.more.h2)}</h2><p class="lede">${esc(g.more.lede)}</p>
${films(c, "family")}<ul class="four">
${items(g.more.items)}
</ul>
</div></section>

<section class="stop sos" id="help"><div class="wrap"><div class="say">
<h2>${esc(g.stuck.h2)}</h2>
<p>${esc(g.stuck.text)}</p>
<p class="actions"><a class="button solid" href="${p(c, "/help/")}">${esc(g.stuck.button)}</a></p>
</div></div>
${pic2(c, "sos")}
</section>

<section class="band dark" id="privacy"><div class="wrap">
<h2>${esc(g.leave.h2)}</h2>
<ul class="three">
${items(g.leave.items)}
</ul>
<p class="more"><a href="${p(c, "/delete-account")}">${esc(c.foot.links.del)}</a> <a href="/privacy"${c.lang === "ar" ? ' hreflang="en"' : ""}>${esc(c.foot.links.privacy)}</a></p>
</div></section>
`;
  return page(c, { key: "guide", path: p(c, "/guide/"), alt: c.lang === "ar" ? "/guide/" : "/ar/guide/", title: g.title, description: g.description, body });
}

// Help: six problems for each kind of phone, each answered in two sentences.
function help(c) {
  const h = c.help, at = c.lang === "ar" ? 1 : 0;
  const part = (phone) => `<section class="band"><div class="wrap">${video(c, phone, "problems")}<dl class="fixes">
${PROBLEMS[phone].map((x) => `<div><dt>${esc(x[at][0])}</dt><dd>${esc(x[at][1])}</dd></div>`).join("\n")}
</dl></div></section>`;
  const body = `${open2(c, { h1: h.h1, lede: h.lede, scene: "sos" })}
${pick(c, part("android"), part("iphone"))}
<section class="band dusk"><div class="wrap">
<h2>${esc(h.write.h2)}</h2><p class="lede">${esc(h.write.text)}</p>
<p class="mailto"><a href="mailto:support@osratech.com" dir="ltr">support@osratech.com</a></p>
</div></section>
`;
  return page(c, { key: "help", path: p(c, "/help/"), alt: c.lang === "ar" ? "/help/" : "/ar/help/", title: h.title, description: h.description, body });
}

// The legal pages keep their own text (reviewed and approved as it is); only the top bar and footer change.
// The delete-account page also exists in Arabic, so its two versions link to each other.
function legal(file, html, c, alt) {
  const enOnly = c.lang === "ar" ? ' hreflang="en"' : "";
  const l = c.foot.links;
  const other = alt ? `<a href="${alt}" hreflang="${c.other.lang}" lang="${c.other.lang}">${esc(c.other.label)}</a>` : "";
  const top = `<header class="top">
<a class="brand" href="${c.root}" aria-label="OSRA"><img src="/icon.svg" alt="" width="32" height="32">OSRA <span lang="ar" dir="rtl">أسرة</span></a>
<nav aria-label="${esc(c.nav.site)}"><a href="${c.root}#features">${esc(c.nav.features)}</a><a href="${p(c, "/guide/")}">${esc(c.nav.guide)}</a><a href="${p(c, "/download/")}">${esc(c.nav.download)}</a>${other}<a href="mailto:support@osratech.com">${esc(c.foot.support)}</a></nav>
</header>`;
  const foot = `<footer>OSRA · <a href="${c.root}">osratech.com</a> · <a href="${p(c, "/guide/")}">${esc(c.nav.guide)}</a> · <a href="${p(c, "/download/")}">${esc(c.nav.download)}</a> · <a href="/privacy"${enOnly}>${esc(l.privacy)}</a> · <a href="/terms"${enOnly}>${esc(l.terms)}</a> · <a href="${p(c, "/delete-account")}">${esc(l.del)}</a> · <a href="mailto:support@osratech.com">support@osratech.com</a></footer>`;
  const out = html.replace(/<header class="top">[\s\S]*?<\/header>/, top).replace(/<footer>[\s\S]*?<\/footer>/, foot);
  if (out === html && !html.includes(top)) throw new Error(`${file}: no top bar or footer to replace`);
  return out;
}

// The delete-account page in the look of the marketing pages. Its words are its own (reviewed, asked for by Google Play):
// they are read from the page, between the two marks, and written back unchanged.
function deleteAccount(file, html, c, alt) {
  const h1 = html.match(/<h1>([\s\S]*?)<\/h1>/)?.[1];
  const text = (html.match(/<!-- text -->\n([\s\S]*?)\n<!-- \/text -->/) ?? html.match(/<\/h1>\n([\s\S]*?)\n*<\/main>/))?.[1];
  const top = html.match(/^[\s\S]*?<\/head>\n/)?.[0];
  if (!h1 || !text || !top) throw new Error(`${file}: heading or text not found`);
  return `${top}<body class="mk home inner">
${topbar(c, "delete", alt)}<main id="content">
<section class="open sub plain">${RING}<div class="wrap"><div class="say"><h1>${h1}</h1></div></div></section>
<section class="band"><div class="wrap read"><article class="doc">
<!-- text -->
${text}
<!-- /text -->
</article></div></section>
</main>
${footer(c)}</body>
</html>
`;
}

const pages = {
  "index.html": home(en),
  "ar/index.html": home(ar),
  "pricing/index.html": pricing(en),
  "ar/pricing/index.html": pricing(ar),
  "download/index.html": download(en),
  "ar/download/index.html": download(ar),
  "install/index.html": install(en),
  "ar/install/index.html": install(ar),
  "guide/index.html": guide(en),
  "ar/guide/index.html": guide(ar),
  "help/index.html": help(en),
  "ar/help/index.html": help(ar),
  "how/index.html": how(en, { esc, p, open2, pic2, page }),
  "ar/how/index.html": how(ar, { esc, p, open2, pic2, page }),
  "features/index.html": features(en, { esc, p, open2, pic2, plate, arrived, page }),
  "ar/features/index.html": features(ar, { esc, p, open2, pic2, plate, arrived, page }),
};
for (const [f, c, alt] of [
  ["privacy/index.html", en],
  ["terms/index.html", en],
]) pages[f] = legal(f, readFileSync(join(SITE, f), "utf8"), c, alt);
for (const [f, c, alt] of [
  ["delete-account/index.html", en, "/ar/delete-account"],
  ["ar/delete-account/index.html", ar, "/delete-account"],
]) pages[f] = deleteAccount(f, readFileSync(join(SITE, f), "utf8"), c, alt);

let differ = 0;
for (const [rel, html] of Object.entries(pages)) {
  const file = join(SITE, rel);
  const now = existsSync(file) ? readFileSync(file, "utf8") : null;
  if (now === html) continue;
  if (CHECK) { differ++; console.error(`site/${rel} differs from what scripts/site/marketing/build.mjs writes`); continue; }
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, html);
  console.log(`wrote site/${rel}`);
}
if (CHECK) {
  if (differ) { console.error(`\n${differ} page(s) out of date: run node scripts/site/marketing/build.mjs`); process.exit(1); }
  console.log(`marketing pages: ${Object.keys(pages).length} page(s) match their sources`);
}
