#!/usr/bin/env node
/**
 * Full or short? The first job of the four long test workflows asks this (osra#2100 8180739817, step C).
 *
 * FULL, with every job as before: a push to main, the weekly run, every run started by hand, a pull request from a
 * fork (nobody can start a run by hand there), and a pull request that changes anything these tests depend on besides
 * ordinary source, test and text files. That means the workflow itself, a script it calls, Gradle, signing, manifests,
 * packages, installers, variants, project files. What this file doesn't know is full, and so is a change it can't read.
 * SHORT: any other push to a pull request. Only the quick checks run. The long jobs are skipped, and a skipped job
 * never counts: scripts/full-test-gate.mjs wants a full run of the head that is merged.
 *
 * `reached` answers the older question for the Mac jobs (#1620): does the change touch what they build? The pattern
 * is "paths" in scripts/full-test-jobs.json. A run started by hand compares its branch with main, as a pull request does.
 *
 * Usage: node scripts/full-or-short.mjs <workflow file name>     in a checkout with fetch-depth 2 (0 by hand)
 *        node scripts/full-or-short.mjs --selftest
 */
import { execFileSync } from "node:child_process";
import { appendFileSync, readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { covered, parsePaths } from "./check-ci-paths.mjs";

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");

/** Files whose change may wait for the full run before the merge. Everything else a workflow reads means full. */
export const ORDINARY = {
  "ios-ci.yml": [
    /^apps\/child-ios\/(MacAgent\/)?(App|Extensions|Sources|Tests|UITests|HostedTests|IntegrationTests|Host|FilterExtension|SystemExtension)\/.*\.(swift|strings|stringsdict|png|wav|md)$/,
    /^apps\/child-ios\/[^/]+\.md$/,
    /^apps\/parent-app\/ios\//, // only the identifier check reads it here, and that always runs
    /^services\/api\/src\/(routes\/devices|routes\/alerts|lib\/internalAuth)\.ts$/,
  ],
  "child-android.yml": [
    /^apps\/child-android\/app\/src\/(main|test|androidTest|testDebug|testFull)\/java\/.*\.(kt|java)$/,
    /^apps\/child-android\/app\/src\/main\/res\/((values|drawable|layout|color|anim|mipmap)[a-z0-9A-Z+-]*\/[^/]+\.(xml|png|webp)|font\/[^/]+\.ttf|raw\/[^/]+\.(wav|mp3|ogg))$/,
    /^apps\/child-android\/.*\.md$/,
  ],
  "agent-desktop.yml": [
    /^apps\/agent-desktop\/(Services|Resources|src|tests)\/.*\.(cs|resx)$/,
    /^apps\/agent-desktop\/.*\.md$/,
    /^apps\/child-android\/app\/src\/main\/java\/com\/familyshield\/agent\/security\/(PinLockout|TamperAlertWorker)\.kt$/,
  ],
  "parent-app.yml": [
    /^apps\/parent-app\/(lib|test)\/.*\.(dart|arb|png)$/,
    /^apps\/parent-app\/.*\.md$/,
    /^packages\/shared-types\/src\/.*\.ts$/,
    /^services\/api\/src\/routes\/alerts\.ts$/,
  ],
};

/**
 * Source that is always full, looked at before ORDINARY (Codex on #2545, 8186306004). By words in the file's name or
 * folders, so a new file about the same thing is full too: account access, which server an app talks to, and what decides
 * about variants, updates and installers. Lock, blocking and SOS are open for Ahmed: with them 69% of the long minutes
 * stay, without them 50% (changes on main, 15 to 29 December). Either way the full tests run before every merge. A word too many costs minutes, never a test.
 */
export const SENSITIVE = [
  /auth|login|sign_?(in|up|out)|session|password|passkey|mfa|recovery|two_?(step|factor)|pin(?![a-z])|pin_|Pin[A-Z]|pairing|token|credential|keychain|keystore/i,
  /manifest|flavou?r|variant|update|release|installer|entitlement|environment|(^|[/_])env|config|api_?base/i,
  /^apps\/parent-app\/lib\/api\/client\.dart$/, // reads API_BASE and carries the sign-in
];

/** `files` = what changed, or null when nobody could read it. `globs` = the workflow's own path list. */
export function fullOrShort({ workflow, event, fork, files, globs }) {
  if (event !== "pull_request") return { full: true, why: `${event}: always full` };
  if (fork) return { full: true, why: "a pull request from a fork: always full" };
  if (!files) return { full: true, why: "the change can't be read" };
  const ordinary = ORDINARY[workflow];
  if (!ordinary || !globs?.length) return { full: true, why: `no rule for ${workflow}` };
  const mine = files.filter((f) => covered(f, globs));
  if (!mine.length) return { full: true, why: "none of the changed files is known to this workflow" };
  // The old product name stands in every path and holds one of the words.
  const plain = (f) => f.replace(/family_?shield/gi, "");
  const special = mine.filter((f) => SENSITIVE.some((r) => r.test(plain(f))) || !ordinary.some((r) => r.test(f)));
  if (special.length) return { full: true, why: `more than ordinary source changed: ${special.slice(0, 5).join(", ")}${special.length > 5 ? ` and ${special.length - 5} more` : ""}` };
  return { full: false, why: `only ordinary source, test and text files changed (${mine.length})` };
}

/** Do the jobs behind `paths` have something to do? Unknown means yes. `wanted` = an input asks for them. */
export function reached({ event, branch, wanted, files, paths }) {
  if (!paths) return true;
  if (event !== "pull_request" && event !== "push" && (event !== "workflow_dispatch" || branch === "main" || wanted)) return true;
  return !files || files.some((f) => new RegExp(paths).test(f));
}

function changed({ event, before }) {
  const git = (...args) => execFileSync("git", ["-C", ROOT, ...args], { encoding: "utf8", maxBuffer: 1 << 28 }).trim();
  try {
    // The merge commit's first parent is the base it was joined with.
    const base = event === "pull_request" ? "HEAD^1" : event === "push" ? before : event === "workflow_dispatch" ? git("merge-base", "origin/main", "HEAD") : "";
    if (!base) return null;
    // Both names of a moved file: a file that leaves a place is a change there too.
    return git("diff", "--name-only", "--no-renames", "-z", base, "HEAD").split("\0").filter(Boolean);
  } catch { return null; }
}

function main(workflow) {
  const { EVENT: event = "", FORK = "", BEFORE: before = "", BRANCH: branch = "", WANTED = "" } = process.env;
  const text = readFileSync(join(ROOT, ".github/workflows", workflow), "utf8");
  const entry = JSON.parse(readFileSync(join(ROOT, "scripts/full-test-jobs.json"), "utf8"))[workflow];
  const files = changed({ event, before });
  const { full, why } = fullOrShort({ workflow, event, fork: FORK !== "false", files, globs: parsePaths(text).pull_request });
  const touches = reached({ event, branch, wanted: WANTED !== "" && WANTED !== "false", files, paths: entry?.paths });
  console.log(`${full ? "FULL" : "SHORT"}: ${why}`);
  if (entry?.paths) console.log(`this change ${touches ? "touches" : "doesn't touch"} what the Mac jobs build`);
  if (!full) console.log("This run is not evidence for a merge. Start the full tests with: gh workflow run " + workflow + " --ref <branch>");
  appendFileSync(process.env.GITHUB_OUTPUT ?? "/dev/stdout", `full=${full}\nreached=${touches}\n`);
}

function selftest() {
  const globs = Object.fromEntries(Object.keys(ORDINARY).map((w) => [w, parsePaths(readFileSync(join(ROOT, ".github/workflows", w), "utf8")).pull_request]));
  const ask = (workflow, files, more = {}) => fullOrShort({ workflow, event: "pull_request", fork: false, files: files && [files].flat(), globs: globs[workflow], ...more }).full;
  const A = "child-android.yml", P = "parent-app.yml", W = "agent-desktop.yml", I = "ios-ci.yml";
  const kt = "apps/child-android/app/src/main/java/com/x/A.kt";
  const cases = [
    ["ordinary Android source", ask(A, kt), false],
    ["ordinary Android source and a foreign file", ask(A, [kt, "docs/x.md"]), false],
    ["a push to main", ask(A, kt, { event: "push" }), true],
    ["the weekly run", ask(A, kt, { event: "schedule" }), true],
    ["by hand", ask(A, kt, { event: "workflow_dispatch" }), true],
    ["an event nobody planned", ask(A, kt, { event: "merge_group" }), true],
    ["a fork", ask(A, kt, { fork: true }), true],
    ["the change can't be read", ask(A, null), true],
    ["no changed file", ask(A, []), true],
    ["only foreign files", ask(A, "docs/x.md"), true],
    ["an unknown workflow", fullOrShort({ workflow: "x.yml", event: "pull_request", fork: false, files: [kt], globs: ["**"] }).full, true],
    ["a path list that can't be read", ask(A, kt, { globs: undefined }), true],
    ["one sensitive file among ordinary ones", ask(A, [kt, "apps/child-android/app/src/main/java/com/x/ParentPinStore.kt"]), true],
    ["one special file among ordinary ones", ask(A, [kt, "apps/child-android/app/build.gradle.kts"]), true],
    ...[
      [A, "apps/child-android/gradle.properties"], [A, "apps/child-android/gradle/libs.versions.toml"], [A, "apps/child-android/app/proguard-rules.pro"],
      [A, "apps/child-android/app/src/main/AndroidManifest.xml"], [A, "apps/child-android/app/src/main/res/xml/accessibility.xml"],
      [A, "apps/child-android/app/src/full/java/com/x/A.kt"], [A, "apps/child-android/app/src/play/res/values/s.xml"], [A, "apps/child-android/app/src/release/java/A.kt"],
      [A, "scripts/ci-test-signing.sh"], [A, "scripts/run-e06-2004-rows.py"], [A, ".github/child-android-publish-hold"], [A, "scripts/full-or-short.mjs"],
      [P, "apps/parent-app/pubspec.lock"], [P, "apps/parent-app/android/app/build.gradle.kts"], [P, "apps/parent-app/ios/Runner/Info.plist"], [P, "apps/parent-app/tool/x.dart"], [P, "scripts/build-parent-staging-apk.sh"], [P, "packages/shared-types/package.json"],
      [W, "apps/agent-desktop/installer/OSRA.wxs"], [W, "apps/agent-desktop/src/OSRA/OSRA.csproj"], [W, "apps/agent-desktop/tests/run-windows-tray.ps1"], [W, "apps/agent-desktop/global.json"], [W, "scripts/windows-release/sign-msi.ps1"],
      [I, "apps/child-ios/project.yml"], [I, "apps/child-ios/App/OSRAAgent.entitlements"], [I, "apps/child-ios/App/Info.plist"], [I, "apps/child-ios/MacAgent/Package.swift"], [I, "apps/child-ios/Package.swift"], [I, "apps/child-ios/scripts/live-api.mjs"],
      ...[A, P, W, I].map((w) => [w, `.github/workflows/${w}`]),
      // Codex on #2545 (8186306004): each of these alone was short.
      [A, "apps/child-android/app/src/test/java/com/familyshield/agent/PlayMergedManifestTest.kt"], [A, "apps/child-android/app/src/testFull/java/com/familyshield/agent/update/FullUpdatePolicyTest.kt"],
      [W, "apps/agent-desktop/tests/FamilyShield.Agent.Tests/Installer625Tests.cs"], [W, "apps/agent-desktop/tests/FamilyShield.Agent.Tests/ReleaseConfigurationTests.cs"],
      [P, "apps/parent-app/lib/api/client.dart"], [P, "apps/parent-app/lib/api/mfa_reset_api.dart"],
      [P, "apps/parent-app/test/new-build.sh"], [P, "packages/shared-types/src/new.bin"], [A, "apps/child-android/app/src/main/res/raw/new.bin"],
      [P, "apps/parent-app/lib/features/auth/login_page.dart"], [A, "apps/child-android/app/src/main/java/com/familyshield/agent/security/PinLockout.kt"],
      [I, "apps/child-ios/App/PairingCodeInput.swift"], [A, "apps/child-android/app/src/main/java/com/familyshield/agent/data/TokenStore.kt"],
    ].map(([w, f]) => [`${w}: ${f}`, ask(w, f), true]),
    ...[
      [P, "apps/parent-app/lib/l10n/app_ar.arb"], [P, "apps/parent-app/test/a_test.dart"], [P, "services/api/src/routes/alerts.ts"],
      [W, "apps/agent-desktop/Services/TrayMenu.cs"], [W, "apps/agent-desktop/tests/FamilyShield.Agent.Tests/TrayMenuTests.cs"], [P, "apps/parent-app/lib/features/home/clock_label.dart"], [A, "apps/child-android/app/src/main/java/com/familyshield/agent/social/SendingPace.kt"], [W, "apps/agent-desktop/Resources/AgentStrings.ar.resx"],
      [I, "apps/child-ios/App/A.swift"], [I, "apps/child-ios/MacAgent/Sources/X/A.swift"], [I, "services/api/src/routes/devices.ts"], [I, "apps/parent-app/ios/Runner/Info.plist"],
      [A, "apps/child-android/app/src/main/res/values-ar/strings.xml"], [A, "apps/child-android/app/src/androidTest/java/A.kt"],
    ].map(([w, f]) => [`${w}: ${f}`, ask(w, f), false]),
  ];
  const mac = (more) => reached({ event: "pull_request", branch: "x", wanted: false, files: ["apps/child-ios/App/A.swift"], paths: "^apps/child-ios/", ...more });
  const other = ["apps/parent-app/ios/x"];
  cases.push(
    ["Mac: the change touches the agent", mac(), true],
    ["Mac: it doesn't", mac({ files: other }), false],
    ["Mac: the change can't be read", mac({ files: null }), true],
    ["Mac: by hand on a branch that doesn't touch it", mac({ event: "workflow_dispatch", files: other }), false],
    ["Mac: by hand on main", mac({ event: "workflow_dispatch", branch: "main", files: other }), true],
    ["Mac: by hand, and an input asks for it", mac({ event: "workflow_dispatch", wanted: true, files: other }), true],
    ["Mac: weekly", mac({ event: "schedule", files: other }), true],
    ["Mac: a workflow without a pattern", mac({ paths: undefined, files: other }), true],
  );
  let bad = 0;
  for (const [name, got, want] of cases) { if (got !== want) bad += 1; console.log(`${got === want ? "PASS" : "FAIL"}  ${name}${got === want ? "" : `: ${got}, expected ${want}`}`); }
  console.log(`full-or-short self-test: ${cases.length - bad}/${cases.length} cases`);
  process.exit(bad ? 1 : 0);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (process.argv[2] === "--selftest") selftest();
  else if (ORDINARY[process.argv[2]]) main(process.argv[2]);
  else { console.error("usage: full-or-short.mjs <one of the four workflow files> | --selftest"); process.exit(2); }
}
