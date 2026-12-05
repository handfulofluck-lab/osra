import assert from "node:assert/strict";
import { createHash, generateKeyPairSync, verify } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test, { after } from "node:test";

const api = await import("./staging-update-manifest.mjs").catch(() => ({}));
const RELEASED_AT = "2026-12-03T12:00:00.000Z";
const APK_URL = "https://github.com/handfulofluck-lab/osra/releases/download/staging-child-latest/osra-child-full-staging.apk";
const TEST_APK_URL = "https://github.com/handfulofluck-lab/osra/releases/download/staging-child-test/osra-child-full-staging-test.apk";
const BADGING = "package: name='com.osratech.child.full' versionCode='1754' versionName='0.2.0-full'\nminSdkVersion:'26'\ntargetSdkVersion:'35'\n";
const TEST_TEMP = fs.mkdtempSync(path.join(os.tmpdir(), "osra-staging-manifest-tests-"));
after(() => fs.rmSync(TEST_TEMP, { recursive: true, force: true }));
const { privateKey, publicKey } = generateKeyPairSync("ed25519");
const PRIVATE_PEM = privateKey.export({ type: "pkcs8", format: "pem" });
const PUBLIC_PEM = publicKey.export({ type: "spki", format: "pem" });
const PUBLIC_KEY_HEX = publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("hex");
const APK_SHA256 = createHash("sha256").update("synthetic-apk-bytes").digest("hex");

function fixture(name = "case") {
  const dir = fs.mkdtempSync(path.join(TEST_TEMP, `${name}-`));
  const apkPath = path.join(dir, "app-full-release.apk");
  const badgingPath = path.join(dir, "badging.txt");
  fs.writeFileSync(apkPath, "synthetic-apk-bytes");
  fs.writeFileSync(badgingPath, BADGING);
  return {
    dir,
    apkPath,
    args: ["--apk", apkPath, "--badging", badgingPath, "--url", APK_URL, "--released-at", RELEASED_AT, "--output-dir", dir],
  };
}

function manifestEnv(overrides = {}) {
  return {
    GITHUB_REF: "refs/heads/main",
    GH_TOKEN: "synthetic-placeholder",
    OSRA_STAGING_MANIFEST_ED25519_PEM: PRIVATE_PEM,
    OSRA_FULL_UPDATE_STAGING_KEY: PUBLIC_KEY_HEX,
    ...overrides,
  };
}

function promotionFixture(name) {
  const { dir, apkPath, args } = fixture(name);
  const testArgs = [...args];
  testArgs[testArgs.indexOf("--url") + 1] = TEST_APK_URL;
  const { manifest } = api.main(testArgs, manifestEnv());
  return { dir, apkPath, manifest, args: [...args, "--publish"] };
}

test("test artifact is copied intact to stable after checks and signed with the stable URL", () => {
  // Mutant: synthesize or rebuild APK bytes during promotion, or keep the test URL in the stable manifest.
  const { dir, apkPath, args } = promotionFixture("promote");
  const calls = [];
  const run = (argv) => { calls.push(argv); return { status: 0 }; };
  const output = api.promote(args, "1754", dir, manifestEnv({ GITHUB_EVENT_NAME: "workflow_dispatch" }), run, (apk) => apk === apkPath);
  assert.deepEqual(fs.readFileSync(output.apkPath), fs.readFileSync(apkPath));
  assert.equal(output.manifest.url, APK_URL);
  assert.equal(output.manifest.sha256, APK_SHA256);
  assert.ok(verify(null, fs.readFileSync(output.jsonPath), PUBLIC_PEM, Buffer.from(fs.readFileSync(output.signaturePath, "utf8").trim(), "base64")));
  assert.ok(calls.length > 0);
  assert.ok(calls.every((argv) => argv[2] === "staging-child-latest"));
});

