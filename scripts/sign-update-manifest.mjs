#!/usr/bin/env node
// Writes and signs `latest.json` for the computers that update themselves: OSRA for Mac (#628) and Windows (#626).
// ADR-0041 D4 and ADR-0039 S1: signed offline, never in CI. It uploads nothing.
//
// Two steps, because only a Mac can judge a Mac package and only Windows an .msi, and the key stays on one computer:
//
//   node scripts/sign-update-manifest.mjs inspect --platform macos --package OSRA-0.2.0-2.pkg --output facts.json
//
//   node scripts/sign-update-manifest.mjs sign --package OSRA-0.2.0-2.pkg --facts facts.json \
//     --version 0.2.0 --build 2 --channel production --signer <our team, or the certificate's name on Windows> \
//     --key <path of the private key> --key-id m1 --public-key m1=<64 hex> --public-key m2=<64 hex> \
//     --previous <folder with the live latest.json and latest.json.sig, or "none" for the first> \
//     [--urgent] --output-dir <a new folder for this release>
//
// The facts guard against a mistake at the signing desk. What protects a family is the check on its own computer.
import { spawnSync } from "node:child_process";
import { createHash, createPrivateKey, createPublicKey, sign, verify } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const HOST = "osratech.com";
const PLATFORMS = {
  macos: {
    folder: "mac", extension: ".pkg", identifier: "com.osratech.agent.pkg",
    packageVersion: (version, build) => `${version}.${build}`,
  },
  // Windows Installer compares three numbers only, so the build can't be a fourth (K31, #626).
  windows: { folder: "windows", extension: ".msi", identifier: "OSRA Kids", packageVersion: (version) => version },
};
const LARGEST = 500_000_000;
const EXPIRY_MS = 30 * 24 * 60 * 60 * 1000;
const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const REPOSITORY = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");

/** A refusal in our own words. Any other error's text may quote what it read, so it is never printed. */
export class Refusal extends Error {}
function must(condition, reason) {
  if (!condition) throw new Refusal(reason);
}

const VALUES = {
  inspect: ["--platform", "--package", "--output"],
  sign: ["--package", "--facts", "--version", "--build", "--channel", "--signer", "--key", "--key-id", "--public-key",
    "--previous", "--output-dir"],
};

export function parseArgs(command, argv) {
  must(Object.hasOwn(VALUES, command ?? ""), "the first word is inspect or sign");
  const args = { "--public-key": [] };
  for (let index = 0; index < argv.length; index += 1) {
    const name = argv[index];
    if (command === "sign" && name === "--urgent") {
      args[name] = true;
      continue;
    }
    // The argument itself is not repeated: it could be a key pasted in the wrong place.
    must(VALUES[command].includes(name), "an argument is unknown");
    const value = argv[(index += 1)];
    must(value && !value.startsWith("--"), `${name} needs a value`);
    if (name === "--public-key") {
      args[name].push(value);
    } else {
      must(!(name in args), `${name} is given twice`);
      args[name] = value;
    }
  }
  for (const name of VALUES[command]) must(args[name]?.length > 0, `${name} is required`);
  return args;
}

function sha256(file) {
  return createHash("sha256").update(fs.readFileSync(file)).digest("hex");
}

// MARK: inspect

function runTool(program, argv, env = {}) {
  const result = spawnSync(program, argv, { encoding: "utf8", env: { ...process.env, LC_ALL: "C", ...env } });
  const [stdout, stderr] = [result.stdout ?? "", result.stderr ?? ""];
  return { status: result.status ?? -1, stdout, output: `${stdout}${stderr}` };
}

/**
 * The questions of `PackageCheck.swift` about the package itself. The programs inside it are checked only there, on the
 * child's Mac, and by `check-installer.sh` when the package is built.
 */
