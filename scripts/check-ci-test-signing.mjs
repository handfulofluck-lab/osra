import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test, { after } from "node:test";

const ROOT = process.cwd();
const HELPER = "scripts/ci-test-signing.sh";
const DIGEST = "a".repeat(64);
const TEST_TEMP = fs.mkdtempSync(path.join(os.tmpdir(), "osra-ci-signing-tests-"));
after(() => fs.rmSync(TEST_TEMP, { recursive: true, force: true }));
const ENV_NAMES = [
  "OSRA_CI_TEST_KEYSTORE_B64",
  "OSRA_CI_TEST_KEYSTORE_PASSWORD",
  "OSRA_CI_TEST_KEY_ALIAS",
  "OSRA_CI_TEST_KEY_PASSWORD",
];

function scratch() {
  return fs.mkdtempSync(path.join(TEST_TEMP, "case-"));
}

function mainEnv(temp) {
  return {
    PATH: process.env.PATH,
    GITHUB_REF: "refs/heads/main",
    RUNNER_TEMP: temp,
    OSRA_CI_TEST_KEYSTORE_B64: Buffer.from("synthetic-not-a-key").toString("base64"),
    OSRA_CI_TEST_KEYSTORE_PASSWORD: "synthetic-placeholder",
    OSRA_CI_TEST_KEY_ALIAS: "synthetic-alias",
    OSRA_CI_TEST_KEY_PASSWORD: "synthetic-placeholder",
    OSRA_CI_TEST_CERT_SHA256: DIGEST,
  };
}

function run(args, env) {
  return spawnSync("bash", args, { cwd: ROOT, env, encoding: "utf8" });
}

function output(result) {
  return `${result.stdout ?? ""}${result.stderr ?? ""}`;
}

function before(text, first, second, message) {
  const a = text.indexOf(first);
  const b = text.indexOf(second);
  assert.ok(a >= 0 && b > a, `${message}: missing or reversed (${first} / ${second})`);
}

test("a pull request keeps the random debug signer without any protected input", () => {
  const temp = scratch();
  const env = mainEnv(temp);
  env.GITHUB_REF = "refs/pull/1418/merge";
  const result = run(["-c", `source ${HELPER}`], env);
  assert.equal(result.status, 0, output(result));
  assert.match(output(result), /ordinary debug signer/);
  assert.equal(fs.readdirSync(temp).length, 0);
});

test("main materialises all four values in runner temp, without logging them, and cleans up", () => {
  const temp = scratch();
  const result = run([
    "-c",
    `source ${HELPER}; [[ -f "$OSRA_CI_TEST_KEYSTORE" ]]; [[ "$OSRA_CI_TEST_KEYSTORE" == "$RUNNER_TEMP/"* ]]`,
  ], mainEnv(temp));
  assert.equal(result.status, 0, output(result));
  assert.doesNotMatch(output(result), /synthetic-placeholder|synthetic-not-a-key|c3ludGhldGlj/);
  assert.equal(fs.readdirSync(temp).filter((name) => name.endsWith(".p12")).length, 0);
});

test("main refuses every incomplete four-value configuration by variable name only", () => {
  for (const missing of ENV_NAMES) {
    const temp = scratch();
    const env = mainEnv(temp);
    delete env[missing];
    const result = run(["-c", `source ${HELPER}`], env);
    assert.notEqual(result.status, 0, missing);
    assert.match(output(result), new RegExp(missing));
    assert.doesNotMatch(output(result), /synthetic-placeholder|synthetic-not-a-key/);
    assert.equal(fs.readdirSync(temp).length, 0);
  }
});

test("main refuses a missing or malformed public fingerprint before decoding", () => {
  for (const value of [undefined, "not-a-digest"]) {
    const temp = scratch();
    const env = mainEnv(temp);
    if (value === undefined) delete env.OSRA_CI_TEST_CERT_SHA256;
    else env.OSRA_CI_TEST_CERT_SHA256 = value;
    const result = run(["-c", `source ${HELPER}`], env);
    assert.notEqual(result.status, 0);
    assert.match(output(result), /OSRA_CI_TEST_CERT_SHA256/);
    assert.equal(fs.readdirSync(temp).length, 0);
  }
});

test("fingerprint verification does not require a protected fingerprint on a pull request", () => {
  const temp = scratch();
  const env = mainEnv(temp);
  env.GITHUB_REF = "refs/pull/1418/merge";
  delete env.OSRA_CI_TEST_CERT_SHA256;
  const result = run([HELPER, "--verify"], env);
  assert.equal(result.status, 0, output(result));
  assert.match(output(result), /ordinary debug signer/);
});

