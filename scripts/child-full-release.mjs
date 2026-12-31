// The public release of OSRA Kids Full (ADR-0039, amendment S1; osra#586). Three places use this file, each for its
// own part, so that no single one of them can put an app on a family's phone:
//
//   GitHub, full-release.yml   builds and signs the app and writes an UNSIGNED latest.json   (`tested`, `describe`)
//   our own PC                 checks the file and signs latest.json with the offline key    (`sign`)
//   GitHub, site-pages.yml     puts it on osratech.com, only if everything matches           (`publish`)
//
// The update-file key (m1, or the backup m2) must never be on GitHub.
import { spawnSync } from "node:child_process";
import { createHash, createPrivateKey, createPublicKey, sign, verify } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

export const PACKAGE = "com.osratech.child.full";
export const BASE_URL = "https://osratech.com/android/";
/** The `full-release` certificate. Public: everybody can read it from the app. */
export const CERT_SHA256 = "a44c99de333814117d3e1cd2c91d18b38b16c9a60a75085863262b7491669acc";
/** The public halves of the two update-file keys, as the app holds them. */
export const PUBLIC_KEYS = {
  m1: "U2TDx8P/6DERhE2TZmo4JJSSYjicKf8OCrvoT+CUtIA=",
  m2: "llvGNCBalBksgbo2rMthEZoIuqnDU37967Pw2nMEwsA=",
};
/** The one file that says which release is public. Without it osratech.com/android/ stays empty. */
export const PUBLIC_FILE = ".github/child-full-public-release.json";
const SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const DAY = 24 * 60 * 60 * 1000;
const VALID_DAYS = 30; // the app refuses more
const MIN_DAYS_LEFT = 7; // a website publication must not put out a file that ends within days
const MAX_BYTES = 90 * 1024 * 1024; // GitHub refuses files over 100 MB
const FIELDS = ["schema", "packageName", "versionCode", "versionName", "url", "sha256", "size", "minSdk", "releasedAt",
  "expiresAt", "minSupportedVersionCode", "keyId"];

export const apkName = (versionCode) => `osra-kids-full-${versionCode}.apk`;
/** The download page's button. Always the newest build, so the page never changes with an update. */
export const NEWEST_APK = "osra-kids-full.apk";
/** The download page and its privacy notice, in both languages. They go out together, with a release, or not at all. */
export const HELD_PAGES = ["android", "ar/android", "privacy/kids-full", "ar/privacy/kids-full"];
const LINK = /\s(?:href|src)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/gi;
/** True when a page at `file` (its place in the site) links to a held page, however the link is written. */
export function linksToHeldPage(file, html) {
  const from = new URL(file.replace(/(^|\/)index\.html$/, "$1"), "https://osratech.com/");
  return [...html.matchAll(LINK)].some(([, double, single, bare]) => {
    const address = (double ?? single ?? bare).replaceAll("&amp;", "&");
    if (!URL.canParse(address, from)) return false;
    const target = new URL(address, from);
    if (!/^(www\.)?osratech\.com$/.test(target.hostname)) return false;
    return HELD_PAGES.some((page) => `${target.pathname.toLowerCase()}/`.startsWith(`/${page}/`));
  });
}
/** What stands in a notice that has no date yet. */
export const NO_DATE = ["[day of publication]", "[يوم النشر]"];
export const releaseTag = (versionCode) => `child-full-${versionCode}`;
const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");

function publicKey(keyId) {
  if (!Object.hasOwn(PUBLIC_KEYS, keyId)) throw new Error("the update file names an unknown key");
  return createPublicKey({ key: Buffer.concat([SPKI_PREFIX, Buffer.from(PUBLIC_KEYS[keyId], "base64")]), format: "der", type: "spki" });
}

/** Reads what aapt2 and apksigner say about the app. Throws unless it is a real family build. */
export function readApp(badging, signers) {
  const id = badging.match(/^package: name='([^']+)' versionCode='([1-9]\d*)' versionName='([^']+)'/m);
  if (!id || id[1] !== PACKAGE) throw new Error(`the app is not ${PACKAGE}`);
  const versionCode = Number(id[2]);
  if (!Number.isSafeInteger(versionCode)) throw new Error("the build number is not usable");
  if (/^application-debuggable/m.test(badging)) throw new Error("the app is a debug build");
  if (/^testOnly=/m.test(badging)) throw new Error("the app is marked as test only");
  const minSdk = Number(badging.match(/^(?:minSdkVersion|sdkVersion):'(\d+)'/m)?.[1]);
  if (!(minSdk > 0)) throw new Error("the oldest Android version is missing");
  for (const permission of ["REQUEST_INSTALL_PACKAGES", "INTERNET"]) {
    if (!badging.includes(`uses-permission: name='android.permission.${permission}'`)) throw new Error(`${permission} is missing`);
  }
  const found = [...signers.matchAll(/certificate SHA-256 digest: ([0-9a-f]{64})\s*$/gim)].map((match) => match[1].toLowerCase());
  if (found.length === 0 || found.some((digest) => digest !== CERT_SHA256)) {
    throw new Error("the app is not signed with the full-release key, and only with it");
  }
  return { versionCode, versionName: id[3], minSdk };
}

