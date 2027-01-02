// The public release of OSRA Kids Full (#586). Run with `node --test`. Keys and apps in here are made up.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash, createPrivateKey, generateKeyPairSync, sign } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import {
  BASE_URL, CERT_SHA256, HELD_PAGES, NEWEST_APK, NO_DATE, PUBLIC_FILE, PUBLIC_KEYS, apkName, describe, parseAllowed, publish,
  linksToHeldPage, readApp, releaseTag, requireTests, signRelease, verifyRelease,
} from "./child-full-release.mjs";

const NOW = Date.parse("2027-01-10T08:00:00Z");
const DAY = 24 * 60 * 60 * 1000;
const APK = Buffer.from("a made-up app");
const HASH = createHash("sha256").update(APK).digest("hex");
const BADGING = `package: name='com.osratech.child.full' versionCode='100007' versionName='0.5.0-full' platformBuildVersionName='15'
minSdkVersion:'26'
targetSdkVersion:'35'
uses-permission: name='android.permission.INTERNET'
uses-permission: name='android.permission.REQUEST_INSTALL_PACKAGES'
`;
const SIGNERS = `Signer #1 certificate DN: CN=made up\nSigner #1 certificate SHA-256 digest: ${CERT_SHA256}\nSigner #1 certificate SHA-1 digest: ${"1".repeat(40)}\n`;
const UNSIGNED = describe(APK, BADGING, SIGNERS);
const ALLOWED = {
  versionCode: 100007, sha256: HASH, commit: "a".repeat(40),
  signoff: "https://github.com/handfulofluck-lab/osra/issues/631#issuecomment-1",
};
const read = (file) => fs.readFileSync(file, "utf8").replace(/\r\n/g, "\n");
const BUILD = read(".github/workflows/full-release.yml");
const SITE = read(".github/workflows/site-pages.yml");
const code = (text) => text.replace(/^\s*#.*$/gm, "").replace(/ #.*$/gm, "");

function madeUpKey() {
  const { publicKey, privateKey } = generateKeyPairSync("ed25519");
  return {
    pem: privateKey.export({ format: "pem", type: "pkcs8" }),
    raw: publicKey.export({ format: "der", type: "spki" }).subarray(12).toString("base64"),
  };
}

/** Runs `work` as if the made-up key were m1. The real private keys are never near a test. */
function withKey(work) {
  const key = madeUpKey();
  const real = PUBLIC_KEYS.m1;
  PUBLIC_KEYS.m1 = key.raw;
  try { return work(key.pem); } finally { PUBLIC_KEYS.m1 = real; }
}

/** A manifest signed as it stands, for faults that `signRelease` itself would refuse to make. */
function forge(pem, change) {
  const { json } = signRelease(UNSIGNED, APK, HASH, pem, NOW);
  const bytes = Buffer.from(JSON.stringify({ ...JSON.parse(json), ...change }));
  return { json: bytes, signature: Buffer.from(sign(null, bytes, createPrivateKey(pem)).toString("base64")), apk: APK };
}

test("the pinned public values are whole, and the build uses the same ones", () => {
  assert.match(CERT_SHA256, /^[0-9a-f]{64}$/);
  for (const [id, key] of Object.entries(PUBLIC_KEYS)) {
    const hex = Buffer.from(key, "base64").toString("hex");
    assert.equal(hex.length, 64);
    assert.ok(BUILD.includes(`OSRA_FULL_UPDATE_${id.toUpperCase()}: ${hex}\n`), `${id} differs in full-release.yml`);
  }
  assert.notEqual(PUBLIC_KEYS.m1, PUBLIC_KEYS.m2);
});

test("a family build is described without a key or dates", () => {
  assert.deepEqual(UNSIGNED, {
    schema: 1, packageName: "com.osratech.child.full", versionCode: 100007, versionName: "0.5.0-full",
    url: "https://osratech.com/android/osra-kids-full-100007.apk", sha256: HASH, size: APK.length, minSdk: 26,
    minSupportedVersionCode: 2,
  });
});

test("an app that is not a family build is refused", () => {
  const rows = [
    ["the store app", BADGING.replace("child.full", "child"), SIGNERS, /is not com/],
    ["a debug build", `${BADGING}application-debuggable\n`, SIGNERS, /debug build/],
    ["a test-only build", `${BADGING}testOnly='-1'\n`, SIGNERS, /test only/],
    ["no install permission", BADGING.replace(/.*REQUEST_INSTALL.*\n/, ""), SIGNERS, /REQUEST_INSTALL_PACKAGES is missing/],
    ["another signer", BADGING, SIGNERS.replace(CERT_SHA256, "b".repeat(64)), /not signed with/],
    ["a second signer", BADGING, `${SIGNERS}Signer #2 certificate SHA-256 digest: ${"b".repeat(64)}\n`, /not signed with/],
    ["no signer", BADGING, "", /not signed with/],
  ];
  for (const [name, badging, signers, reason] of rows) assert.throws(() => readApp(badging, signers), reason, name);
  // apksigner 37 writes its heading differently from 35 (#1497).
  assert.equal(readApp(BADGING, `V2 Signer: certificate SHA-256 digest: ${CERT_SHA256}\n`).versionCode, 100007);
});

test("the signed file has what the app asks for, and is valid for 30 days", () => withKey((pem) => {
  const { json, signature } = signRelease(UNSIGNED, APK, HASH, pem, NOW);
  const manifest = verifyRelease({ json, signature, apk: APK }, ALLOWED, NOW);
  assert.equal(manifest.keyId, "m1");
  assert.equal(Date.parse(manifest.expiresAt) - Date.parse(manifest.releasedAt), 30 * DAY);
  assert.equal(Buffer.from(signature.toString().trim(), "base64").length, 64);
  // The fields FullUpdateManifest reads. One that is missing makes every phone refuse the file.
  const policy = read("apps/child-android/app/src/full/java/com/familyshield/agent/update/FullUpdatePolicy.kt");
  const fields = [...policy.split("class FullUpdateManifest(")[1].split("\n)")[0].matchAll(/val (\w+):/g)].map((m) => m[1]);
  assert.ok(fields.length >= 10);
  for (const field of fields) assert.ok(manifest[field] !== undefined, `${field} is missing`);
}));

test("signing refuses another key, another hash and another app", () => withKey((pem) => {
  assert.throws(() => signRelease(UNSIGNED, APK, HASH, madeUpKey().pem, NOW), /not one of the two/);
  assert.throws(() => signRelease(UNSIGNED, APK, "b".repeat(64), pem, NOW), /reviewed hash/);
  assert.throws(() => signRelease(UNSIGNED, APK, undefined, pem, NOW), /reviewed hash/);
  assert.throws(() => signRelease(UNSIGNED, Buffer.from("another app!!"), HASH, pem, NOW), /not the one/);
  assert.throws(() => signRelease({ ...UNSIGNED, url: "https://example.com/a.apk" }, APK, HASH, pem, NOW), /address/);
}));

test("nothing but the allowed, valid release goes out", () => withKey((pem) => {
  const good = forge(pem, {});
  assert.ok(verifyRelease(good, ALLOWED, NOW));
  const rows = [
    ["a changed update file", { ...good, json: Buffer.from(good.json.toString().replace("0.5.0", "0.5.1")) }, ALLOWED, NOW, /signature/],
    ["a key we don't know", forge(pem, { keyId: "s1" }), ALLOWED, NOW, /unknown key/],
    ["the other key's name", forge(pem, { keyId: "m2" }), ALLOWED, NOW, /signature/],
    ["another app", forge(pem, { packageName: "com.osratech.child" }), ALLOWED, NOW, /another app/],
    ["another address", forge(pem, { url: `${BASE_URL}../a.apk` }), ALLOWED, NOW, /address/],
    ["a swapped app", { ...good, apk: Buffer.from("a made-up apq") }, ALLOWED, NOW, /not the one/],
    ["another build number", good, { ...ALLOWED, versionCode: 100008 }, NOW, /allowed out/],
    ["another hash", good, { ...ALLOWED, sha256: "b".repeat(64) }, NOW, /allowed out/],
    ["signed in the future", good, ALLOWED, NOW - 1, /dates/],
    ["valid for too long", forge(pem, { expiresAt: new Date(NOW + 31 * DAY).toISOString() }), ALLOWED, NOW, /dates/],
    ["no end", forge(pem, { expiresAt: undefined }), ALLOWED, NOW, /dates/],
    ["ends within a week", good, ALLOWED, NOW + 23 * DAY + 1, /sign it again/],
  ];
  for (const [name, release, allowed, now, reason] of rows) {
    assert.throws(() => verifyRelease(release, allowed, now), reason, name);
  }
  assert.ok(verifyRelease(good, ALLOWED, NOW + 23 * DAY));
}));

test("the public release names a whole build and Ahmed's sign-off", () => {
  assert.deepEqual(parseAllowed(JSON.stringify(ALLOWED)), ALLOWED);
  for (const change of [{ versionCode: "100007" }, { sha256: HASH.slice(1) }, { commit: "abc" }, { signoff: undefined },
    { signoff: "https://github.com/handfulofluck-lab/osra/issues/586#issuecomment-1" }]) {
    assert.throws(() => parseAllowed(JSON.stringify({ ...ALLOWED, ...change })), Error, JSON.stringify(change));
  }
  if (fs.existsSync(PUBLIC_FILE)) parseAllowed(read(PUBLIC_FILE));
});

test("the website gets the download folder only with a whole release", () => withKey((pem) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "full-release-"));
  try {
    const site = (change = {}) => {
      const dir = fs.mkdtempSync(path.join(root, "site-"));
      const pages = { ".": "home", "ar": "home", privacy: "policy", ...Object.fromEntries(HELD_PAGES.map((page) => [page, "page"])), ...change };
      for (const [page, html] of Object.entries(pages)) {
        fs.mkdirSync(path.join(dir, page), { recursive: true });
        if (html !== null) fs.writeFileSync(path.join(dir, page, "index.html"), html);
      }
      return dir;
    };
    const { json, signature } = signRelease(UNSIGNED, APK, HASH, pem, NOW);
    const download = (files) => (tag) => {
      assert.equal(tag, releaseTag(100007));
      const dir = fs.mkdtempSync(path.join(root, "draft-"));
      for (const [name, bytes] of Object.entries(files)) fs.writeFileSync(path.join(dir, name), bytes);
      return dir;
    };
    const files = { "latest.json": json, "latest.json.sig": signature, [apkName(100007)]: APK };
    const base = { allowedText: JSON.stringify(ALLOWED), held: false, download: download(files), now: NOW };

    const nothing = { ...base, allowedText: null, download: () => assert.fail("asked GitHub") };
    const left = (dir) => HELD_PAGES.filter((page) => fs.existsSync(path.join(dir, page)));
    // The held pages may link to each other and may still wait for their date: they don't go out.
    const none = site({ android: '<a href="/privacy/kids-full/">', "privacy/kids-full": NO_DATE[0], "ar/privacy/kids-full": NO_DATE[1] });
    assert.equal(publish(none, nothing), null);
    assert.deepEqual(left(none), []);
    for (const page of [".", "ar", "privacy"]) assert.ok(fs.existsSync(path.join(none, page, "index.html")), page);
    const real = path.join(root, "real");
    fs.cpSync("site", real, { recursive: true });
    publish(real, nothing);
    assert.deepEqual(left(real), []);

    for (const link of ['href="/android/"', "href='/android'", 'src="/android/img/icon.svg"', 'href="/ar/android/#samsung"', 'href="/privacy/kids-full"',
      'href="/ar/privacy/kids-full/"', 'href="https://osratech.com/android/"']) {
      assert.throws(() => publish(site({ privacy: `<a ${link}>` }), nothing), /^Error: privacy\/index\.html links to a page that is held back$/, link);
    }
    publish(site({ privacy: '<a href="/android-help/"><a href="/privacy/">' }), nothing);
    for (const [page, link] of [[".", "android/"], ["ar", "android/"], ["privacy", "kids-full/"], ["delete-account", "../android/"]]) {
      assert.throws(() => publish(site({ [page]: `<a href="${link}">` }), nothing), /links to a page that is held back/, `${page} ${link}`);
    }
    for (const words of NO_DATE) assert.throws(() => publish(site({ privacy: words }), nothing), /no date yet/, words);

    const out = site();
    publish(out, base);
    assert.deepEqual(fs.readdirSync(path.join(out, "android")).sort(), ["index.html", NEWEST_APK, ...Object.keys(files)].sort());
    for (const name of [apkName(100007), NEWEST_APK]) assert.deepEqual(fs.readFileSync(path.join(out, "android", name)), APK);

    const refused = [
      ["on hold", site(), { held: true }, /on hold/],
      ...HELD_PAGES.map((page) => [`no ${page}`, site({ [page]: null }), {}, new RegExp(`the page /${page}/ is missing`)]),
      ["no date in English", site({ "privacy/kids-full": `Effective ${NO_DATE[0]}.` }), {}, /^Error: privacy\/kids-full\/index\.html has no date yet$/],
      ["no date in Arabic", site({ "ar/privacy/kids-full": `يسري من ${NO_DATE[1]}.` }), {}, /^Error: ar\/privacy\/kids-full\/index\.html has no date yet$/],
      ["a swapped app", site(), { download: download({ ...files, [apkName(100007)]: Buffer.from("x") }) }, /not the one/],
      ["not signed yet", site(), { download: download({ [apkName(100007)]: APK }) }, /ENOENT/],
    ];
    for (const [name, dir, change, reason] of refused) {
      assert.throws(() => publish(dir, { ...base, ...change }), reason, name);
      assert.ok(!fs.existsSync(path.join(dir, "android", "latest.json")), `${name} left something behind`);
    }
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
}));