export function inspectMac(file, run = runTool) {
  const signature = run("pkgutil", ["--check-signature", file]);
  must(signature.status === 0 &&
    signature.output.includes("Status: signed by a developer certificate issued by Apple for distribution"),
  "the package has no Developer ID signature");
  const signer = signature.output.match(/^\s*1\. Developer ID Installer: .* \(([A-Z0-9]{10})\)\s*$/m)?.[1];
  must(signer, "the package's signer is not a Developer ID Installer");
  must(run("xcrun", ["stapler", "validate", file]).status === 0, "the package has no notarisation ticket");

  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), "osra-inspect-"));
  try {
    const expanded = path.join(scratch, "package");
    must(run("pkgutil", ["--expand", file, expanded]).status === 0, "the package can't be opened");
    const names = fs.readdirSync(expanded).filter((name) => name !== "Resources").sort();
    must(names.join("/") === "Distribution/OSRA-component.pkg", "the package holds something else than OSRA");
    const info = fs.readFileSync(path.join(expanded, "OSRA-component.pkg", "PackageInfo"), "utf8").replace(/<!--[^]*?-->/g, "");
    const tag = info.match(/<pkg-info\b[^>]*>/)?.[0] ?? "";
    const attribute = (name) => tag.match(new RegExp(`\\s${name}="([^"]*)"`))?.[1];
    return { signer, identifier: attribute("identifier"), packageVersion: attribute("version") };
  } finally {
    fs.rmSync(scratch, { recursive: true, force: true });
  }
}

/** The path goes in through the environment, so no character in it is read as a command. */
const WINDOWS_FACTS = `
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$file = $env:OSRA_PACKAGE
$signature = Get-AuthenticodeSignature -LiteralPath $file
if ($signature.Status -ne 'Valid') { exit 3 }
$installer = New-Object -ComObject WindowsInstaller.Installer
$database = $installer.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $installer, @($file, 0))
function Read-Property($name) {
  $view = $database.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $database, @("SELECT Value FROM Property WHERE Property = '$name'"))
  [void]$view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
  $record = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
  $record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, 1)
}
$name = $signature.SignerCertificate.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
@{ signer = $name; identifier = (Read-Property 'ProductName'); packageVersion = (Read-Property 'ProductVersion') } | ConvertTo-Json -Compress
`;

export function inspectWindows(file, run = runTool) {
  const script = Buffer.from(WINDOWS_FACTS, "utf16le").toString("base64");
  // Windows' own, whatever stands first in PATH.
  const program = path.win32.join(process.env.SystemRoot ?? "C:\\Windows", "System32", "WindowsPowerShell", "v1.0", "powershell.exe");
  const result = run(program, ["-NoProfile", "-NonInteractive", "-EncodedCommand", script], { OSRA_PACKAGE: path.resolve(file) });
  must(result.status === 0, "the package has no valid signature, or this is not Windows");
  const { signer, identifier, packageVersion } = JSON.parse(result.stdout);
  return { signer, identifier, packageVersion };
}

export function inspect(argv, run = runTool) {
  const args = parseArgs("inspect", argv);
  const platform = args["--platform"];
  must(Object.hasOwn(PLATFORMS, platform), "--platform is macos or windows");
  const file = args["--package"];
  const facts = {
    platform,
    ...(platform === "macos" ? inspectMac(file, run) : inspectWindows(file, run)),
    size: fs.statSync(file).size,
    sha256: sha256(file),
  };
  fs.writeFileSync(args["--output"], `${JSON.stringify(facts, null, 2)}\n`);
  return facts;
}

// MARK: sign

export function readPublicKeys(values) {
  const keys = {};
  for (const value of values) {
    const [, id, hex] = value.match(/^([a-z][a-z0-9]{0,7})=([0-9a-f]{64})$/) ?? [];
    must(id, "a public key is written as <id>=<64 hexadecimal digits>");
    must(!(id in keys) && !Object.values(keys).includes(hex), "the two public keys must differ");
    keys[id] = hex;
  }
  must(Object.keys(keys).length === 2, "both public keys are needed: the one in use and the offline spare");
  return keys;
}

function isSignedBy(hex, json, signature) {
  const key = createPublicKey({ key: Buffer.concat([ED25519_SPKI_PREFIX, Buffer.from(hex, "hex")]), format: "der", type: "spki" });
  return verify(null, json, key, signature);
}