/** The unsigned update file. `keyId` and the two dates are filled in when it is signed. */
export function describe(apk, badging, signers) {
  const app = readApp(badging, signers);
  if (apk.length === 0 || apk.length > MAX_BYTES) throw new Error("the size of the app is not usable");
  return {
    schema: 1, packageName: PACKAGE, versionCode: app.versionCode, versionName: app.versionName,
    url: BASE_URL + apkName(app.versionCode), sha256: sha256(apk), size: apk.length, minSdk: app.minSdk,
    minSupportedVersionCode: 2,
  };
}

function matchApk(manifest, apk) {
  if (manifest.schema !== 1 || manifest.packageName !== PACKAGE) throw new Error("the update file is for another app");
  if (!Number.isSafeInteger(manifest.versionCode) || manifest.versionCode <= 0) throw new Error("the build number is not usable");
  if (manifest.url !== BASE_URL + apkName(manifest.versionCode)) throw new Error("the address in the update file is wrong");
  if (manifest.size !== apk.length || manifest.sha256 !== sha256(apk)) throw new Error("the app is not the one the update file names");
}

/** On our own PC only. `expectedSha256` is the hash that was reviewed, typed or pasted by whoever signs. */
export function signRelease(unsigned, apk, expectedSha256, pem, now) {
  matchApk(unsigned, apk);
  if (!/^[0-9a-f]{64}$/.test(expectedSha256 ?? "") || expectedSha256 !== unsigned.sha256) {
    throw new Error("the reviewed hash does not match the app");
  }
  const key = createPrivateKey(pem);
  const raw = createPublicKey(key).export({ format: "der", type: "spki" }).subarray(SPKI_PREFIX.length).toString("base64");
  const keyId = Object.keys(PUBLIC_KEYS).find((id) => PUBLIC_KEYS[id] === raw);
  if (!keyId) throw new Error("this is not one of the two update-file keys");
  const manifest = {
    ...unsigned, keyId,
    releasedAt: new Date(now).toISOString(), expiresAt: new Date(now + VALID_DAYS * DAY).toISOString(),
  };
  const json = Buffer.from(`${JSON.stringify(Object.fromEntries(FIELDS.map((name) => [name, manifest[name]])), null, 2)}\n`);
  return { json, signature: Buffer.from(`${sign(null, json, key).toString("base64")}\n`) };
}

/** Throws unless the signed release is whole, still valid, and exactly the one that was allowed out. */
export function verifyRelease({ json, signature, apk }, allowed, now) {
  const manifest = JSON.parse(json);
  if (!verify(null, json, publicKey(manifest.keyId), Buffer.from(signature.toString().trim(), "base64"))) {
    throw new Error("the signature of the update file is wrong");
  }
  matchApk(manifest, apk);
  if (manifest.versionCode !== allowed.versionCode || manifest.sha256 !== allowed.sha256) {
    throw new Error("this is not the release that was allowed out");
  }
  const released = Date.parse(manifest.releasedAt);
  const expires = Date.parse(manifest.expiresAt);
  if (!(released <= now) || !(expires - released <= VALID_DAYS * DAY)) throw new Error("the dates of the update file are wrong");
  if (!(expires - now >= MIN_DAYS_LEFT * DAY)) throw new Error("the update file has ended or ends within a week; sign it again");
  return manifest;
}

export function parseAllowed(text) {
  const { versionCode, sha256: hash, commit, signoff } = JSON.parse(text);
  if (!Number.isSafeInteger(versionCode) || versionCode <= 0) throw new Error("no build number is named");
  if (!/^[0-9a-f]{64}$/.test(hash ?? "") || !/^[0-9a-f]{40}$/.test(commit ?? "")) throw new Error("the hash or the commit is not whole");
  if (!/^https:\/\/github\.com\/handfulofluck-lab\/osra\/issues\/631#issuecomment-\d+$/.test(signoff ?? "")) {
    throw new Error("the security sign-off on osra#631 is not named");
  }
  return { versionCode, sha256: hash, commit, signoff };
}

export const HOLD_FILE = ".github/child-android-publish-hold";

/** The Android checks that must have passed on the exact commit a family build is made from. */
export const REQUIRED_CHECKS = ["child-android", "child-android-emulator"];
export function requireTests(checkRuns) {
  for (const name of REQUIRED_CHECKS) {
    const passed = checkRuns.some((run) => run.name === name && run.app?.slug === "github-actions" && run.conclusion === "success");
    if (!passed) throw new Error(`${name} did not pass on this commit`);
  }
}

function gh(args) {
  const result = spawnSync("gh", args, { encoding: "utf8", stdio: ["ignore", "pipe", "inherit"], maxBuffer: 32 * 1024 * 1024 });
  if (result.status !== 0) throw new Error("GitHub gave no answer");
  return result.stdout;
}