test("a link to a held page is found however it is written", () => {
  const held = [
    ["index.html", 'href="android"'], ["index.html", 'href="./privacy/kids-full/index.html"'], ["ar/index.html", 'src="../android/img/icon.svg"'],
    ["ar/index.html", 'href="/android/?a=1&amp;b=2"'], ["guide/index.html", "href=../ar/android/"], ["ar/privacy/index.html", "href='kids-full'"],
    ["404.html", 'href="android/#samsung"'], ["privacy/index.html", 'href="//www.osratech.com/android"'], ["index.html", 'href="/guide/../android/"'],
  ];
  for (const [file, link] of held) assert.ok(linksToHeldPage(file, `<a class="x" ${link}>`), `${file} ${link}`);
  const free = [
    ["index.html", 'href="/android-help/"'], ["index.html", 'href="https://www.android.com/android/"'], ["privacy/index.html", 'href="android/"'],
    ["index.html", 'href="#android"'], ["index.html", 'href="mailto:android@osratech.com"'], ["index.html", 'href="kids-full/"'],
    ["index.html", 'href="/privacy/"'], ["index.html", 'href="https://"'],
  ];
  for (const [file, link] of free) assert.ok(!linksToHeldPage(file, `<a class="x" ${link}>`), `${file} ${link}`);
});