/** Strict, as on the child's computer: compared part by part, plain characters only, no query and no way up. */
export function isOurAddress(value, platform, channel) {
  const { folder, extension } = PLATFORMS[platform];
  const start = `https://${HOST}/${folder}/${channel === "staging" ? "staging/" : ""}`;
  if (typeof value !== "string" || !value.startsWith(start) || !value.endsWith(extension)) return false;
  return /^[A-Za-z0-9_-][A-Za-z0-9._-]*$/.test(value.slice(start.length));
}

/** Reads a signed manifest as a child's computer does: the signature first, and only then what it says. */
export function readManifest(json, signatureText, keys, platform, channel) {
  // Node drops what isn't base64, and the child's computer refuses it.
  const text = signatureText.toString("utf8").trim();
  must(/^[A-Za-z0-9+/]{86}==$/.test(text), "the manifest's signature is not whole");
  const signature = Buffer.from(text, "base64");
  const signedBy = Object.keys(keys).find((id) => isSignedBy(keys[id], json, signature));
  must(signedBy, "the manifest's signature belongs to neither public key");
  const manifest = JSON.parse(json);
  must(manifest.schema === 1 && manifest.platform === platform, "the manifest is for another platform, or names none");
  must(manifest.keyId === signedBy, "the manifest names another key than the one that signed it");
  must(Number.isSafeInteger(manifest.build) && manifest.build > 0, "the manifest has no build number");
  must(/^\d{1,4}\.\d{1,4}\.\d{1,4}$/.test(manifest.version), "the manifest has no version");
  must(isOurAddress(manifest.url, platform, channel), "the package's address is not ours");
  must(Number.isSafeInteger(manifest.size) && manifest.size > 0 && manifest.size <= LARGEST, "the package's size is out of range");
  must(/^[0-9a-f]{64}$/.test(manifest.sha256) && typeof manifest.urgent === "boolean", "the manifest is not whole");
  const [released, expires] = [Date.parse(manifest.releasedAt), Date.parse(manifest.expiresAt)];
  must(released < expires, "the manifest's dates are wrong");
  return manifest;
}

function isHigher(version, other) {
  const [a, b] = [version, other].map((text) => text.split(".").map(Number));
  const index = a.findIndex((number, place) => number !== b[place]);
  return index >= 0 && a[index] > b[index];
}

export function isInside(file, folder) {
  const relative = path.relative(fs.realpathSync(folder), fs.realpathSync(file));
  return relative !== ".." && !relative.startsWith(`..${path.sep}`) && !path.isAbsolute(relative);
}

