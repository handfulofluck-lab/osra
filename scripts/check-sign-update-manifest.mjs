import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash, generateKeyPairSync } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test, { after } from "node:test";
import { fileURLToPath } from "node:url";
import { inspect, isInside, isOurAddress, parseArgs, readManifest, signUpdate } from "./sign-update-manifest.mjs";

// The keys are made anew in every run. No key of ours is needed or read here.
const TEMP = fs.mkdtempSync(path.join(os.tmpdir(), "osra-sign-update-"));
after(() => fs.rmSync(TEMP, { recursive: true, force: true }));
const TEAM = "ABCDE12345";
const NOW = new Date("2027-01-10T08:00:00.000Z");
const SCRIPT = fileURLToPath(new URL("./sign-update-manifest.mjs", import.meta.url));

function makeKey(name) {
  const { privateKey, publicKey } = generateKeyPairSync("ed25519");
  const file = path.join(TEMP, `${name}.pem`);
  fs.writeFileSync(file, privateKey.export({ type: "pkcs8", format: "pem" }));
  return { file, hex: publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("hex") };
}
const M1 = makeKey("m1");
const M2 = makeKey("m2");
const STRANGER = makeKey("stranger");
const KEYS = { m1: M1.hex, m2: M2.hex };

/** Everything right for the first Mac release. Each case then changes one thing. */
function desk({ facts = {}, args = {}, name = "OSRA-0.2.0-2.pkg" } = {}) {
  const folder = fs.mkdtempSync(path.join(TEMP, "desk-"));
  const file = path.join(folder, name);
  fs.writeFileSync(file, "package bytes");
  const factsFile = path.join(folder, "facts.json");
  fs.writeFileSync(factsFile, JSON.stringify({
    platform: "macos", signer: TEAM, identifier: "com.osratech.agent.pkg", packageVersion: "0.2.0.2", size: 13,
    sha256: createHash("sha256").update("package bytes").digest("hex"), ...facts,
  }));
  const all = {
    "--package": file, "--facts": factsFile, "--version": "0.2.0", "--build": "2", "--channel": "production",
    "--signer": TEAM, "--key": M1.file, "--key-id": "m1", "--previous": "none", "--output-dir": path.join(folder, "out"), ...args,
  };
  const argv = Object.entries(all).flat().concat("--public-key", `m1=${M1.hex}`, "--public-key", `m2=${M2.hex}`);
  return { folder, file, argv, out: all["--output-dir"] };
}
const run = (d, now = NOW) => signUpdate(d.argv, { env: {}, now });
const refused = (d, reason, options = { env: {}, now: NOW }) => {
  assert.throws(() => signUpdate(d.argv, options), reason);
  assert.equal(fs.existsSync(d.out), false, "nothing is written");
};

test("a manifest is written, signed and read back", () => {
  const d = desk();
  run(d);
  const [json, signature] = ["latest.json", "latest.json.sig"].map((name) => fs.readFileSync(path.join(d.out, name)));
  assert.deepEqual(readManifest(json, signature, KEYS, "macos", "production"), {
    schema: 1, platform: "macos", keyId: "m1", version: "0.2.0", build: 2, url: "https://osratech.com/mac/OSRA-0.2.0-2.pkg",
    size: 13, sha256: createHash("sha256").update("package bytes").digest("hex"), urgent: false,
    releasedAt: "2027-01-10T08:00:00.000Z", expiresAt: "2027-02-09T08:00:00.000Z",
  });
  // Mutant: verifying the parsed fields instead of the bytes.
  const changed = Buffer.from(json.toString().replace('"urgent": false', '"urgent": true'));
  assert.throws(() => readManifest(changed, signature, KEYS, "macos", "production"), /neither public key/);
  // Mutant: the platform not compared, so a Windows computer takes the Mac's manifest.
  assert.throws(() => readManifest(json, signature, KEYS, "windows", "production"), /another platform/);
  assert.throws(() => readManifest(json, signature, KEYS, "macos", "staging"), /address/);
  // Mutant: a signature that Node repairs in silence and the child's computer refuses.
  for (const broken of [`${signature.toString().trim().slice(0, -2)}\n`, `*${signature}`]) {
    assert.throws(() => readManifest(json, Buffer.from(broken), KEYS, "macos", "production"), /not whole/);
  }
});