test("promotion refusals happen before every release mutation", () => {
  // Mutants: remove any named guard, or move the release upload ahead of stable manifest verification.
  const cases = [
    ["ref", /GITHUB_REF/, { GITHUB_REF: "refs/heads/topic" }],
    ["event", /workflow_dispatch/, { GITHUB_EVENT_NAME: "push" }],
    ["version", /versionCode/, {}, (input) => { input.version = "1755"; }],
    ["badging", /badging/, {}, ({ args }) => fs.writeFileSync(args[3], BADGING.replace("1754", "1755"))],
    ["digest", /SHA-256/, {}, ({ apkPath }) => fs.writeFileSync(apkPath, "changed-apk")],
    ["signer", /signer/, {}, (input) => { input.signer = () => false; }],
    ["test signature", /detached manifest signature/, {}, ({ dir }) => fs.writeFileSync(path.join(dir, "latest.json.sig"), "AAAA")],
    ["new signature", /detached manifest signature/, { OSRA_STAGING_MANIFEST_ED25519_PEM: generateKeyPairSync("ed25519").privateKey.export({ type: "pkcs8", format: "pem" }) }],
  ];
  for (const [name, expected, overrides, mutate] of cases) {
    const input = { ...promotionFixture("refusal"), version: "1754", signer: () => true };
    mutate?.(input);
    const env = manifestEnv({ GITHUB_EVENT_NAME: "workflow_dispatch", ...overrides });
    let calls = 0;
    const run = () => { calls += 1; return { status: 0 }; };
    assert.throws(() => api.promote(input.args, input.version, input.dir, env, run, input.signer), expected, name);
    assert.equal(calls, 0, name);
  }
});

test("manifest uses APK facts and a detached signature over exact JSON bytes", () => {
  assert.equal(typeof api.buildManifest, "function");
  assert.equal(typeof api.signManifest, "function");
  const { dir, apkPath, args } = fixture("signed");
  const manifest = api.buildManifest(args);
  assert.deepEqual(manifest, {
    schema: 1,
    packageName: "com.osratech.child.full",
    versionCode: 1754,
    versionName: "0.2.0-full",
    url: APK_URL,
    sha256: createHash("sha256").update("synthetic-apk-bytes").digest("hex"),
    size: 19,
    minSdk: 26,
    releasedAt: RELEASED_AT,
    expiresAt: "2027-01-02T12:00:00.000Z",
    minSupportedVersionCode: 2,
    keyId: "s1",
  });
  const signed = api.signManifest(manifest, PRIVATE_PEM);
  assert.equal(signed.json.toString("utf8"), `${JSON.stringify(manifest, null, 2)}\n`);
  assert.equal("signature" in manifest, false);
  assert.ok(verify(null, signed.json, PUBLIC_PEM, Buffer.from(signed.signature.toString("utf8").trim(), "base64")));
  assert.equal(signed.signature.toString("utf8").endsWith("\n"), true);
  assert.equal(fs.statSync(apkPath).size, 19);
  assert.equal(fs.existsSync(dir), true);
});

test("manifest rejects a foreign package, off-site URL and invalid release time", () => {
  assert.equal(typeof api.buildManifest, "function");
  for (const [name, mutate, expected] of [
    ["package", (args) => { fs.writeFileSync(args[3], BADGING.replace("com.osratech.child.full", "com.osratech.child")); }, /packageName/],
    ["url", (args) => { args[5] = "https://example.invalid/update.apk"; }, /url/],
    ["date", (args) => { args[7] = "not-a-date"; }, /releasedAt/],
  ]) {
    const { args } = fixture(name);
    mutate(args);
    assert.throws(() => api.buildManifest(args), expected, name);
  }
});

test("staging URL trust accepts only the exact release URL and observed asset CDN", () => {
  assert.equal(typeof api.assertStagingUrl, "function");
  assert.doesNotThrow(() => api.assertStagingUrl(APK_URL));
  assert.doesNotThrow(() => api.assertStagingUrl("https://release-assets.githubusercontent.com/github-production-release-asset/id/file?required=signed-query", { allowAssetCdn: true }));
  for (const [name, value, options] of [
    ["http", "http://github.com/handfulofluck-lab/osra/releases/download/staging-child-latest/osra-child-full-staging.apk", {}],
    ["host", "https://objects.githubusercontent.com/file", { allowAssetCdn: true }],
    ["userinfo", "https://user@release-assets.githubusercontent.com/file", { allowAssetCdn: true }],
    ["port", "https://release-assets.githubusercontent.com:443/file", { allowAssetCdn: true }],
    ["query", `${APK_URL}?unexpected=1`, {}],
    ["cdn disabled", "https://release-assets.githubusercontent.com/file", {}],
  ]) {
    assert.throws(() => api.assertStagingUrl(value, options), /url|https|host|userinfo|port|query/, name);
  }
});

test("publication requires main, the named key and token before any release call", () => {
  assert.equal(typeof api.main, "function");
  const { args } = fixture("guards");
  for (const [name, env, expected] of [
    ["ref", manifestEnv({ GITHUB_REF: "refs/pull/1418/merge" }), /GITHUB_REF/],
    ["key", manifestEnv({ OSRA_STAGING_MANIFEST_ED25519_PEM: undefined }), /OSRA_STAGING_MANIFEST_ED25519_PEM/],
    ["token", manifestEnv({ GH_TOKEN: undefined }), /GH_TOKEN/],
  ]) {
    let calls = 0;
    const run = () => { calls += 1; return { status: 0 }; };
    assert.throws(() => api.main([...args, "--expected-sha256", APK_SHA256, "--publish"], env, run), expected, name);
    assert.equal(calls, 0, name);
  }
});