function signerFixture(temp, digest) {
  const signer = path.join(temp, "fake-apksigner");
  fs.writeFileSync(signer, `#!/usr/bin/env bash
[[ "$1" == verify && "$2" == --print-certs && -f "$3" ]] || exit 9
printf '%s\\n' "$3" >> "$CALL_LOG"
printf 'Signer #1 certificate SHA-256 digest: %s\\n' '${digest}'
`);
  fs.chmodSync(signer, 0o755);
  const calls = path.join(temp, "calls");
  const apks = ["play.apk", "full.apk"].map((name) => {
    const file = path.join(temp, name);
    fs.writeFileSync(file, "synthetic-apk");
    return file;
  });
  return { signer, calls, apks };
}

test("fingerprint verification checks every real APK argument and rejects the wrong signer", () => {
  const temp = scratch();
  const { signer, calls, apks } = signerFixture(temp, "b".repeat(64));
  const env = { ...mainEnv(temp), APKSIGNER: signer, CALL_LOG: calls };
  const result = run([HELPER, "--verify", ...apks], env);
  assert.notEqual(result.status, 0);
  assert.match(output(result), /does not match/);
  assert.deepEqual(fs.readFileSync(calls, "utf8").trim().split(/\r?\n/), apks.slice(0, 1));
});

test("fingerprint verification accepts the expected signer for both APKs", () => {
  const temp = scratch();
  const { signer, calls, apks } = signerFixture(temp, DIGEST);
  const env = { ...mainEnv(temp), APKSIGNER: signer, CALL_LOG: calls };
  const result = run([HELPER, "--verify", ...apks], env);
  assert.equal(result.status, 0, output(result));
  assert.deepEqual(fs.readFileSync(calls, "utf8").trim().split(/\r?\n/), apks);
  assert.match(output(result), /2 debug APK signer\(s\) verified/);
});

test("fingerprint verification reads the SDK-range signer label newer apksigner prints", () => {
  const temp = scratch();
  const signer = path.join(temp, "fake-apksigner");
  fs.writeFileSync(signer, `#!/usr/bin/env bash
printf 'Signer (minSdkVersion=24, maxSdkVersion=2147483647) certificate DN: CN=OSRA CI test\\n'
printf 'Signer (minSdkVersion=24, maxSdkVersion=2147483647) certificate SHA-256 digest: %s\\n' '${DIGEST}'
`);
  fs.chmodSync(signer, 0o755);
  const apk = path.join(temp, "debug.apk");
  fs.writeFileSync(apk, "synthetic-apk");
  const result = run([HELPER, "--verify", apk], { ...mainEnv(temp), APKSIGNER: signer });
  assert.equal(result.status, 0, output(result));
  assert.match(output(result), /1 debug APK signer\(s\) verified/);
});

for (const [label, line] of [
  ["Build Tools 37 V2", "V2 Signer: certificate SHA-256 digest:"],
  ["Build Tools 35 legacy", "Signer #1 certificate SHA-256 digest:"],
]) {
  for (const [digest, ok] of [[DIGEST, true], ["c".repeat(64), false]]) {
    test(`fingerprint verification with the ${label} heading ${ok ? "accepts the expected" : "rejects a wrong"} signer`, () => {
      const temp = scratch();
      const signer = path.join(temp, "fake-apksigner");
      fs.writeFileSync(signer, `#!/usr/bin/env bash
printf 'Verifies\\n'
printf '%s %s\\n' '${line}' '${digest}'
`);
      fs.chmodSync(signer, 0o755);
      const apk = path.join(temp, "debug.apk");
      fs.writeFileSync(apk, "synthetic-apk");
      const result = run([HELPER, "--verify", apk], { ...mainEnv(temp), APKSIGNER: signer });
      if (ok) {
        assert.equal(result.status, 0, output(result));
      } else {
        assert.notEqual(result.status, 0);
        assert.match(output(result), /does not match/);
      }
    });
  }
}

test("fingerprint verification fails when apksigner itself rejects the APK, even if it printed a matching digest", () => {
  const temp = scratch();
  const signer = path.join(temp, "fake-apksigner");
  fs.writeFileSync(signer, `#!/usr/bin/env bash
printf 'V2 Signer: certificate SHA-256 digest: %s\\n' '${DIGEST}'
echo 'DOES NOT VERIFY' >&2
exit 1
`);
  fs.chmodSync(signer, 0o755);
  const apk = path.join(temp, "debug.apk");
  fs.writeFileSync(apk, "synthetic-apk");
  const result = run([HELPER, "--verify", apk], { ...mainEnv(temp), APKSIGNER: signer });
  assert.notEqual(result.status, 0);
  assert.match(output(result), /apksigner could not verify/);
});