test("both files appear together or not at all", () => {
  // Mutant: writing into a folder that is there, where the second file can fail after the first has replaced the old one.
  const d = desk();
  fs.mkdirSync(path.join(d.out, "latest.json.sig"), { recursive: true });
  fs.writeFileSync(path.join(d.out, "latest.json"), "the live one");
  assert.throws(() => run(d), /there already/);
  assert.equal(fs.readFileSync(path.join(d.out, "latest.json"), "utf8"), "the live one");
  // Mutant: a pair that is whole written over by the next release.
  const whole = desk();
  run(whole);
  const before = fs.readFileSync(path.join(whole.out, "latest.json"));
  assert.throws(() => run(whole, new Date(+NOW + 1000)), /there already/);
  assert.deepEqual(fs.readFileSync(path.join(whole.out, "latest.json")), before);
  // Mutant: one half left behind, or the folder it was written in.
  const half = desk();
  let written = 0;
  const write = (...file) => {
    written += 1;
    if (written === 2) throw new Error("the disk is full");
    fs.writeFileSync(...file);
  };
  refused(half, /disk is full/, { env: {}, now: NOW, write });
  assert.equal(written, 2);
  assert.deepEqual(fs.readdirSync(half.folder).filter((name) => name.startsWith("out")), []);
});

const WINDOWS = { platform: "windows", identifier: "OSRA Kids", signer: "Some Company" };

test("Windows and the spare key take the same way", () => {
  const d = desk({
    name: "OSRA-Kids-0.2.2-staging.msi", facts: { ...WINDOWS, packageVersion: "0.2.2" },
    args: { "--version": "0.2.2", "--signer": "Some Company", "--channel": "staging", "--key": M2.file, "--key-id": "m2" },
  });
  const manifest = run(d);
  assert.equal(manifest.url, "https://osratech.com/windows/staging/OSRA-Kids-0.2.2-staging.msi");
  assert.equal(manifest.keyId, "m2");
});

test("on Windows the build is the third number of the version, and both rise", () => {
  const release = (version, build, previous, packageVersion = version) => desk({
    name: `OSRA-Kids-${version}.msi`, facts: { ...WINDOWS, packageVersion },
    args: { "--signer": "Some Company", "--version": version, "--build": build, "--previous": previous },
  });
  const later = { env: {}, now: new Date(+NOW + 1000) };
  const first = release("0.2.9", "9", "none");
  run(first);
  // Mutant: the Mac's four numbers for Windows, whose Installer reads only three.
  refused(release("0.2.10", "10", first.out, "0.2.10.10"), /another version/, later);
  // Mutants: the build and the version free to drift apart, or the count starting again with a new minor version.
  refused(release("0.2.9", "10", first.out), /third number/, later);
  refused(release("0.3.0", "10", first.out), /third number/, later);
  refused(release("0.3.1", "1", first.out), /lower than the live one/, later);
  // Mutant: the end of the count refused without saying why.
  refused(release("0.2.10000", "10000", first.out), /ends at 9999/, later);
  // Mutant: the version not compared, so Windows Installer keeps the old OSRA.
  refused(release("0.1.10", "10", first.out), /higher version/, later);
  // Mutant: compared as text, where 0.2.10 comes before 0.2.9.
  assert.equal(run(release("0.2.10", "10", first.out), later.now).build, 10);
  assert.equal(run(release("0.2.9", "9", first.out), later.now).build, 9);
  // Mutant: the version free to fall while the build stays.
  refused(release("0.1.9", "9", first.out), /version is lower/, later);
});

