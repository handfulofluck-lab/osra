import { spawnSync } from "node:child_process";
import { createHash, createPrivateKey, createPublicKey, sign, verify } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

const RELEASE_REPO = "handfulofluck-lab/osra";
function channel(tag, asset) {
  return { tag, asset, url: `https://github.com/${RELEASE_REPO}/releases/download/${tag}/${asset}` };
}
const STABLE = channel("staging-child-latest", "osra-child-full-staging.apk");
const TEST = channel("staging-child-test", "osra-child-full-staging-test.apk");
const ASSET_CDN_HOST = "release-assets.githubusercontent.com";
const PRIVATE_KEY_ENV = "OSRA_STAGING_MANIFEST_ED25519_PEM";
const PUBLIC_KEY_ENV = "OSRA_FULL_UPDATE_STAGING_KEY";
const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const EXPIRY_MS = 30 * 24 * 60 * 60 * 1000;

function parseArgs(argv) {
  const args = new Map();
  for (let index = 0; index < argv.length; index += 1) {
    const name = argv[index];
    if (name === "--publish") {
      args.set(name, true);
      continue;
    }
    if (!["--apk", "--badging", "--url", "--released-at", "--output-dir", "--expected-sha256"].includes(name)) {
      throw new Error(`unknown argument: ${name}`);
    }
    const value = argv[index + 1];
    if (!value) throw new Error(`${name} requires a value`);
    args.set(name, value);
    index += 1;
  }
  for (const name of ["--apk", "--badging", "--url", "--released-at", "--output-dir"]) {
    if (!args.has(name)) throw new Error(`${name} is required`);
  }
  return args;
}