export function signUpdate(argv, { env = process.env, now = new Date(), write = fs.writeFileSync } = {}) {
  const args = parseArgs("sign", argv);
  must(!env.CI && !env.GITHUB_ACTIONS, "a manifest is signed offline and never in CI (ADR-0039 S1)");
  must(!isInside(args["--key"], REPOSITORY), "the private key lies in the repository's folder");
  const keys = readPublicKeys(args["--public-key"]);
  const keyId = args["--key-id"];
  must(Object.hasOwn(keys, keyId), "--key-id names none of the public keys");
  const channel = args["--channel"];
  must(["production", "staging"].includes(channel), "--channel is production or staging");
  must(/^[1-9]\d*$/.test(args["--build"]), "--build is a whole number");
  const [version, build] = [args["--version"], Number(args["--build"])];

  const file = args["--package"];
  const facts = JSON.parse(fs.readFileSync(args["--facts"], "utf8"));
  must(Object.hasOwn(PLATFORMS, facts.platform ?? ""), "the facts name no platform");
  must(facts.size === fs.statSync(file).size && facts.sha256 === sha256(file), "the facts are about another file");
  must(facts.signer === args["--signer"], "the package is not signed by us");
  must(facts.identifier === PLATFORMS[facts.platform].identifier, "the package is not OSRA's");
  must(facts.packageVersion === PLATFORMS[facts.platform].packageVersion(version, build), "the package has another version or build");
  must(facts.platform !== "windows" || build <= 9999, "on Windows the build ends at 9999: the version has no room for more");
  // One number drives the installer, this file and what the app reports, so they can't drift apart (#626).
  must(facts.platform !== "windows" || version.split(".")[2] === String(build), "on Windows the third number of the version is the build");
  // `build-installer.sh` gives only a package for the live server a plain name.
  must((channel === "staging") === path.basename(file).includes("-staging"), "the package's name belongs to the other channel");

  const manifest = {
    schema: 1,
    platform: facts.platform,
    keyId,
    version,
    build,
    url: `https://${HOST}/${PLATFORMS[facts.platform].folder}/${channel === "staging" ? "staging/" : ""}${path.basename(file)}`,
    size: facts.size,
    sha256: facts.sha256,
    urgent: args["--urgent"] === true,
    releasedAt: now.toISOString(),
    expiresAt: new Date(now.getTime() + EXPIRY_MS).toISOString(),
  };
  if (args["--previous"] !== "none") {
    const read = (name) => fs.readFileSync(path.join(args["--previous"], name));
    const previous = readManifest(read("latest.json"), read("latest.json.sig"), keys, facts.platform, channel);
    must(build >= previous.build, "the build is lower than the live one");
    // Windows Installer leaves the old OSRA in place when the three numbers have not risen (#626).
    must(facts.platform !== "windows" || build === previous.build || isHigher(version, previous.version),
      "Windows needs a higher version for a higher build");
    must(!isHigher(previous.version, version), "the version is lower than the live one");
    // The same build again is right when the old manifest runs out or its file was broken. It must be newer.
    must(Date.parse(manifest.releasedAt) > Date.parse(previous.releasedAt), "the live manifest is newer than this one");
  }

  const json = Buffer.from(`${JSON.stringify(manifest, null, 2)}\n`, "utf8");
  const signature = Buffer.from(`${sign(null, json, createPrivateKey(fs.readFileSync(args["--key"]))).toString("base64")}\n`, "utf8");
  // Before anything is written: a wrong key file or a slip above must not leave a manifest behind.
  readManifest(json, signature, keys, facts.platform, channel);

  // Both files or neither: they are written and read back beside the folder, which then appears in one step. A folder that
  // is there already is never touched, so the pair of an earlier release stays whole.
  const target = path.resolve(args["--output-dir"]);
  must(!fs.lstatSync(target, { throwIfNoEntry: false }), "the output folder is there already: name a new one for each release");
  fs.mkdirSync(path.dirname(target), { recursive: true });
  const folder = fs.mkdtempSync(`${target}.part-`);
  const outputs = [["latest.json", json], ["latest.json.sig", signature]];
  try {
    for (const [name, bytes] of outputs) write(path.join(folder, name), bytes, { flag: "wx" });
    readManifest(...outputs.map(([name]) => fs.readFileSync(path.join(folder, name))), keys, facts.platform, channel);
    fs.renameSync(folder, target);
  } catch (error) {
    fs.rmSync(folder, { recursive: true, force: true });
    throw error;
  }
  return manifest;
}

if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) {
  try {
    const [command, ...argv] = process.argv.slice(2);
    if (command === "inspect") {
      const facts = inspect(argv);
      console.log(`inspected: ${facts.platform} ${facts.packageVersion}, signed by ${facts.signer}`);
    } else {
      parseArgs(command, argv);
      const manifest = signUpdate(argv);
      if (argv[argv.indexOf("--previous") + 1] === "none") {
        console.log("NO COMPARISON with a live manifest was made. That is right only for the very first release.");
      }
      // The times come from this computer's clock. One that runs ahead blocks every later manifest until then.
      console.log(`signed: ${manifest.platform} ${manifest.version}+${manifest.build} with ${manifest.keyId}, ` +
        `released ${manifest.releasedAt}, ends ${manifest.expiresAt}. Is the first time now?`);
    }
  } catch (error) {
    console.error(`refused: ${error instanceof Refusal ? error.message : "a file or a tool could not be used"}`);
    process.exitCode = 1;
  }
}
