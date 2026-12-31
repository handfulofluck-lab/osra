// ADR-0039 PR E: renders the install drawings for osratech.com/android from scenes.html, in the site's own IBM Plex
// fonts (site/fonts). Usage: node render.mjs <repo root>
// Writes site/android/img/<scene>-<lang>.webp (needs ffmpeg).
import { createRequire } from "node:module";
const { chromium } = createRequire(import.meta.url)("playwright"); // global install in CI images; NODE_PATH=$(npm root -g)
import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, readdirSync, rmSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const root = process.argv[2];
if (!root) throw new Error("usage: node render.mjs <repo root>");
const fontDir = join(root, "site/fonts");
const imgDir = join(root, "site/android/img");
const tmp = join(here, ".tmp");
for (const d of [imgDir, tmp]) mkdirSync(d, { recursive: true });

const STILLS = ["s1", "s2", "s3", "s4", "s5"];

async function route(page) {
  await page.route("https://art.local/**", (r) => {
    const p = new URL(r.request().url()).pathname;
    if (p.startsWith("/fonts/")) return r.fulfill({ body: readFileSync(join(fontDir, p.slice(7))), contentType: "font/woff2" });
    return r.fulfill({ body: readFileSync(join(here, "scenes.html")), contentType: "text/html" });
  });
}

const browser = await chromium.launch();
for (const lang of ["en", "ar"]) {
  // Stills: the phone(s) only; the page's own step text is the caption.
  const ctx = await browser.newContext({ viewport: { width: 1280, height: 860 }, deviceScaleFactor: 1.5 });
  const page = await ctx.newPage();
  await route(page);
  for (const id of STILLS) {
    await page.goto(`https://art.local/scenes.html?lang=${lang}&still=1&scene=${id}`);
    await page.waitForSelector("body[data-ready='1']");
    await page.waitForTimeout(150);
    const b = await page.locator(`#${id} .holder`).boundingBox();
    const png = join(tmp, `${id}-${lang}.png`);
    await page.screenshot({ path: png, clip: { x: b.x - 30, y: b.y - 56, width: b.width + 60, height: b.height + 86 } });
    execFileSync("ffmpeg", ["-y", "-loglevel", "error", "-i", png, "-vf", "scale=iw/1.5*1.0:-1", "-quality", "82", join(imgDir, `${id}-${lang}.webp`)]);
  }
  await ctx.close();

}
await browser.close();
rmSync(tmp, { recursive: true, force: true });
console.log(readdirSync(imgDir).filter((f) => f.endsWith(".webp")).length, "stills");