export function assertStagingUrl(value, { allowAssetCdn = false } = {}) {
  const parsed = new URL(value);
  if (parsed.protocol !== "https:") throw new Error("url must use https");
  if (parsed.username || parsed.password) throw new Error("url userinfo is not allowed");
  const authority = value.slice(value.indexOf("://") + 3).split(/[/?#]/, 1)[0];
  if (parsed.port || /:\d+$/.test(authority)) throw new Error("url port is not allowed");
  if (parsed.pathname.includes("..") || /%2e%2e/i.test(parsed.pathname)) throw new Error("url path is not allowed");
  if (allowAssetCdn && parsed.hostname === ASSET_CDN_HOST) return true;
  if (parsed.hostname !== "github.com") throw new Error("url host is not allowed");
  if (parsed.search) throw new Error("url query is not allowed on the release URL");
  if (value !== STABLE.url && value !== TEST.url) throw new Error("url must be an exact staging release asset");
  return true;
}

export function buildManifest(argv) {
  const args = parseArgs(argv);
  const badging = fs.readFileSync(args.get("--badging"), "utf8");
  const packageMatch = badging.match(/^package:\s+name='([^']+)'\s+versionCode='([^']+)'\s+versionName='([^']*)'/m);
  if (!packageMatch) throw new Error("packageName/version badging is missing");
  const [_, packageName, rawVersionCode, versionName] = packageMatch;
  if (packageName !== "com.osratech.child.full") throw new Error(`packageName is not com.osratech.child.full: ${packageName}`);
  const versionCode = Number(rawVersionCode);
  if (!Number.isSafeInteger(versionCode) || versionCode <= 0) throw new Error("versionCode must be a positive integer");
  if (!versionName) throw new Error("versionName is required");
  const sdkMatch = badging.match(/^minSdkVersion:'(\d+)'/m);
  if (!sdkMatch) throw new Error("minSdk badging is missing");
  const minSdk = Number(sdkMatch[1]);
  if (!Number.isSafeInteger(minSdk) || minSdk <= 0) throw new Error("minSdk must be positive");
  const releasedAt = new Date(args.get("--released-at"));
  if (Number.isNaN(releasedAt.getTime())) throw new Error("releasedAt is invalid");
  const url = args.get("--url");
  assertStagingUrl(url);
  const apkPath = args.get("--apk");
  const sha256 = createHash("sha256").update(fs.readFileSync(apkPath)).digest("hex");
  const expectedSha256 = args.get("--expected-sha256");
  if (expectedSha256 !== undefined && expectedSha256 !== sha256) {
    throw new Error("APK SHA-256 does not match the signed-build log");
  }
  return {
    schema: 1,
    packageName,
    versionCode,
    versionName,
    url,
    sha256,
    size: fs.statSync(apkPath).size,
    minSdk,
    releasedAt: releasedAt.toISOString(),
    expiresAt: new Date(releasedAt.getTime() + EXPIRY_MS).toISOString(),
    minSupportedVersionCode: 2,
    keyId: "s1",
  };
}

export function signManifest(manifest, privateKeyPem) {
  const key = createPrivateKey(privateKeyPem);
  const json = Buffer.from(`${JSON.stringify(manifest, null, 2)}\n`, "utf8");
  const signature = Buffer.from(`${sign(null, json, key).toString("base64")}\n`, "utf8");
  return { json, signature };
}

function runGh(argv, env) {
  return spawnSync("gh", argv, { env, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
}

function checkedGh(run, argv, env) {
  const result = run(argv, env);
  if (result.status !== 0) throw new Error(`gh ${argv.slice(0, 2).join(" ")} failed with exit ${result.status}`);
}

function requirePublication(env) {
  if (env.GITHUB_REF !== "refs/heads/main") throw new Error("GITHUB_REF must be refs/heads/main for publication");
  if (!env.GH_TOKEN) throw new Error("GH_TOKEN is required for publication");
}

function verifyManifestSignature(json, signature, env) {
  const publicKeyHex = env[PUBLIC_KEY_ENV];
  if (!publicKeyHex || !/^[0-9A-Fa-f]{64}$/.test(publicKeyHex)) {
    throw new Error(`${PUBLIC_KEY_ENV} must be 64 hexadecimal characters for publication`);
  }
  const publicKey = createPublicKey({
    key: Buffer.concat([ED25519_SPKI_PREFIX, Buffer.from(publicKeyHex, "hex")]),
    format: "der",
    type: "spki",
  });
  const signatureBytes = Buffer.from(signature.toString("utf8").trim(), "base64");
  if (!verify(null, json, publicKey, signatureBytes)) {
    throw new Error(`detached manifest signature does not match ${PUBLIC_KEY_ENV}`);
  }
}

function verifyCiTestSigner(apk, env) {
  return spawnSync("bash", ["scripts/ci-test-signing.sh", "--verify", apk], {
    env, stdio: "inherit",
  }).status === 0;
}

/** Promote the intact signed test asset. No release mutation happens until every check passes. */
export function promote(argv, expectedVersion, sourceDir, env = process.env, run = runGh, checkSigner = verifyCiTestSigner) {
  requirePublication(env);
  if (env.GITHUB_EVENT_NAME !== "workflow_dispatch") throw new Error("promotion requires workflow_dispatch");
  if (!/^[1-9]\d*$/.test(expectedVersion ?? "")) throw new Error("expected versionCode must be a positive integer");
  const args = parseArgs(argv);
  if (args.get("--url") !== STABLE.url || !args.has("--publish")) throw new Error("promotion targets the stable release");

  const sourceJson = fs.readFileSync(path.join(sourceDir, "latest.json"));
  const sourceSignature = fs.readFileSync(path.join(sourceDir, "latest.json.sig"));
  verifyManifestSignature(sourceJson, sourceSignature, env);
  const source = JSON.parse(sourceJson);
  if (source.schema !== 1 || source.keyId !== "s1" || source.url !== TEST.url ||
      source.packageName !== "com.osratech.child.full" ||
      typeof source.sha256 !== "string" || !/^[0-9a-f]{64}$/.test(source.sha256)) {
    throw new Error("invalid test manifest");
  }
  const expectedCode = Number(expectedVersion);
  if (!Number.isSafeInteger(expectedCode) || source.versionCode !== expectedCode) {
    throw new Error("test manifest versionCode does not match the requested version");
  }
  const apk = args.get("--apk");
  // Read APK facts and compare the signed source digest before the signer or release writer is called.
  const candidateArgs = [...argv, "--expected-sha256", source.sha256];
  const candidate = buildManifest(candidateArgs);
  if (candidate.versionCode !== expectedCode || candidate.size !== source.size ||
      candidate.minSdk !== source.minSdk || candidate.versionName !== source.versionName) {
    throw new Error("test manifest does not match the APK badging");
  }
  if (!checkSigner(apk, env)) throw new Error("test APK signer does not match the CI-test certificate");
  return main(candidateArgs, env, run);
}

export function main(argv, env = process.env, run = runGh) {
  const args = parseArgs(argv);
  const publish = args.has("--publish");
  if (publish) requirePublication(env);
  if (publish && !args.has("--expected-sha256")) throw new Error("--expected-sha256 is required for publication");
  const privateKeyPem = env[PRIVATE_KEY_ENV];
  if (!privateKeyPem) throw new Error(`${PRIVATE_KEY_ENV} is required`);

  const manifest = buildManifest(argv);
  const signed = signManifest(manifest, privateKeyPem);
  if (publish) verifyManifestSignature(signed.json, signed.signature, env);
  const target = manifest.url === TEST.url ? TEST : STABLE;
  const outputDir = args.get("--output-dir");
  fs.mkdirSync(outputDir, { recursive: true });
  const apkPath = path.join(outputDir, target.asset);
  const jsonPath = path.join(outputDir, "latest.json");
  const signaturePath = path.join(outputDir, "latest.json.sig");
  if (path.resolve(args.get("--apk")) !== path.resolve(apkPath)) {
    fs.copyFileSync(args.get("--apk"), apkPath);
  }
  fs.writeFileSync(jsonPath, signed.json);
  fs.writeFileSync(signaturePath, signed.signature);

  if (publish) {
    const view = run(["release", "view", target.tag, "--repo", RELEASE_REPO], env);
    if (view.status !== 0) {
      checkedGh(run, ["release", "create", target.tag, "--repo", RELEASE_REPO,
        "--title", target === TEST ? "Child Full staging (test)" : "Child Full staging (rolling)",
        "--notes", "Staging-only Child Full update channel.",
        ...(target === TEST ? ["--prerelease", "--latest=false"] : [])], env);
    }
    checkedGh(run, ["release", "upload", target.tag, apkPath, "--repo", RELEASE_REPO, "--clobber"], env);
    checkedGh(run, ["release", "upload", target.tag, jsonPath, signaturePath, "--repo", RELEASE_REPO, "--clobber"], env);
  }
  return { apkPath, jsonPath, signaturePath, manifest };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const [, , command, ...rest] = process.argv;
    if (command === "promote") {
      const [expectedVersion, sourceDir, ...args] = rest;
      promote(args, expectedVersion, sourceDir);
    } else {
      main(process.argv.slice(2));
    }
  } catch {
    // Errors from tool output or private signing material are not printed.
    console.error("staging manifest generation or publication failed");
    process.exitCode = 1;
  }
}
