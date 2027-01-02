// Renders the install drawings of osratech.com/android from scenes.html, in the site's own IBM Plex fonts.
// Usage: NODE_PATH=$(npm root -g) node render.mjs <repo root>   (needs Playwright's Chromium and ffmpeg)
// Writes site/android/img/<scene>-<lang>.webp, 560 x 432 px, transparent.
import { createRequire } from "node:module";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
const { chromium } = createRequire(import.meta.url)("playwright");

const here = dirname(fileURLToPath(import.meta.url));
const root = process.argv[2];
if (!root) throw new Error("usage: node render.mjs <repo root>");
const tmp = mkdtempSync(join(tmpdir(), "osra-art-"));
const browser = await chromium.launch();
let n = 0;
for (const lang of ["en", "ar"]) {
  const page = await browser.newPage({ viewport: { width: 280, height: 1400 }, deviceScaleFactor: 2 });
  await page.route("https://art.local/**", (r) => {
    const p = new URL(r.request().url()).pathname;
    return p.startsWith("/fonts/")
      ? r.fulfill({ body: readFileSync(join(root, "site/fonts", p.slice(7))), contentType: "font/woff2" })
      : r.fulfill({ body: readFileSync(join(here, "scenes.html")), contentType: "text/html" });
  });
  await page.goto(`https://art.local/scenes.html?lang=${lang}`);
  await page.waitForSelector("body[data-ready='1']");
  for (const id of ["s1", "s2", "s3", "s4", "s5"]) {
    const png = join(tmp, `${id}-${lang}.png`);
    await page.locator(`#${id}`).screenshot({ path: png, omitBackground: true });
    execFileSync("ffmpeg", ["-y", "-loglevel", "error", "-i", png, "-c:v", "libwebp", "-pix_fmt", "yuva420p", "-quality", "86", join(root, `site/android/img/${id}-${lang}.webp`)]);
    n++;
  }
}
await browser.close();
rmSync(tmp, { recursive: true, force: true });
console.log(`${n} drawings`);