test("it refuses the wrong package", () => {
  // Mutants: any one of these comparisons left out.
  refused(desk({ facts: { signer: "ZZZZZ99999" } }), /not signed by us/);
  refused(desk({ facts: { identifier: "com.osratech.other.pkg" } }), /not OSRA's/);
  refused(desk({ facts: { packageVersion: "0.1.0.1" } }), /another version/);
  refused(desk({ facts: { sha256: "0".repeat(64) } }), /another file/);
  refused(desk({ facts: { size: 14 } }), /another file/);
  refused(desk({ facts: { platform: undefined } }), /no platform/);
  refused(desk({ name: "OSRA-0.2.0-2-staging.pkg" }), /other channel/);
  refused(desk({ args: { "--channel": "staging" } }), /other channel/);
  refused(desk({ name: "OSRA 0.2.0.pkg" }), /address/);
  refused(desk({ name: "OSRA-0.2.0-2.msi" }), /address/);
});

test("it refuses to go back", () => {
  const first = desk({ facts: { packageVersion: "0.2.0.3" }, args: { "--build": "3" } });
  run(first);
  const previous = { "--previous": first.out };
  // Mutant: `>` for the build, so a manifest that runs out can't be renewed; or no comparison at all.
  refused(desk({ args: previous }), /lower than the live one/, { env: {}, now: new Date(+NOW + 1000) });
  const renewed = desk({ facts: { packageVersion: "0.2.0.3" }, args: { ...previous, "--build": "3" } });
  refused(renewed, /live manifest is newer/);
  assert.equal(run(renewed, new Date(+NOW + 1000)).build, 3);
  // Mutant: the version compared on Windows only.
  refused(desk({ facts: { packageVersion: "0.1.0.4" }, args: { ...previous, "--version": "0.1.0", "--build": "4" } }),
    /version is lower/, { env: {}, now: new Date(+NOW + 1000) });
  // Mutant: believing a live manifest that somebody else signed.
  fs.writeFileSync(path.join(first.out, "latest.json"), "{}");
  refused(desk({ args: previous }), /neither public key/);
});

test("it refuses the wrong key and never works in CI", () => {
  // Mutant: writing without reading back with the public keys.
  refused(desk({ args: { "--key": STRANGER.file } }), /neither public key/);
  refused(desk({ args: { "--key": M2.file } }), /another key/);
  refused(desk({ args: { "--key-id": "m3" } }), /none of the public keys/);
  refused(desk(), /never in CI/, { env: { CI: "true" }, now: NOW });
  refused(desk(), /never in CI/, { env: { GITHUB_ACTIONS: "true" }, now: NOW });
  refused(desk({ args: { "--key": SCRIPT } }), /in the repository/);
  // Mutant: every name that starts with two dots taken for a way out of the folder.
  const root = fs.mkdtempSync(path.join(TEMP, "root-"));
  fs.mkdirSync(path.join(root, "..keys"));
  for (const name of ["..key.pem", path.join("..keys", "m1.pem")]) {
    fs.writeFileSync(path.join(root, name), "");
    assert.equal(isInside(path.join(root, name), root), true, name);
  }
  assert.equal(isInside(M1.file, root), false);
  assert.equal(isInside(TEMP, root), false);
  // Mutant: any spelling of a number taken for the build.
  for (const build of ["0x2", "2.0", " 2", "02", "0"]) refused(desk({ args: { "--build": build } }), /whole number/);
  const one = desk();
  one.argv.splice(-2);
  refused(one, /both public keys/);
  const twice = desk();
  twice.argv[twice.argv.length - 1] = `m2=${M1.hex}`;
  refused(twice, /must differ/);
});

test("only our own folder is an address", () => {
  assert.ok(isOurAddress("https://osratech.com/mac/OSRA-1.0.0-7.pkg", "macos", "production"));
  for (const address of ["http://osratech.com/mac/a.pkg", "https://osratech.com.example.org/mac/a.pkg",
    "https://osratech.com@example.org/mac/a.pkg", "https://osratech.com:8443/mac/a.pkg", "https://osratech.com/mac/../a.pkg",
    "https://osratech.com/mac/%2e%2e/a.pkg", "https://osratech.com/mac/staging/a.pkg", "https://osratech.com/windows/a.pkg",
    "https://osratech.com/mac/a.pkg?x=1", "https://osratech.com/mac/a.msi", "https://osratech.com/mac/.pkg", undefined]) {
    assert.equal(isOurAddress(address, "macos", "production"), false, address);
  }
});

test("a key never reaches the output", () => {
  // Mutant: printing the text of an error, which quotes the file that was read, or the argument that was not understood.
  const broken = path.join(TEMP, "broken.pem");
  fs.writeFileSync(broken, "SECRET-MARKER");
  const env = { PATH: process.env.PATH };
  for (const argv of [desk({ args: { "--key": broken } }).argv, desk({ args: { "--facts": broken } }).argv,
    ["SECRET-MARKER"], ["--key", "SECRET-MARKER", "SECRET-MARKER"]]) {
    const result = spawnSync(process.execPath, [SCRIPT, "sign", ...argv], { encoding: "utf8", env });
    assert.equal(result.status, 1);
    assert.match(result.stderr, /^refused: /);
    assert.ok(!`${result.stdout}${result.stderr}`.includes("SECRET-MARKER"));
  }
  const good = spawnSync(process.execPath, [SCRIPT, "sign", ...desk().argv], { encoding: "utf8", env });
  assert.equal(good.status, 0, good.stderr);
  // Mutants: silence about a comparison that was not made, or about the clock that was used.
  assert.match(good.stdout, /^NO COMPARISON[^\n]*\nsigned: macos 0\.2\.0\+2 with m1, released 20\d\d-\S+, ends 20\d\d-/);
  const first = desk();
  run(first, new Date(Date.now() - 60_000));
  const next = spawnSync(process.execPath, [SCRIPT, "sign", ...desk({ args: { "--previous": first.out } }).argv], { encoding: "utf8", env });
  assert.match(next.stdout, /^signed: /, next.stderr);
  assert.throws(() => parseArgs("publish", []), /inspect or sign/);
});

test("inspect asks macOS and Windows and keeps their answers", () => {
  const { folder, file } = desk();
  const output = path.join(folder, "found.json");
  let chain = `Status: signed by a developer certificate issued by Apple for distribution
    1. Developer ID Installer: Some (Made Up) Name (${TEAM})
    2. Developer ID Certification Authority`;
  let ticket = 0;
  let more = [];
  const mac = (program, argv) => {
    if (program === "xcrun") return { status: ticket, output: "" };
    if (argv[0] === "--check-signature") return { status: 0, output: chain };
    for (const name of ["OSRA-component.pkg", "Resources", ...more]) fs.mkdirSync(path.join(argv[2], name), { recursive: true });
    fs.writeFileSync(path.join(argv[2], "Distribution"), "");
    fs.writeFileSync(path.join(argv[2], "OSRA-component.pkg", "PackageInfo"),
      '<?xml version="1.0"?>\n<pkg-info overwrite-permissions="true" format-version="2" identifier="com.osratech.agent.pkg" version="0.2.0.2">');
    return { status: 0, output: "" };
  };
  const argv = ["--platform", "macos", "--package", file, "--output", output];
  inspect(argv, mac);
  const facts = JSON.parse(fs.readFileSync(output, "utf8"));
  assert.deepEqual(facts, {
    platform: "macos", signer: TEAM, identifier: "com.osratech.agent.pkg", packageVersion: "0.2.0.2", size: 13,
    sha256: createHash("sha256").update("package bytes").digest("hex"),
  });
  // Mutant: the ticket not asked for; our team found inside a stranger's company name.
  ticket = 1;
  assert.throws(() => inspect(argv, mac), /ticket/);
  ticket = 0;
  // Mutant: a second package beside ours that nobody looks at.
  more = ["other.pkg"];
  assert.throws(() => inspect(argv, mac), /something else/);
  more = [];
  chain = chain.replace(`Name (${TEAM})`, `Name (${TEAM}) (ZZZZZ99999)`);
  assert.equal(inspect(argv, mac).signer, "ZZZZZ99999");
  chain = "Status: no signature";
  assert.throws(() => inspect(argv, mac), /no Developer ID signature/);

  const windows = (program, __, env) => {
    // Mutant: whatever stands first in PATH.
    assert.match(program, /^[A-Z]:\\.+\\System32\\WindowsPowerShell\\v1\.0\\powershell\.exe$/i);
    assert.equal(env.OSRA_PACKAGE, file);
    // Mutant: reading both outputs as one. PowerShell writes its progress to the second one, also when all went well.
    const stdout = '{"signer":"Some Company","identifier":"OSRA Kids","packageVersion":"0.2.0"}\r\n';
    return { status: 0, stdout, output: `${stdout}#< CLIXML\r\n<Objs Version="1.1.0.1"></Objs>` };
  };
  assert.equal(inspect(argv.with(1, "windows"), windows).signer, "Some Company");
  assert.throws(() => inspect(argv.with(1, "windows"), () => ({ status: 3, output: "" })), /no valid signature/);
});
