#!/usr/bin/env node
/**
 * Builds osratech.com's marketing pages (roadmap 3.21) from one template and two sets of words:
 *
 *   site/index.html            site/ar/index.html            home
 *   site/download/index.html   site/ar/download/index.html   downloads
 *   site/install/index.html    site/ar/install/index.html    where the Parent app's "Send install link" leads
 *   site/guide/index.html      site/ar/guide/index.html      the public guide
 *   site/android/index.html    site/ar/android/index.html    OSRA Kids Full for Android (held back, see appPage)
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

function topbar(c, current, alt) {
  const link = (href, label, key) => `<a class="wide" href="${href}"${current === key ? ' aria-current="page"' : ""}>${esc(label)}</a>`;
  return `<a class="skip" href="#content">${esc(c.nav.skip)}</a>
<header class="top">
<a class="brand" href="${c.root}" aria-label="OSRA"><img src="/icon.svg" alt="" width="32" height="32">OSRA <span lang="ar" dir="rtl">أسرة</span></a>
<nav aria-label="${esc(c.nav.site)}">${link(`${c.root}#features`, c.nav.features)}${link(p(c, "/guide/"), c.nav.guide, "guide")}${link(p(c, "/download/"), c.nav.download, "download")}${showOther(c) ? `<a href="${alt}" hreflang="${c.other.lang}" lang="${c.other.lang}">${esc(c.other.label)}</a>` : ""}<a class="cta" href="${c.beta}">${esc(c.nav.join)}</a></nav>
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
<div><h4>${esc(f.product)}</h4><ul>${li(`${c.root}#features`, f.links.features)}${li(`${c.root}#how`, f.links.how)}${li(p(c, "/download/"), f.links.download)}${li(p(c, "/guide/"), f.links.guide)}</ul></div>
<div><h4>${esc(f.support)}</h4><ul>${li("mailto:support@osratech.com", f.links.email)}${li(p(c, "/delete-account"), f.links.del)}</ul></div>
<div><h4>${esc(f.legal)}</h4><ul>${li("/privacy", f.links.privacy, enOnly)}${li("/terms", f.links.terms, enOnly)}</ul></div>
</div>
<div class="legal"><span dir="ltr">${esc(f.copy)} · osratech.com</span><span>${esc(f.notAffiliated)}</span></div>
</footer>
`;
}

function page(c, { key, path, alt, title, description, body }) {
  return `${head(c, { title, description, path, alt })}<body class="mk${key === "home" ? " home" : key in APP ? " app" : ""}">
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

// The example day as the apps draw one: a 24-hour strip, each part as wide as it is long.
const DAY = [["sleep", 7], ["free", 1], ["school", 7], ["free", 2], ["home", 2], ["free", 2], ["sleep", 3]];

function home(c) {
  const h = c.hero;
  const head2 = (x) => `<div class="section-head"><h2>${esc(x.h2)}</h2><p>${esc(x.lede)}</p></div>`;
  const body = `<section class="open">${RING}<div class="wrap">
<div class="say">
<h1>${esc(h.h1)}</h1>
<p class="lede">${esc(h.lede)}</p>
<div class="actions"><a class="button" href="${c.beta}">${esc(h.primary)}</a><a class="button ghost" href="#day">${esc(h.secondary)}</a></div>
<p class="fine">${esc(h.fine)}</p>
</div>
<div class="pair">
<figure class="a">${shot(c, "parent-home", h.parentAlt, { eager: true })}</figure>
<figure class="b">${shot(c, "kids-home", h.kidsAlt, { ...KIDS, eager: true })}</figure>
</div>
</div></section>

<section class="band" id="worries"><div class="wrap worries">
${head2(c.worries)}
<dl>
${c.worries.rows.map((r) => `<div><dt>${esc(r.q)}</dt><dd>${icons[r.icon]}<span>${esc(r.a)}</span></dd></div>`).join("\n")}
</dl>
</div></section>

<section class="band alt" id="day"><div class="wrap">
${head2(c.day)}
<div class="strip" aria-hidden="true">
<div class="parts">${DAY.map(([k, n]) => `<span class="${k}" style="flex-grow: ${n}"><b>${n > 1 ? esc(c.day.bands[k]) : ""}</b></span>`).join("")}</div>
<div class="hours">${DAY.map(([, n], i) => `<span style="flex-grow: ${n}">${c.day.hours[i]}</span>`).join("")}</div>
<ul class="legend">${["sleep", "school", "free", "home"].map((k) => `<li><i class="${k}"></i>${esc(c.day.bands[k])}</li>`).join("")}</ul>
</div>
<ol class="moments">
${c.day.moments.map((m) => `<li class="${m.who}"><time>${m.time}</time><h3>${esc(m.title)}</h3><p>${esc(m.text)}</p></li>`).join("\n")}
</ol>
<p class="fine">${esc(c.day.note)}</p>
</div></section>

<section class="band room" id="room"><div class="wrap">
<div class="pic">${shot(c, "kids-home", c.room.alt, KIDS)}</div>
<div>${head2(c.room)}
<ul>
${c.room.items.map((x) => `<li><h3>${esc(x.title)}</h3><p>${esc(x.text)}</p></li>`).join("\n")}
</ul></div>
</div></section>

<section class="band deep" id="alerts"><div class="wrap">
<div class="top2"><div>${head2(c.alert)}</div>
<div class="talk"><div class="note"><span class="ic">${icons.bell}</span><p><small>${esc(c.alert.cardLabel)}</small><b>${esc(c.alert.cardTitle)}</b><span>${esc(c.alert.cardMeta)}</span></p></div>
<div class="coach"><small>${esc(c.alert.coachTitle)}</small><blockquote>${esc(c.alert.coach)}</blockquote><span>${esc(c.alert.coachNote)}</span></div></div></div>
<ul class="facts">
${c.alert.facts.map((x) => `<li><h3>${esc(x.title)}</h3><p>${esc(x.text)}</p></li>`).join("\n")}
</ul>
</div></section>

<section class="band" id="features"><div class="wrap">
${head2(c.control)}
<div class="bento">
${["rules", "web"].map((k) => `<article class="big ${k}"><div><h3>${esc(c.control[k].title)}</h3><p>${esc(c.control[k].text)}</p></div>${shot(c, `parent-${k}`, c.control[k].alt)}</article>`).join("\n")}
${c.control.small.map((x) => `<article class="small">${icons[x.icon]}<h3>${esc(x.title)}</h3><p>${esc(x.text)}</p></article>`).join("\n")}
</div>
</div></section>

<section class="band alt" id="trust"><div class="wrap trust">
<div>${head2(c.trust)}<p><a href="/privacy"${c.lang === "ar" ? ' hreflang="en"' : ""}>${esc(c.trust.link)}</a></p></div>
<ul>
${c.trust.items.map((x) => `<li>${icons[x.icon]}<div><h3>${esc(x.title)}</h3><p>${esc(x.text)}</p></div></li>`).join("\n")}
</ul>
</div></section>

<section class="band" id="how"><div class="wrap">
${head2(c.how)}
<ol class="steps">
${c.how.steps.map((s) => `<li><h3>${esc(s.title)}</h3><p>${esc(s.text)}</p></li>`).join("\n")}
</ol>
<p class="more"><a href="${p(c, "/guide/")}">${esc(c.how.link)}</a></p>
</div></section>

<section class="band alt" id="platforms"><div class="wrap">
${head2(c.platforms)}
<div class="grid">
${c.platforms.items.map((x) => `<article class="card plat"><div class="head"><span class="tile">${icons[x.icon]}</span><h3>${esc(x.title)}</h3></div><span class="status${x.cls ? ` ${x.cls}` : ""}">${esc(x.status)}</span><ul>${x.lines.map((l) => `<li>${esc(l)}</li>`).join("")}</ul></article>`).join("\n")}
</div>
<p class="more"><a href="${p(c, "/download/")}">${esc(c.platforms.link)}</a></p>
</div></section>

<section class="band" id="faq"><div class="wrap ask2">
<h2>${esc(c.faq.h2)}</h2>
<div class="faq">
${c.faq.items.map((x) => `<details><summary>${esc(x.q)}</summary><p>${esc(x.a)}</p></details>`).join("\n")}
</div>
</div></section>

<section class="open end">${RING}<div class="wrap">
<h2>${esc(c.closing.h2)}</h2>
<p class="lede">${esc(c.closing.lede)}</p>
<div class="actions"><a class="button" href="${c.beta}">${esc(c.closing.primary)}</a><a class="button ghost" href="${p(c, "/guide/")}">${esc(c.closing.secondary)}</a></div>
</div></section>
`;
  return page(c, { key: "home", path: c.root, alt: c.other.href, title: c.title, description: c.description, body });
}

function download(c) {
  const d = c.download;
  const store = (label, top) => `<span class="store" aria-disabled="true"><span><small>${esc(top)}</small>${esc(label)}</span></span>`;
  const app = (a, ic) => `<article class="card plat"><div class="head"><span class="tile">${icons[ic]}</span><div><h3>${esc(a.title)}</h3><p class="req">${esc(a.sub)}</p></div></div>
<p>${esc(a.text)}</p>
<span class="status">${esc(d.soon)}</span>
<div class="actions">${store(d.play, d.getOn)}${store(d.appstore, d.downloadOn)}</div></article>`;
  const comp = (a, ic, cls) => `<article class="card plat"><div class="head"><span class="tile">${icons[ic]}</span><h3>${esc(a.title)}</h3></div><span class="status${cls}">${esc(a.status)}</span><p>${esc(a.text)}</p></article>`;
  const body = `<section class="hero"><div class="wrap" style="grid-template-columns: 1fr">
<div>
<p class="kicker"><span class="dot"></span>${esc(d.kicker)}</p>
<h1>${esc(d.h1)}</h1>
<p class="lede">${esc(d.lede)}</p>
</div>
</div></section>

<section class="band alt"><div class="wrap">
<div class="dl">
${app(d.parent, "family")}
${app(d.kids, "phone")}
</div>
</div></section>

<section class="band"><div class="wrap">
<div class="section-head"><h2>${esc(d.computers.h2)}</h2><p>${esc(d.computers.lede)}</p></div>
<div class="dl">
${comp(d.windows, "windows", "")}
${comp(d.mac, "laptop", " later")}
</div>
</div></section>

<section class="band alt"><div class="wrap grid two">
<article class="card"><span class="tile">${icons.mail}</span><h3>${esc(d.beta.h2)}</h3><p>${esc(d.beta.lede)}</p><p style="margin-top: 16px"><a class="button" href="${c.beta}">${esc(d.beta.button)}</a></p></article>
<article class="card"><span class="tile">${icons.shield}</span><h3>${esc(d.safe.h2)}</h3><p>${esc(d.safe.text)}</p></article>
</div></section>
`;
  return page(c, { key: "download", path: p(c, "/download/"), alt: c.lang === "ar" ? "/download/" : "/ar/download/", title: d.title, description: d.description, body });
}

// The address the Parent app shares ("Send install link", pair_p05_screen.dart). It is opened on the child's phone,
// so it names OSRA Kids only. The store badges become links when each store has the app.
function install(c) {
  const i = c.install;
  const d = c.download;
  const store = (label, top) => `<span class="store" aria-disabled="true"><span><small>${esc(top)}</small>${esc(label)}</span></span>`;
  const body = `<section class="hero"><div class="wrap" style="grid-template-columns: 1fr">
<div>
<h1>${esc(i.h1)}</h1>
<p class="lede">${esc(i.lede)}</p>
</div>
</div></section>

<section class="band alt"><div class="wrap">
<ol class="steps">
${i.steps.map((s) => `<li><h2 style="font-size: 18px; line-height: 24px; margin: 0 0 6px">${esc(s.title)}</h2><p>${esc(s.text)}</p></li>`).join("\n")}
</ol>
</div></section>

<section class="band"><div class="wrap">
<article class="card plat"><div class="head"><span class="tile">${icons.phone}</span><div><h2 style="font-size: 22px; line-height: 28px; margin: 0">${esc(d.kids.title)}</h2><p class="req">${esc(d.kids.sub)}</p></div></div>
<p>${esc(d.kids.text)}</p>
<span class="status">${esc(d.soon)}</span>
<div class="actions">${store(d.play, d.getOn)}${store(d.appstore, d.downloadOn)}</div></article>
<p class="fine"><a href="${p(c, "/guide/")}">${esc(i.link)}</a></p>
</div></section>
`;
  return page(c, { key: "install", path: p(c, "/install/"), alt: c.lang === "ar" ? "/install/" : "/ar/install/", title: i.title, description: i.description, body });
}

// The page of an app a family downloads from this site itself. No other page links to it, and site-pages.yml leaves
// it out of what is published until that app's first release has its security sign-off. The button leads to a fixed
// address; the release puts the newest signed file there.
// `privacy` is the address of the app's signed privacy notice, with its link text as `privacy` in both copy files.
// Without it the page keeps a marked empty place and must not go online.
const APP = {
  android: { file: "/android/osra-kids-full.apk", on: "phone", privacy: "/privacy/kids-full/", icon: "/android/img/icon.svg", pics: ["s1", "s2", "s3", "s4", "s5"] },
};
function appPage(c, key) {
  const a = c.apps[key], x = c.apps, f = APP[key];
  const card = (k) => `<article class="card"${k.id ? ` id="${k.id}"` : ""}><span class="tile">${icons[k.icon]}</span><h3>${esc(k.title)}</h3><p>${esc(k.text)}</p></article>`;
  const h2 = (t, l) => `<div class="section-head"><h2>${esc(t)}</h2>${l ? `<p>${esc(l)}</p>` : ""}</div>`;
  const body = `<section class="hero"><div class="wrap">
<div>
<div class="get"><img src="${f.icon}" alt="" width="72" height="72"><h1>${esc(a.h1)}</h1></div>
<p class="lede">${esc(a.lede)}</p>
<div class="here ${f.on}"><p>${esc(a.here)}</p><a class="button" href="${f.file}" download>${esc(a.button)}</a></div>
<div class="there ${f.on}">${f.on === "phone" ? `<img src="/${key}/img/qr-${c.lang}.svg" alt="${esc(a.there.alt)}" width="148" height="148">` : ""}<div><p class="big">${esc(a.there.title)}</p><p>${a.there.text}</p>${a.there.link ? `<p><a href="${f.file}" download>${esc(a.there.link)}</a></p>` : ""}</div></div>
<p class="fine">${esc(a.needs)}</p>
${f.privacy ? `<p class="fine"><a href="${p(c, f.privacy)}">${esc(a.privacy)}</a></p>` : "<!-- PLACE FOR THE PRIVACY NOTICE of this app: must be linked here before the page goes online (WEBSITE.md 7.1) -->"}
</div>
<div class="card appside"><h2 style="font-size: 1.375rem; line-height: 1.875rem">${esc(a.adds.title)}</h2><ul class="ticks">${a.adds.items.map((t) => `<li>${icons.check}<span>${esc(t)}</span></li>`).join("")}</ul></div>
</div></section>

<section class="band alt"><div class="wrap">
${h2(a.install.h2, a.install.lede)}
<p class="before">${esc(a.install.before)}</p>
<ol class="steps pics">
${a.install.steps.map((s, i) => `<li><h3>${esc(s.title)}</h3><p>${esc(s.text)}</p>${s.link ? `<p><a href="#${s.link.to}">${esc(s.link.text)}</a></p>` : ""}<img src="/${key}/img/${f.pics[i]}-${c.lang}.webp" alt="" width="280" height="216" loading="lazy"></li>`).join("\n")}
</ol>
<p class="after">${esc(a.install.after)}</p>
</div></section>

<section class="band"><div class="wrap">
${h2(a.warn.h2, a.warn.lede)}
<div class="grid three">
${a.warn.items.map(card).join("\n")}
</div>
</div></section>

<section class="band alt"><div class="wrap">
${h2(a.pair.h2, a.pair.lede)}
<ol class="steps">
${a.pair.steps.map((s) => `<li><h3>${esc(s.title)}</h3><p>${esc(s.text)}</p></li>`).join("\n")}
</ol>
<p class="more"><a href="${p(c, "/guide/")}">${esc(x.guide)}</a></p>
</div></section>

<section class="band"><div class="wrap">
${h2(a.versus.h2, a.versus.lede)}
<div class="versus stack"><table role="table">
<tr role="row"><th scope="col" role="columnheader"></th>${a.versus.cols.map((t) => `<th scope="col" role="columnheader">${esc(t)}</th>`).join("")}</tr>
${a.versus.rows.map((r) => `<tr role="row"><th scope="row" role="rowheader">${esc(r[0])}</th><td role="cell" data-label="${esc(a.versus.cols[0])}">${esc(r[1])}</td><td role="cell" data-label="${esc(a.versus.cols[1])}">${esc(r[2])}</td></tr>`).join("\n")}
</table></div>
<p class="fine">${esc(a.versus.note)}</p>
</div></section>

<section class="band alt"><div class="wrap grid three">
${a.trust.map(card).join("\n")}
</div></section>
`;
  return page(c, { key, path: p(c, `/${key}/`), alt: c.lang === "ar" ? `/${key}/` : `/ar/${key}/`, title: a.title, description: a.description, body });
}

function guide(c, html) {
  const g = c.guide;
  const content = html.replace(/<!--[\s\S]*?-->\s*/, "");
  const toc = [...content.matchAll(/<h2 id="([^"]+)">([^<]+)<\/h2>/g)].map((m) => `<li><a href="#${m[1]}">${m[2]}</a></li>`).join("");
  const body = `<section class="hero"><div class="wrap" style="grid-template-columns: 1fr">
<div>
<p class="kicker">${icons.book.replace('class="icon"', 'class="icon" style="width:16px;height:16px"')}${esc(g.kicker)}</p>
<h1>${esc(g.h1)}</h1>
<p class="lede">${esc(g.lede)}</p>
</div>
</div></section>
<section class="band" style="padding-top: 0"><div class="wrap guide">
<nav class="toc" aria-label="${esc(g.contents)}"><ol>${toc}</ol></nav>
<article class="doc">
${content.trim()}
</article>
</div></section>
`;
  return page(c, { key: "guide", path: p(c, "/guide/"), alt: c.lang === "ar" ? "/guide/" : "/ar/guide/", title: g.title, description: g.description, body });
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

const pages = {
  "index.html": home(en),
  "ar/index.html": home(ar),
  "download/index.html": download(en),
  "ar/download/index.html": download(ar),
  "install/index.html": install(en),
  "ar/install/index.html": install(ar),
  "android/index.html": appPage(en, "android"),
  "ar/android/index.html": appPage(ar, "android"),
  "guide/index.html": guide(en, readFileSync(join(HERE, "guide.en.html"), "utf8")),
  "ar/guide/index.html": guide(ar, readFileSync(join(HERE, "guide.ar.html"), "utf8")),
};
for (const [f, c, alt] of [
  ["privacy/index.html", en],
  ["privacy/kids-full/index.html", en, "/ar/privacy/kids-full/"],
  ["ar/privacy/kids-full/index.html", ar, "/privacy/kids-full/"],
  ["terms/index.html", en],
  ["delete-account/index.html", en, "/ar/delete-account"],
  ["ar/delete-account/index.html", ar, "/delete-account"],
]) pages[f] = legal(f, readFileSync(join(SITE, f), "utf8"), c, alt);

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