test("publication creates the rolling release when needed and uploads APK before manifest", () => {
  assert.equal(typeof api.main, "function");
  const { args } = fixture("publish");
  const calls = [];
  const run = (argv) => {
    calls.push(argv);
    return { status: argv[1] === "view" ? 1 : 0 };
  };
  const output = api.main([...args, "--expected-sha256", APK_SHA256, "--publish"], manifestEnv(), run);
  assert.equal(calls.length, 4);
  assert.deepEqual(calls[0].slice(0, 2), ["release", "view"]);
  assert.deepEqual(calls[1].slice(0, 2), ["release", "create"]);
  assert.deepEqual(calls[2].slice(0, 2), ["release", "upload"]);
  assert.ok(calls[2].includes(output.apkPath));
  assert.deepEqual(calls[3].slice(0, 2), ["release", "upload"]);
  assert.ok(calls[3].includes(output.jsonPath));
  assert.ok(calls[3].includes(output.signaturePath));
  assert.ok(calls.every((argv) => argv.includes("--clobber") === argv[1].startsWith("upload")));
  assert.ok(!JSON.stringify(calls).includes(PRIVATE_PEM));
});

test("an APK upload failure prevents any manifest upload", () => {
  assert.equal(typeof api.main, "function");
  const { args } = fixture("failed-upload");
  const calls = [];
  const run = (argv) => {
    calls.push(argv);
    return { status: argv[1] === "upload" ? 1 : 0 };
  };
  assert.throws(() => api.main([...args, "--expected-sha256", APK_SHA256, "--publish"], manifestEnv(), run), /upload/);
  assert.equal(calls.filter((argv) => argv[1] === "upload").length, 1);
});

test("an APK already at the release asset path does not copy onto itself", () => {
  assert.equal(typeof api.main, "function");
  const { args } = fixture("in-place");
  const outputDir = args[9];
  const target = path.join(outputDir, "osra-child-full-staging.apk");
  fs.copyFileSync(args[1], target);
  args[1] = target;
  const originalCopy = fs.copyFileSync;
  let copyCalls = 0;
  fs.copyFileSync = (...copyArgs) => {
    copyCalls += 1;
    return originalCopy(...copyArgs);
  };
  let output;
  try {
    output = api.main(args, manifestEnv());
  } finally {
    fs.copyFileSync = originalCopy;
  }

  assert.equal(copyCalls, 0);
  assert.equal(fs.readFileSync(target, "utf8"), "synthetic-apk-bytes");
  assert.equal(output.apkPath, target);
  assert.equal(fs.existsSync(target), true);
  assert.equal(fs.existsSync(output.jsonPath), true);
  assert.equal(fs.existsSync(output.signaturePath), true);
});


test("signed-build SHA-256 is enforced before any release call", () => {
  // Mutant: omit the expected-digest comparison and a changed/wrong APK can be published beside the verification log.
  const { args } = fixture("expected-hash");
  let calls = 0;
  const run = () => { calls += 1; return { status: 0 }; };
  assert.throws(
    () => api.main([...args, "--publish"], manifestEnv(), run),
    /--expected-sha256 is required for publication/,
  );
  assert.equal(calls, 0);
  assert.throws(
    () => api.main([...args, "--expected-sha256", "0".repeat(64), "--publish"], manifestEnv(), run),
    /APK SHA-256 does not match the signed-build log/,
  );
  assert.equal(calls, 0);

  const expected = createHash("sha256").update("synthetic-apk-bytes").digest("hex");
  const output = api.main([...args, "--expected-sha256", expected], manifestEnv(), run);
  assert.equal(output.manifest.sha256, expected);
});


test("publication rejects a mismatched manifest key pair before any release call", () => {
  // Mutant: sign and publish without checking the configured public half and clients reject the update signature.
  const { args } = fixture("wrong-public-key");
  const other = generateKeyPairSync("ed25519").publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("hex");
  let calls = 0;
  const run = () => { calls += 1; return { status: 0 }; };
  assert.throws(
    () => api.main(
      [...args, "--expected-sha256", APK_SHA256, "--publish"],
      manifestEnv({ OSRA_FULL_UPDATE_STAGING_KEY: other }),
      run,
    ),
    /detached manifest signature does not match OSRA_FULL_UPDATE_STAGING_KEY/,
  );
  assert.equal(calls, 0);
});