const htmlFiles = (siteDir) => fs.readdirSync(siteDir, { recursive: true })
  .map((file) => file.replaceAll("\\", "/")).filter((file) => file.endsWith(".html"));
function refusePages(siteDir, reason, found) {
  const file = htmlFiles(siteDir).find((name) => found(fs.readFileSync(path.join(siteDir, name), "utf8"), name));
  if (file) throw new Error(`${file} ${reason}`);
}

/** Puts the allowed release into `siteDir`/android, or leaves its pages out when none is allowed. */
export function publish(siteDir, { allowedText, held, download, now }) {
  const target = path.join(siteDir, "android");
  if (allowedText === null) {
    for (const page of HELD_PAGES) fs.rmSync(path.join(siteDir, page), { recursive: true, force: true });
    refusePages(siteDir, "links to a page that is held back", (html, file) => linksToHeldPage(file, html));
    refusePages(siteDir, "has no date yet", (html) => NO_DATE.some((words) => html.includes(words)));
    return null;
  }
  if (held) throw new Error(`publishing the child app is on hold, see ${HOLD_FILE}`);
  const allowed = parseAllowed(allowedText);
  for (const page of HELD_PAGES) {
    if (!fs.existsSync(path.join(siteDir, page, "index.html"))) throw new Error(`the page /${page}/ is missing`);
  }
  refusePages(siteDir, "has no date yet", (html) => NO_DATE.some((words) => html.includes(words)));
  const dir = download(releaseTag(allowed.versionCode));
  const name = apkName(allowed.versionCode);
  const [json, signature, apk] = ["latest.json", "latest.json.sig", name].map((file) => fs.readFileSync(path.join(dir, file)));
  const manifest = verifyRelease({ json, signature, apk }, allowed, now);
  // Written only now: a refused release leaves nothing behind that could be uploaded.
  fs.writeFileSync(path.join(target, "latest.json"), json);
  fs.writeFileSync(path.join(target, "latest.json.sig"), signature);
  fs.writeFileSync(path.join(target, name), apk);
  fs.writeFileSync(path.join(target, NEWEST_APK), apk);
  return manifest;
}

const COMMANDS = {
  tested() {
    const { GITHUB_REPOSITORY: repo, GITHUB_SHA: commit } = process.env;
    requireTests(REQUIRED_CHECKS.flatMap((name) =>
      JSON.parse(gh(["api", `repos/${repo}/commits/${commit}/check-runs?check_name=${name}&filter=latest`])).check_runs));
    return `the Android checks passed on ${commit}`;
  },
  describe([apkPath, badging, signers, out]) {
    const manifest = describe(fs.readFileSync(apkPath), fs.readFileSync(badging, "utf8"), fs.readFileSync(signers, "utf8"));
    fs.copyFileSync(apkPath, path.join(out, apkName(manifest.versionCode)));
    fs.writeFileSync(path.join(out, "unsigned.json"), `${JSON.stringify(manifest, null, 2)}\n`);
    return `build ${manifest.versionCode}, SHA-256 ${manifest.sha256}`;
  },
  sign([dir, keyPath, expectedSha256]) {
    if (process.env.GITHUB_ACTIONS) throw new Error("the update file is never signed on GitHub");
    const unsigned = JSON.parse(fs.readFileSync(path.join(dir, "unsigned.json"), "utf8"));
    const apk = fs.readFileSync(path.join(dir, apkName(unsigned.versionCode)));
    const { json, signature } = signRelease(unsigned, apk, expectedSha256, fs.readFileSync(keyPath), Date.now());
    verifyRelease({ json, signature, apk }, unsigned, Date.now());
    fs.writeFileSync(path.join(dir, "latest.json"), json);
    fs.writeFileSync(path.join(dir, "latest.json.sig"), signature);
    return `build ${unsigned.versionCode} is signed`;
  },
  publish([siteDir, downloadDir]) {
    const manifest = publish(siteDir, {
      allowedText: fs.existsSync(PUBLIC_FILE) ? fs.readFileSync(PUBLIC_FILE, "utf8") : null,
      held: fs.existsSync(HOLD_FILE),
      now: Date.now(),
      download(tag) {
        fs.mkdirSync(downloadDir, { recursive: true });
        gh(["release", "download", tag, "--repo", process.env.GITHUB_REPOSITORY, "--dir", downloadDir]);
        return downloadDir;
      },
    });
    return manifest ? `build ${manifest.versionCode} goes to ${BASE_URL}` : "no public release is named, so its pages stay out";
  },
};

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const [command, ...args] = process.argv.slice(2);
    if (!Object.hasOwn(COMMANDS, command ?? "")) throw new Error(`expected one of ${Object.keys(COMMANDS).join(", ")}`);
    console.log(`OSRA Kids Full: ${COMMANDS[command](args)}`);
  } catch (error) {
    // Reading a broken key can put parts of it into the message, so only our own words are printed.
    const own = error instanceof Error && error.constructor === Error && !("code" in error);
    console.log(`::error::OSRA Kids Full release refused: ${own ? error.message : "a file is missing or unreadable"}`);
    process.exitCode = 1;
  }
}