test("both Android checks must have passed on the commit", () => {
  const run = (name, conclusion = "success", slug = "github-actions") => ({ name, conclusion, app: { slug } });
  requireTests([run("child-android"), run("child-android-emulator")]);
  assert.throws(() => requireTests([run("child-android")]), /emulator did not pass/);
  assert.throws(() => requireTests([run("child-android", "failure"), run("child-android-emulator")]), /child-android did not/);
  assert.throws(() => requireTests([run("child-android", "success", "somebody"), run("child-android-emulator")]), /child-android did not/);
});

test("signing on GitHub is refused, and an error never prints key material", () => {
  const run = (args, env) => spawnSync(process.execPath, ["scripts/child-full-release.mjs", ...args], {
    encoding: "utf8", env: { PATH: process.env.PATH, ...env },
  });
  const onGitHub = run(["sign", "x", "y", HASH], { GITHUB_ACTIONS: "true" });
  assert.equal(onGitHub.status, 1);
  assert.match(onGitHub.stdout, /never signed on GitHub/);
  const missing = run(["sign", "no-such-folder", "y", HASH], { GITHUB_ACTIONS: "" });
  assert.equal(missing.status, 1);
  assert.match(missing.stdout, /a file is missing or unreadable/);
});

test("the family build runs by hand, from main, and never sees the update-file key", () => {
  const workflow = code(BUILD);
  assert.match(workflow, /^on:\n  workflow_dispatch:\n/m);
  assert.doesNotMatch(workflow, /^  (push|pull_request|pull_request_target|schedule|workflow_run|workflow_call):/m);
  assert.match(workflow, /if: github\.ref == 'refs\/heads\/main' && inputs\.confirm == 'build' && github\.run_attempt == 1\n/);
  assert.match(workflow, /environment: full-release\n/);
  assert.match(workflow, /OSRA_API_BASE: https:\/\/api\.osratech\.com\n/);
  assert.match(workflow, /OSRA_FULL_UPDATE_CHANNEL: production\n/);
  assert.match(workflow, /gh release create [^\n]*\\\n\s+--draft /);
  assert.doesNotMatch(workflow, /upload-artifact/); // anybody with an account can download those from a public repository
  for (const [, use] of workflow.matchAll(/uses: (\S+)/g)) assert.match(use, /@[0-9a-f]{40}$/, use);
  // The key ADR-0039 S1 keeps off GitHub must not be asked for by any workflow.
  for (const file of fs.readdirSync(".github/workflows")) {
    assert.doesNotMatch(read(`.github/workflows/${file}`), /OSRA_FULL_MANIFEST_ED25519_PEM/, file);
  }
  // The real app key is asked for in this one file only.
  const users = fs.readdirSync(".github/workflows").filter((file) => read(`.github/workflows/${file}`).includes("secrets.OSRA_FULL_"));
  assert.deepEqual(users, ["full-release.yml"]);
});

test("the website asks before it puts out the download folder", () => {
  const workflow = code(SITE);
  const order = ["cp -R site/. _site/", 'child-full-release.mjs publish _site "$RUNNER_TEMP/full"', "upload-pages-artifact@"]
    .map((part) => workflow.indexOf(part));
  assert.ok(order.every((at) => at > 0) && order[0] < order[1] && order[1] < order[2], "wrong order");
  assert.match(workflow, /  publish:\n    needs: assemble\n/);
});
