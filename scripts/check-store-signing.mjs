// The store upload key stays in one small job on main (#741). Run: node --test scripts/check-store-signing.mjs
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test, { after } from "node:test";

import { identity } from "./bundle-identity.mjs";

const SCRIPT = path.resolve("scripts/sign-store-bundle.sh");
const DIR = ".github/workflows";
const TEMP = fs.mkdtempSync(path.join(os.tmpdir(), "osra-store-signing-"));
after(() => fs.rmSync(TEMP, { recursive: true, force: true }));
const APPS = [
  { file: "child-android.yml", build: "child-android", artifact: "child-android-play-release-aab", app: "com.osratech.child" },
  { file: "parent-app.yml", build: "parent-app", artifact: "parent-app-release-aab", app: "com.osratech.osraparent" },
];
const read = (file) => fs.readFileSync(path.join(DIR, file), "utf8");
const code = (text) => text.replace(/^\s*#.*\n/gm, "");

function jobs(workflow) {
  const parts = workflow.slice(workflow.search(/^jobs:\n/m) + 6).split(/^  (?=[a-z][a-z0-9-]*:\n)/m).slice(1);
  return Object.fromEntries(parts.map((part) => [part.slice(0, part.indexOf(":")), code(part)]));
}

function run(cmd, args, options = {}) {
  const result = spawnSync(cmd, args, { encoding: "utf8", ...options });
  return { status: result.status, text: `${result.stdout ?? ""}${result.stderr ?? ""}` };
}

function key(name, cn, password = "synthetic-pass") {
  const file = path.join(TEMP, `${name}.p12`);
  const made = run("keytool", ["-genkeypair", "-keystore", file, "-storetype", "PKCS12", "-storepass", password, "-keypass", password,
    "-alias", name, "-dname", `CN=${cn}`, "-keyalg", "RSA", "-keysize", "2048", "-validity", "2"]);
  assert.equal(made.status, 0, made.text);
  return { file, name, password };
}

const upload = key("upload", "Synthetic Upload Key");
const debug = key("debug", "Android Debug");
const fingerprint = (k) => run("keytool", ["-list", "-v", "-keystore", k.file, "-storepass", k.password]).text.match(/SHA256: (\S+)/)[1];
const UPLOAD_CERT = fingerprint(upload);

const varint = (n) => { const out = []; for (; n > 127; n = Math.floor(n / 128)) out.push((n % 128) | 128); return Buffer.from([...out, n]); };
const part = (number, value) => {
  if (typeof value === "number") return Buffer.concat([varint(number * 8), varint(value)]);
  const bytes = Buffer.from(value);
  return Buffer.concat([varint(number * 8 + 2), varint(bytes.length), bytes]);
};
const ANDROID = "http://schemas.android.com/apk/res/android";
function manifest({ app = "com.osratech.child", version = 528, written = String(version), extra = [] } = {}) {
  const attribute = (uri, name, value, compiled) => part(4, Buffer.concat([
    part(1, uri), part(2, name), part(3, value), ...(compiled === undefined ? [] : [part(6, part(7, part(6, compiled)))])]));
  return part(1, Buffer.concat([part(3, "manifest"), attribute(ANDROID, "versionCode", written, version),
    attribute(ANDROID, "versionName", "1.0"), attribute("", "package", app), ...extra.map((e) => attribute(...e))]));
}

function builtBundle(signedBy = [debug], content = manifest()) {
  const dir = fs.mkdtempSync(path.join(TEMP, "bundle-"));
  fs.mkdirSync(path.join(dir, "base/root/META-INF"), { recursive: true });
  fs.mkdirSync(path.join(dir, "META-INF/services"), { recursive: true });
  fs.mkdirSync(path.join(dir, "base/manifest"), { recursive: true });
  fs.writeFileSync(path.join(dir, "base/manifest/AndroidManifest.xml"), content);
  fs.writeFileSync(path.join(dir, "BundleConfig.pb"), "config");
  fs.writeFileSync(path.join(dir, "base/root/META-INF/LIB.SF"), "belongs to the app");
  fs.writeFileSync(path.join(dir, "META-INF/services/x.Y"), "belongs to the app");
  const file = path.join(dir, "app.aab");
  assert.equal(run("zip", ["-q", "-r", file, "BundleConfig.pb", "base", "META-INF"], { cwd: dir }).status, 0);
  for (const k of signedBy) {
    const signed = run("jarsigner", ["-keystore", k.file, "-storepass", k.password, file, k.name]);
    assert.equal(signed.status, 0, signed.text);
  }
  return file;
}

const sha256 = (file) => createHash("sha256").update(fs.readFileSync(file)).digest("hex");

function sign(input, changes = {}, { app = "com.osratech.child", version = "528", built = fs.existsSync(input) ? sha256(input) : "x" } = {}) {
  const temp = fs.mkdtempSync(path.join(TEMP, "run-"));
  const out = path.join(temp, "signed.aab");
  const env = {
    PATH: process.env.PATH, RUNNER_TEMP: temp, GITHUB_REF: "refs/heads/main",
    OSRA_UPLOAD_KEYSTORE_B64: fs.readFileSync(upload.file).toString("base64"),
    OSRA_UPLOAD_KEYSTORE_PASSWORD: upload.password, OSRA_UPLOAD_KEY_ALIAS: upload.name, OSRA_UPLOAD_KEY_PASSWORD: upload.password,
    OSRA_UPLOAD_CERT_SHA256: UPLOAD_CERT,
    ...changes,
  };
  const result = run("bash", [SCRIPT, input, out, app, version, built], { env });
  const left = fs.readdirSync(temp).filter((f) => f !== "signed.aab");
  assert.deepEqual(left, [], "the key must not stay on the runner");
  assert.ok(!result.text.includes(upload.password) && !result.text.includes(env.OSRA_UPLOAD_KEYSTORE_B64 || "\0"), "key material in the log");
  return { ...result, out, made: fs.existsSync(out) };
}

test("only the signing job can read the upload key, in both apps", () => {
  // Mutants: give the key back to a build job, drop the environment, or use `ci-test`.
  const readers = [];
  for (const file of fs.readdirSync(DIR)) {
    for (const [name, body] of Object.entries(jobs(read(file)))) {
      if (/secrets\.OSRA_UPLOAD_/.test(body)) readers.push(`${file}:${name}`);
    }
  }
  assert.deepEqual(readers.sort(), ["child-android.yml:sign-store-bundle", "parent-app.yml:sign-store-bundle"]);
  for (const { file } of APPS) {
    assert.doesNotMatch(code(read(file).split(/^jobs:\n/m)[0]), /secrets\./, "a workflow-level key reaches every job");
  }
});

test("the signing job runs on main only, after the build, and runs nothing but our script", () => {
  // Mutants: another branch, no build before it, a third-party action, an action at a tag, a login left behind, or Gradle next to the key.
  for (const { file, build, artifact, app } of APPS) {
    const all = jobs(read(file));
    const body = all["sign-store-bundle"];
    assert.match(body, /^    if: github\.ref == 'refs\/heads\/main'$/m);
    assert.match(body, /^    environment: store-signing$/m);
    assert.match(body, new RegExp(`^    needs: ${build}$`, "m"));
    assert.match(body, /^    permissions:\n      contents: read\n    runs-on/m);
    const used = [...body.matchAll(/uses: (\S+)/g)].map((m) => m[1].split("@"));
    // A tag can move to other code. This job holds the key, so every action is a fixed commit.
    for (const [action, at] of used) assert.match(at ?? "", /^[0-9a-f]{40}$/, `${file}: ${action}`);
    assert.match(body, /uses: actions\/checkout@\S+[^\n]*\n {8}with:\n {10}persist-credentials: false\n/);
    const uses = used.map(([action]) => action);
    assert.deepEqual(uses, ["actions/checkout", "actions/download-artifact", "actions/upload-artifact"]);
    const runs = [...body.matchAll(/^\s+run: (.*)$/gm)].map((m) => m[1]);
    assert.equal(runs.length, 1);
    const [, name] = runs[0].match(/^mkdir signed && bash scripts\/sign-store-bundle\.sh built\/(\S+\.aab) /) ?? [];
    assert.equal(runs[0], `mkdir signed && bash scripts/sign-store-bundle.sh built/${name} signed/${name} ${app} "$GITHUB_RUN_NUMBER" "$BUILT_SHA256"`);
    // The file is tied to this run: the build job records its digest after it read the app and the number.
    assert.match(body, new RegExp(`BUILT_SHA256: \\$\\{\\{ needs\\.${build}\\.outputs\\.bundle-sha256 \\}\\}`));
    assert.match(all[build], /bundle-sha256: \$\{\{ steps\.bundle\.outputs\.sha256 \}\}/);
    const [, checked] = all[build].match(/id: bundle\n +run: \|\n +SHA256="\$\(node \.\.\/\.\.\/scripts\/bundle-identity\.mjs (\S+) /) ?? [];
    assert.ok(all[build].includes(`${checked} ${app} "$GITHUB_RUN_NUMBER")"`), "the build job does not check its own bundle");
    assert.ok(all[build].includes(`name: ${artifact}-unsigned\n          path: apps/${build}/${checked}\n`), "another file is uploaded than was checked");
    assert.doesNotMatch(body, /run-id:|github-token:/, "a bundle of another run must not be reachable");
    // The store name belongs to the signed file. The build's own file says that it is unsigned.
    assert.match(all[build], new RegExp(`name: ${artifact}-unsigned\\n`));
    assert.doesNotMatch(all[build], new RegExp(`name: ${artifact}\\n`));
    assert.match(body, new RegExp(`name: ${artifact}-unsigned\\n          path: built\\n`));
    assert.match(body, new RegExp(`name: ${artifact}\\n          path: signed/`));
    // The ID that is signed is the ID that is uploaded, so a new app ID has to reach both files together.
    assert.match(code(read("play-upload.yml")), new RegExp(`echo "package=${app}" >> "\\$GITHUB_OUTPUT"\\n\\s+echo "artifact=${artifact}"`));
  }
});

const step = (file, name) => {
  const body = read(file).split(`      - name: ${name}\n`)[1].split(/^      - /m)[0];
  return body.split("        run: |\n")[1].replace(/^          /gm, "");
};

test("main refuses to build a store bundle without Firebase or, for the Parent app, without its server address", () => {
  // Mutants: warn instead of stopping, or stop pull requests too.
  const status = (script, ref, env = {}) => run("bash", ["-e", "-c", script], { cwd: TEMP, env: { PATH: process.env.PATH, GITHUB_REF: ref, ...env } }).status;
  for (const { file } of APPS) {
    const firebase = step(file, "Materialise Firebase config (if configured)");
    assert.equal(status(firebase, "refs/heads/main"), 1, file);
    assert.equal(status(firebase, "refs/pull/1/merge"), 0, file);
  }
  const address = step("parent-app.yml", "Release build (AAB)").match(/^case "\$OSRA_API_BASE" in\n[\s\S]*?^esac$/m)[0];
  assert.equal(status(address, "refs/heads/main"), 1);
  assert.equal(status(address, "refs/pull/1/merge"), 0);
  assert.equal(status(address, "refs/heads/main", { OSRA_API_BASE: "https://example.test" }), 0);
  assert.equal(status(address, "refs/pull/1/merge", { OSRA_API_BASE: "http://example.test" }), 1);
});

test("the Parent bundle that main builds without the key is still checked as a store build", () => {
  // Mutants: no mark on main, a mark on pull requests or on the debug APK, or Gradle asks for the key only.
  const script = step("parent-app.yml", "Release build (AAB)").match(/^STORE_BUNDLE=""\n[\s\S]*$/m)[0]
    .replaceAll(/\$\{\{.*?\}\}/g, "7");
  const bin = fs.mkdtempSync(path.join(TEMP, "flutter-"));
  fs.writeFileSync(path.join(bin, "flutter"), '#!/bin/sh\necho "$2 store=$OSRA_STORE_BUNDLE"\n', { mode: 0o755 });
  const marks = (ref) => run("bash", ["-e", "-c", script], {
    cwd: TEMP, env: { PATH: `${bin}:${process.env.PATH}`, GITHUB_REF: ref, OSRA_API_BASE: "https://example.test", MAPS_DEFINE: "" },
  }).text.trim();
  assert.equal(marks("refs/heads/main"), "appbundle store=true\napk store=");
  assert.equal(marks("refs/pull/1/merge"), "appbundle store=\napk store=");
  const gradle = fs.readFileSync(path.join(DIR, "../../apps/parent-app/android/app/build.gradle.kts"), "utf8");
  assert.match(gradle, /^val storeBuild = releaseStoreFile != null \|\| System\.getenv\("OSRA_STORE_BUNDLE"\) == "true"$/m);
  assert.equal(gradle.match(/if \(storeBuild\)/g)?.length, 2, "the map rule and the Firebase rule");
});

test("the signed bundle carries the upload key alone, and the app's own files are untouched", () => {
  for (const signedBy of [[debug], [], [debug, upload]]) {
    const input = builtBundle(signedBy);
    const result = sign(input, { GITHUB_SHA: "abc123" });
    assert.equal(result.status, 0, result.text);
    assert.match(result.text, /Owner: CN=Synthetic Upload Key/);
    assert.ok(result.text.includes(`com.osratech.child 528 from abc123: built sha256 ${sha256(input)}, signed sha256 ${sha256(result.out)}`), result.text);
    const cert = run("keytool", ["-printcert", "-jarfile", result.out]).text;
    assert.equal(cert.match(/^Signer #/gm).length, 1);
    assert.doesNotMatch(cert, /Android Debug/);
    const names = run("unzip", ["-Z1", result.out]).text.split("\n");
    for (const kept of ["BundleConfig.pb", "base/root/META-INF/LIB.SF", "META-INF/services/x.Y"]) assert.ok(names.includes(kept), kept);
    assert.equal(run("unzip", ["-p", result.out, "base/root/META-INF/LIB.SF"]).text, "belongs to the app");
  }
});

test("no store bundle comes out when anything about the key is wrong", () => {
  const input = builtBundle();
  const refused = [
    [{ GITHUB_REF: "refs/heads/claude/x" }, /main only/],
    [{ GITHUB_REF: "" }, /main only/],
    ...["KEYSTORE_B64", "KEYSTORE_PASSWORD", "KEY_ALIAS", "KEY_PASSWORD", "CERT_SHA256"].map((n) => [{ [`OSRA_UPLOAD_${n}`]: "" }, new RegExp(`OSRA_UPLOAD_${n} is not set`)]),
    [{ OSRA_UPLOAD_KEYSTORE_PASSWORD: "wrong-pass" }, /cannot be opened/],
    [{ OSRA_UPLOAD_KEY_ALIAS: "other" }, /cannot be opened/],
    [{ OSRA_UPLOAD_KEYSTORE_B64: "%%%" }, /not base64/],
    [{ OSRA_UPLOAD_CERT_SHA256: fingerprint(debug) }, /another key than/],
  ];
  for (const [change, message] of refused) {
    const result = sign(input, change);
    assert.notEqual(result.status, 0, JSON.stringify(Object.keys(change)));
    assert.match(result.text, message);
    assert.equal(result.made, false);
  }
  const missing = sign(path.join(TEMP, "absent.aab"));
  assert.notEqual(missing.status, 0);
  assert.match(missing.text, /is missing/);
});

test("a bundle of another app, another build or another run is never signed", () => {
  const input = builtBundle();
  for (const [bundle, expected, message] of [
    [input, { app: "com.osratech.osraparent" }, /is com\.osratech\.child, not com\.osratech\.osraparent/],
    [input, { version: "529" }, /versionCode 528, not 529/],
    [input, { built: "0".repeat(64) }, /not the file that this run's build job made/],
    [input, { built: "" }, /the sha256 that the build job recorded/],
    // Android reads the compiled number, so a text that says something else must not help.
    [builtBundle([debug], manifest({ version: 7, written: "528" })), {}, /versionCode 7, not 528/],
    [builtBundle([debug], manifest({ extra: [["", "package", "com.other"]] })), {}, /2 "package" values/],
    [builtBundle([debug], manifest().subarray(0, 40)), {}, /cannot be read/],
    [builtBundle([debug], ""), {}, /cannot be read/],
  ]) {
    const result = sign(bundle, {}, expected);
    assert.notEqual(result.status, 0, String(message));
    assert.match(result.text, message);
    assert.equal(result.made, false);
  }
  assert.deepEqual(identity(manifest()), { package: "com.osratech.child", versionCode: "528" });
});