const STAGING_HELPERS = ["scripts/build-child-staging-apk.sh", "scripts/build-parent-staging-apk.sh"];
for (const helper of STAGING_HELPERS) {
  test(`${helper} matches the exact digest under V2, legacy and SDK-range headings only`, () => {
    const src = fs.readFileSync(helper, "utf8");
    assert.doesNotMatch(src, /grep -Fxi "Signer #1/);
    const fn = src.match(/^signer_log_has_digest\(\) \{\n[\s\S]*?^\}$/m);
    assert.ok(fn, "signer_log_has_digest missing");
    const temp = scratch();
    const cases = [
      ["V2 Signer: certificate SHA-256 digest: " + DIGEST.toUpperCase(), true],
      ["Signer #1 certificate SHA-256 digest: " + DIGEST, true],
      ["Signer (minSdkVersion=24, maxSdkVersion=2147483647) certificate SHA-256 digest: " + DIGEST, true],
      ["V2 Signer: certificate SHA-256 digest: " + "d".repeat(64), false],
      ["Signer #2 certificate SHA-256 digest: " + DIGEST, false],
      ["V2 Signer: public key SHA-256 digest: " + DIGEST, false],
    ];
    for (const [line, ok] of cases) {
      const log = path.join(temp, "signer.log");
      fs.writeFileSync(log, "Verifies\n" + line + "\n");
      const script = path.join(temp, "probe.sh");
      fs.writeFileSync(script, `set -euo pipefail\n${fn[0]}\nsigner_log_has_digest "$1" "$2"\n`);
      const result = spawnSync("bash", [script, log, DIGEST], { encoding: "utf8" });
      assert.equal(result.status === 0, ok, `${line}: ${result.stderr}`);
    }
  });
}

test("fingerprint verification finds apksigner under ANDROID_SDK_ROOT when ANDROID_HOME is empty", () => {
  const temp = scratch();
  const { signer, calls, apks } = signerFixture(temp, DIGEST);
  const tools = path.join(temp, "sdk", "build-tools", "35.0.0");
  fs.mkdirSync(tools, { recursive: true });
  fs.copyFileSync(signer, path.join(tools, "apksigner"));
  fs.chmodSync(path.join(tools, "apksigner"), 0o755);
  const env = { ...mainEnv(temp), ANDROID_HOME: "", ANDROID_SDK_ROOT: path.join(temp, "sdk"), CALL_LOG: calls };
  delete env.APKSIGNER;
  const result = run([HELPER, "--verify", ...apks], env);
  assert.equal(result.status, 0, output(result));
  assert.match(output(result), /2 debug APK signer\(s\) verified/);
});

function debugBlock(text) {
  const match = text.match(/^        debug \{\n([\s\S]*?)^        \}$/m);
  assert.ok(match, "debug build type missing");
  return match[1];
}

for (const [app, file] of [
  ["child", "apps/child-android/app/build.gradle.kts"],
  ["parent", "apps/parent-app/android/app/build.gradle.kts"],
]) {
  test(`${app} Gradle uses the CI key for debug only and rejects partial input`, () => {
    const gradle = fs.readFileSync(file, "utf8");
    assert.match(gradle, /val hasCiTestKey =/);
    assert.match(gradle, /if \(anyCiTestEnv && !hasCiTestKey\)/);
    assert.match(gradle, /create\("ciTest"\)/);
    assert.match(debugBlock(gradle), /signingConfig = if \(hasCiTestKey\) signingConfigs\.getByName\("ciTest"\) else signingConfigs\.getByName\("debug"\)/);
    const release = gradle.match(/^        release \{\n([\s\S]*?)^        \}$/m);
    assert.ok(release, "release build type missing");
    assert.doesNotMatch(release[1], /ciTest|CI_TEST/);
  });
}

for (const [app, file, job] of [
  ["child", ".github/workflows/child-android.yml", "child-android"],
  ["parent", ".github/workflows/parent-app.yml", "parent-app"],
]) {
  test(`${app} workflow scopes the environment to main and verifies before upload`, () => {
    const workflow = fs.readFileSync(file, "utf8");
    assert.match(workflow, /environment: \$\{\{ github\.ref == 'refs\/heads\/main' && 'ci-test' \|\| null \}\}/);
    for (const name of [...ENV_NAMES, "OSRA_CI_TEST_CERT_SHA256"]) {
      assert.match(workflow, new RegExp(`${name}: \\$\\{\\{ (?:secrets|vars)\\.${name} \\}\\}`));
    }
    // Order counts inside the build job only: another job may upload something else earlier in the file.
    const build = workflowJob(workflow, job);
    before(build, `source ../../${HELPER}`, "- uses: actions/upload-artifact@v4", "materialisation is not in the build step");
    before(build, `${HELPER} --verify`, "- uses: actions/upload-artifact@v4", "fingerprint is not checked before artifacts");
    assert.ok(workflow.includes(`      - "${HELPER}"`), `${app} push path filter does not cover the helper`);
    assert.ok(workflow.includes(`      - "scripts/check-ci-test-signing.mjs"`), `${app} push path filter does not cover its test`);
  });
}

test("child verification covers Play and Full; parent builds and uploads a debug test APK", () => {
  const child = fs.readFileSync(".github/workflows/child-android.yml", "utf8");
  assert.match(child, /--verify[\s\S]*app\/build\/outputs\/apk\/play\/debug\/app-play-debug\.apk[\s\S]*app\/build\/outputs\/apk\/full\/debug\/app-full-debug\.apk/);
  const parent = fs.readFileSync(".github/workflows/parent-app.yml", "utf8");
  before(parent, "source ../../scripts/ci-test-signing.sh", "flutter build appbundle --release", "parent key is not scoped to its build");
  assert.match(parent, /flutter build apk --debug/);
  assert.match(parent, /--verify build\/app\/outputs\/flutter-apk\/app-debug\.apk/);
  assert.match(parent, /name: parent-app-debug-apk/);
});

test("tester debug APKs name their server choice, summaries explain it, and release APKs stay out", () => {
  const child = fs.readFileSync(".github/workflows/child-android.yml", "utf8");
  const artifacts = child.split("name: child-android-apks")[1].split("retention-days")[0];
  assert.match(artifacts, /osra-child-\$\{\{ github\.run_number \}\}-play-debug-no-built-in-server\.apk/);
  assert.match(artifacts, /osra-child-\$\{\{ github\.run_number \}\}-full-debug-no-built-in-server\.apk/);
  assert.doesNotMatch(artifacts, /\/release\//);
  assert.match(child, /GITHUB_STEP_SUMMARY/);

  const parent = fs.readFileSync(".github/workflows/parent-app.yml", "utf8");
  assert.match(parent, /osra-parent-\$\{\{ github\.run_number \}\}-debug-no-built-in-server\.apk/);
  assert.match(parent, /GITHUB_STEP_SUMMARY/);
});

test("workflow helper is executable in the Git index, not only through bash", () => {
  // Mutant: mode 100644 passes the bash-driven tests but fails direct workflow invocation with exit 126.
  const result = spawnSync("git", ["ls-files", "--stage", HELPER], { cwd: ROOT, encoding: "utf8" });
  assert.equal(result.status, 0, output(result));
  assert.match(result.stdout.trim(), /^100755 [0-9a-f]{40} 0\tscripts\/ci-test-signing\.sh$/);
});

test("staging APK is re-signed with the CI-test key without logging passwords or changing fullRelease", () => {
  const script = fs.readFileSync("scripts/build-child-staging-apk.sh", "utf8");
  assert.match(script, /STAGING_APK_OUT/);
  assert.match(script, /sign[\s\S]*--ks "\$OSRA_CI_TEST_KEYSTORE"/);
  assert.match(script, /--ks-pass env:OSRA_CI_TEST_KEYSTORE_PASSWORD/);
  assert.match(script, /--key-pass env:OSRA_CI_TEST_KEY_PASSWORD/);
  assert.match(script, /OSRA_CI_TEST_CERT_SHA256/);
  assert.doesNotMatch(script, /--ks-pass pass:|--key-pass pass:/);
  const gradle = fs.readFileSync("apps/child-android/app/build.gradle.kts", "utf8");
  assert.doesNotMatch(gradle, /buildTypes \{\n(?:.|\n)*?staging \{/);
});

function workflowJob(workflow, name) {
  const match = workflow.match(new RegExp(`^  ${name}:\\n`, "m"));
  assert.ok(match, `${name} job is missing`);
  const rest = workflow.slice(match.index + match[0].length);
  const next = rest.search(/^  [a-z][a-z0-9-]*:\n/m);
  return next === -1 ? rest : rest.slice(0, next);
}

test("empty manual versionCode runs the Android suite and skips staging promotion", () => {
  // Mutant: require a version or skip the suite on every manual dispatch.
  const workflow = fs.readFileSync(".github/workflows/child-android.yml", "utf8");
  assert.match(workflow, /^  workflow_dispatch:\n    inputs:\n      version_code:\n(?:        [^\n]+\n)*        required: false\n        default: ""\n/m);
  const child = workflowJob(workflow, "child-android");
  const promote = workflowJob(workflow, "promote-staging");
  assert.match(child, /^    if: needs\.plan\.outputs\.full == 'true' && \(github\.event_name != 'workflow_dispatch' \|\| \(inputs\.version_code == '' && inputs\.update_test_commit == '' && inputs\.e06_mode == '' && !inputs\.emulator_only\)\)$/m);
  assert.match(promote, /^    if: github\.ref == 'refs\/heads\/main' && github\.event_name == 'workflow_dispatch' && inputs\.version_code != '' && needs\.publish-hold\.outputs\.active == 'false'$/m);
});

test("an emulator-only run is by hand, off by default, marked, and can't cancel a full run", () => {
  const workflow = fs.readFileSync(".github/workflows/child-android.yml", "utf8");
  // Mutant: default true would turn every manual full run into an emulator-only one.
  assert.match(workflow, /^      emulator_only:\n(?:        [^\n]+\n)*        default: false\n        type: boolean\n/m);
  // Mutant: skip the emulator job too, and the run is green without a single test.
  const emulator = workflowJob(workflow, "child-android-emulator");
  assert.match(emulator, /^    if: needs\.plan\.outputs\.full == 'true' && \(github\.event_name != 'workflow_dispatch' \|\| \(inputs\.version_code == '' && inputs\.update_test_commit == ''\)\)$/m);
  // Mutant: share the full run's group, and a series cancels a full run on the same branch.
  assert.match(workflow, /^  group: child-android-.*github\.event_name == 'workflow_dispatch' && \(inputs\.emulator_only \|\| inputs\.e06_mode != ''\) && '-emulator-only' \|\| '' \}\}$/m);
  // Mutant: name every run by hand "(full)", and a series would pass for the full run before a merge.
  assert.match(workflow, /^run-name: \$\{\{ github\.event_name == 'workflow_dispatch' && inputs\.version_code == '' && \(inputs\.update_test_commit != '' && 'Self-update test, not a full run' \|\| \(inputs\.emulator_only \|\| inputs\.e06_mode != ''\) && format\('Emulator only, not a full run \(\{0\}\)', github\.ref_name\) \|\| 'Child Android \(full\)'\) \|\| '' \}\}$/m);
});

test("rolling publication is a main push job and stable promotion is a main dispatch job", () => {
  // Mutant: inline publication or job-level write permission on child-android gives PRs release authority.
  const workflow = fs.readFileSync(".github/workflows/child-android.yml", "utf8");
  const child = workflowJob(workflow, "child-android");
  const publish = workflowJob(workflow, "publish-staging");
  const promote = workflowJob(workflow, "promote-staging");
  assert.match(workflow, /^permissions:\s*\n  contents: read/m);
  assert.match(publish, /^    needs: \[child-android, publish-hold, update-test-gate\]$/m);
  // The whole condition, with the one manual way past the hold, is run row by row in check-child-update-test.mjs.
  assert.match(publish, /github\.ref == 'refs\/heads\/main' && \(\(github\.event_name == 'push' && needs\.child-android\.result == 'success' && needs\.publish-hold\.outputs\.active == 'false'\) \|\|/);
  assert.match(promote, /^    needs: publish-hold$/m);
  assert.match(publish, /environment: ci-test/);
  assert.match(publish, /permissions:\s*\n\s*contents: write/);
  assert.doesNotMatch(child, /contents: write|name: Publish rolling staging test update/);
  assert.equal([...workflow.matchAll(/contents: write/g)].length, 2);
  // Mutants: drop the ref restriction, replace dispatch with push, or run Gradle on promotion.
  assert.match(promote, /if: github\.ref == 'refs\/heads\/main' && github\.event_name == 'workflow_dispatch' && inputs\.version_code != ''/);
  assert.match(promote, /environment: ci-test/);
  assert.match(promote, /permissions:\s*\n\s*contents: write/);
  assert.doesNotMatch(promote, /(?:gradle|assembleFull|GH_TOKEN.+\n.+gh release upload)/i);
  assert.match(promote, /gh release download staging-child-test/);
  assert.match(promote, /staging-update-manifest\.mjs promote "\$VERSION_CODE"/);
  assert.match(publish, /OSRA_STAGING_MANIFEST_ED25519_PEM: \$\{\{ secrets\.OSRA_STAGING_MANIFEST_ED25519_PEM \}\}/);
  assert.match(publish, /GH_TOKEN: \$\{\{ secrets\.GITHUB_TOKEN \}\}/);
  assert.match(publish, /latest\.json\.sig/);
  const publicationStep = publish.split("- name: Publish rolling staging test update")[1].split("      - name:")[0];
  // Mutant: give the automatic push path the stable asset URL.
  assert.match(publicationStep, /--url "https:\/\/github\.com\/handfulofluck-lab\/osra\/releases\/download\/staging-child-test\/osra-child-full-staging-test\.apk"/);
  assert.doesNotMatch(publicationStep, /staging-child-latest/);
  assert.match(publicationStep, /OSRA_FULL_UPDATE_STAGING_KEY: \$\{\{ vars\.OSRA_FULL_UPDATE_STAGING_KEY \}\}/);
  assert.doesNotMatch(publish, /github\.run_started_at/);
  assert.ok(publicationStep.includes("RELEASED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)"));
});

test("the publish hold file stops both publication and promotion, and holds nothing once it is gone", () => {
  // Mutants: invert the file test, drop one output line, or let a missing answer publish (`!= 'true'`).
  const workflow = fs.readFileSync(".github/workflows/child-android.yml", "utf8");
  const hold = workflowJob(workflow, "publish-hold");
  assert.match(hold, /^    if: github\.ref == 'refs\/heads\/main'$/m);
  assert.match(hold, /active: \$\{\{ steps\.hold\.outputs\.active \}\}/);
  assert.doesNotMatch(hold, /secrets\.|environment:|contents: write/);
  assert.equal([...workflow.matchAll(/- "\.github\/child-android-publish-hold"/g)].length, 2, "lifting the hold must run the workflow");
  const script = hold.split("- id: hold\n")[1].split("        run: |\n")[1].replace(/^          /gm, "");
  const answer = (held) => {
    const temp = scratch();
    fs.mkdirSync(path.join(temp, ".github"));
    if (held) fs.writeFileSync(path.join(temp, ".github/child-android-publish-hold"), "");
    const file = path.join(temp, "output");
    const result = spawnSync("bash", ["-e", "-c", script], { cwd: temp, env: { ...process.env, GITHUB_OUTPUT: file }, encoding: "utf8" });
    assert.equal(result.status, 0, output(result));
    return fs.readFileSync(file, "utf8");
  };
  assert.equal(answer(true), "active=true\n");
  assert.equal(answer(false), "active=false\n");
});

// The first real step of a job: comments in front of it left out, cut off where the next step starts.
const firstStep = (job) => job.split("    steps:\n")[1].replace(/^(?: *#[^\n]*\n|\n)+/, "").split(/^(?=      - )/m)[0];
const assertRefusalComesFirst = (workflow) => {
  const first = firstStep(workflowJob(workflow, "publish-hold"));
  assert.ok(first.startsWith("      - name: Refuse a version together with an emulator series\n"), "the refusal is the first step");
  // Nothing but these three keys: an `if`, `shell` or `continue-on-error` could pass it over.
  assert.deepEqual([...first.matchAll(/^(?:      - |        )([\w-]+):/gm)].map((key) => key[1]), ["name", "env", "run"]);
  return first;
};

test("a version together with an emulator series is refused before anything is promoted", () => {
  const workflow = fs.readFileSync(".github/workflows/child-android.yml", "utf8");
  const hold = workflowJob(workflow, "publish-hold");
  // Mutants: take one input out, or let promotion run without this job.
  const first = assertRefusalComesFirst(workflow);
  // Codex's two mutants: a condition that skips the step, and another step in front of it.
  const start = "      - name: Refuse a version together with an emulator series\n";
  assert.equal(workflow.split(start).length, 2);
  for (const altered of [`${start}        if: false\n`, `      - name: Something else\n        run: echo first\n${start}`]) {
    assert.throws(() => assertRefusalComesFirst(workflow.replace(start, () => altered)), assert.AssertionError);
  }
  for (const [name, input] of [["VERSION_CODE", "version_code"], ["EMULATOR_ONLY", "emulator_only"], ["E06_MODE", "e06_mode"]]) {
    assert.ok(first.includes(`          ${name}: \${{ inputs.${input} }}\n`), name);
  }
  assert.match(workflowJob(workflow, "promote-staging"), /^    needs: publish-hold$/m);
  assert.doesNotMatch(hold, /continue-on-error/);
  assert.doesNotMatch(workflowJob(workflow, "promote-staging"), /always\(\)|!cancelled\(\)|failure\(\)/);
  const script = first.split("        run: |\n")[1].replace(/^          /gm, "");
  const status = (VERSION_CODE, EMULATOR_ONLY, E06_MODE) =>
    spawnSync("bash", ["-e", "-c", script], { env: { PATH: process.env.PATH, VERSION_CODE, EMULATOR_ONLY, E06_MODE }, encoding: "utf8" }).status;
  assert.equal(status("2508", "true", ""), 1, "a version and emulator_only");
  assert.equal(status("2508", "false", "swipes100"), 1, "a version and an E06 mode");
  assert.equal(status("2508", "true", "swipes100"), 1, "all three");
  assert.equal(status("2508", "false", ""), 0, "a version alone promotes as before");
  assert.equal(status("", "true", "swipes100"), 0, "a series alone");
  assert.equal(status("", "", ""), 0, "a push has no inputs");
});

test("the publish hold also stops a manual Google Play upload of the child app, before anything is fetched or sent", () => {
  // Mutants: move the step below the download, drop one of its three conditions, or allow other branches.
  const workflow = fs.readFileSync(".github/workflows/play-upload.yml", "utf8");
  assert.match(workflow, /^    if: github\.ref == 'refs\/heads\/main'$/m);
  before(workflow, "- name: Refuse the child app while its publish hold is on", "- name: Download the bundle", "the hold is checked too late");
  const step = workflow.split("- name: Refuse the child app while its publish hold is on")[1].split("      - name:")[0];
  const script = step.split("        run: |\n")[1].replace(/^          /gm, "");
  const status = (app, mode, held) => {
    const temp = scratch();
    fs.mkdirSync(path.join(temp, ".github"));
    if (held) fs.writeFileSync(path.join(temp, ".github/child-android-publish-hold"), "");
    return spawnSync("bash", ["-e", "-c", script], { cwd: temp, env: { ...process.env, APP: app, MODE: mode }, encoding: "utf8" }).status;
  };
  for (const mode of ["validate", "upload"]) {
    assert.equal(status("child", mode, true), 1, mode);
    assert.equal(status("child", mode, false), 0, mode);
    assert.equal(status("parent", mode, true), 0, mode);
  }
  assert.equal(status("child", "check", true), 0);
});

test("publication builds with real Firebase config and publishes the signer-checked exact APK", () => {
  // Mutant: synthetic config, an unchecked output, or a missing logged hash publishes bytes the verifier did not approve.
  const workflow = fs.readFileSync(".github/workflows/child-android.yml", "utf8");
  const publish = workflowJob(workflow, "publish-staging");
  assert.doesNotMatch(publish, /env:\s*\n\s*STAGING_APK_OUT: \$\{\{ runner\.temp \}\}/);
  before(
    publish,
    'echo "STAGING_APK_OUT=$RUNNER_TEMP/staging-child-test/osra-child-full-staging-test.apk" >> "$GITHUB_ENV"',
    "- name: Materialise real staging Firebase config",
    "runner.temp is not available in job-level env; set the output path through GITHUB_ENV before the build",
  );
  assert.match(publish, /GOOGLE_SERVICES_B64: \$\{\{ secrets\.CHILD_GOOGLE_SERVICES_JSON_B64 \}\}/);
  assert.match(publish, /if \[ -z "\$GOOGLE_SERVICES_B64" \][\s\S]*?exit 1/);
  assert.doesNotMatch(publish, /CI_SYNTHETIC|osra-synthetic-child|synthetic-api-key/);
  for (const expected of [
    'OSRA_FULL_KEYSTORE="$OSRA_CI_TEST_KEYSTORE"',
    'OSRA_FULL_KEYSTORE_PASSWORD="$OSRA_CI_TEST_KEYSTORE_PASSWORD"',
    'OSRA_FULL_KEY_ALIAS="$OSRA_CI_TEST_KEY_ALIAS"',
    'OSRA_FULL_KEY_PASSWORD="$OSRA_CI_TEST_KEY_PASSWORD"',
    'OSRA_EXPECTED_SIGNER_SHA256="$OSRA_CI_TEST_CERT_SHA256"',
  ]) {
    assert.ok(publish.includes(expected), `real staging signer wiring is missing ${expected}`);
  }
  assert.match(publish, /sha256sum "\$STAGING_APK_OUT"/);
  assert.match(publish, /--expected-sha256 "\$APK_SHA256"/);
  before(
    publish,
    'ci-test-signing.sh --verify "$STAGING_APK_OUT"',
    "- name: Publish rolling staging test update",
    "the exact output APK is not signer-checked before publication",
  );
});

test("synthetic staging proof cannot publish or re-sign from the ordinary child job", () => {
  // Mutant: restore main-only STAGING_APK_OUT in the synthetic child job and synthetic Firebase reaches the release.
  const workflow = fs.readFileSync(".github/workflows/child-android.yml", "utf8");
  const child = workflowJob(workflow, "child-android");
  const publish = workflowJob(workflow, "publish-staging");
  assert.match(child, /Prepare synthetic staging Firebase config/);
  assert.match(child, /CI_SYNTHETIC: "1"/);
  assert.doesNotMatch(child, /STAGING_APK_OUT:|name: Publish rolling staging test update/);
  assert.doesNotMatch(publish, /Prepare synthetic staging Firebase config|CI_SYNTHETIC|osra-synthetic-child/);
  assert.ok(workflow.includes(`      - "scripts/staging-update-manifest.mjs"`));
  assert.ok(workflow.includes(`      - "scripts/check-staging-update-manifest.mjs"`));
});

test("updater staging inputs are confined to the staging proof and real publish build, not production", () => {
  // Mutant: removing one value from either job must fail that job independently, not pass on the other job's copy.
  const workflow = fs.readFileSync(".github/workflows/child-android.yml", "utf8");
  const child = workflowJob(workflow, "child-android");
  const publish = workflowJob(workflow, "publish-staging");
  const synthetic = child.split("- name: Prove staging Child Full APK")[1];
  const real = publish.split("- name: Build and signer-check staging Child Full APK")[1].split("- name: Verify exact staging APK signer")[0];
  for (const expected of [
    "OSRA_FULL_UPDATE_CHANNEL: staging",
    "OSRA_FULL_UPDATE_STAGING_KEY_ID: s1",
    "OSRA_FULL_UPDATE_STAGING_KEY: ${{ vars.OSRA_FULL_UPDATE_STAGING_KEY }}",
    "OSRA_FULL_UPDATE_STAGING_RELEASE: https://github.com/handfulofluck-lab/osra/releases/download/staging-child-latest",
    "OSRA_FULL_UPDATE_STAGING_ASSET_HOST: release-assets.githubusercontent.com",
  ]) {
    assert.ok(synthetic.includes(expected), `synthetic staging proof is missing ${expected}`);
    assert.ok(real.includes(expected), `real publish build is missing ${expected}`);
  }
  const production = child.split("- name: Unit tests & build")[1].split("- name: Debug APKs")[0];
  assert.doesNotMatch(production, /OSRA_FULL_UPDATE_(?:CHANNEL|STAGING)/);
});

test("signing helper avoids bash-4-only case expansions and stays portable to macOS bash 3.2 (#1500)", () => {
  // Mutant: restore `${OSRA_CI_TEST_CERT_SHA256,,}` or `${actual,,}` in scripts/ci-test-signing.sh ->
  // fails both this portability guard and `--verify` under macOS system bash 3.2.
  const helper = fs.readFileSync(HELPER, "utf8");
  assert.doesNotMatch(
    helper,
    /\$\{[A-Za-z_][A-Za-z0-9_]*(?:,,|\^\^|,|\^)\}/,
    "scripts/ci-test-signing.sh must not use bash-4-only case-modification parameter expansion",
  );
  // Behavioral mixed-case parity: uppercase expected digest matches lowercase apksigner digest and vice versa,
  // while a mismatched digest still fails closed.
  const upperDigest = "A".repeat(64);
  const lowerDigest = "a".repeat(64);
  {
    const temp = scratch();
    const { signer, calls, apks } = signerFixture(temp, lowerDigest);
    const env = { ...mainEnv(temp), APKSIGNER: signer, CALL_LOG: calls, OSRA_CI_TEST_CERT_SHA256: upperDigest };
    const result = run([HELPER, "--verify", ...apks], env);
    assert.equal(result.status, 0, output(result));
  }
  {
    const temp = scratch();
    const { signer, calls, apks } = signerFixture(temp, upperDigest);
    const env = { ...mainEnv(temp), APKSIGNER: signer, CALL_LOG: calls, OSRA_CI_TEST_CERT_SHA256: lowerDigest };
    const result = run([HELPER, "--verify", ...apks], env);
    assert.equal(result.status, 0, output(result));
  }
  {
    const temp = scratch();
    const { signer, calls, apks } = signerFixture(temp, "B".repeat(64));
    const env = { ...mainEnv(temp), APKSIGNER: signer, CALL_LOG: calls, OSRA_CI_TEST_CERT_SHA256: upperDigest };
    const result = run([HELPER, "--verify", ...apks], env);
    assert.notEqual(result.status, 0, "wrong uppercase digest must still fail closed");
  }
});
