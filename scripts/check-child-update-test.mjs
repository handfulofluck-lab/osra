import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import test from "node:test";
import { PASS_FILE, decide, githubFacts, keptName, parsePass } from "./child-update-test.mjs";

const A = "a".repeat(40);
const B = "b".repeat(40);
const MAIN = "c".repeat(40);
const END = "2027-01-02T14:00:00Z"; // Sat 2 Jan 2027, 18:00 in the UAE (Ahmed, osra#1791 8157218716)
const PASS = JSON.stringify({ endsAt: END, commits: [A, B] });
const WORKFLOW = fs.readFileSync(".github/workflows/child-android.yml", "utf8").replace(/\r\n/g, "\n");

function job(name) {
  const rest = WORKFLOW.split(`\n  ${name}:\n`)[1];
  assert.ok(rest, `${name} job is missing`);
  const next = rest.search(/^  [a-z][a-z0-9-]*:\n/m);
  return next === -1 ? rest : rest.slice(0, next);
}

function step(text, name) {
  const rest = text.split(`- name: ${name}\n`)[1];
  assert.ok(rest, `step "${name}" is missing`);
  return rest.split(/\n      (?:- |#)/)[0];
}

function ask({ kept = [], unclear = [], onMain = [A, B], ordered = true, passed = [A, B], ...run } = {}) {
  const input = {
    passText: PASS, commit: A, phones: run.commit === B ? "1" : "0", versionCode: "", event: "workflow_dispatch",
    ref: "refs/heads/main", mainSha: MAIN, attempt: "1", now: Date.parse(END) - 1, ...run,
  };
  return decide(input, {
    kept: (commit) => (unclear.includes(commit) ? "unclear" : kept.includes(commit) ? "complete" : "none"),
    contains: (newer, older) => (newer === MAIN ? onMain.includes(older) : ordered && newer === B && older === A),
    testsPassed: (commit) => passed.includes(commit),
  });
}

test("the two named commits pass once each, in order", () => {
  assert.equal(ask(), A);
  assert.equal(ask({ commit: B, kept: [A] }), B);
});

test("everything else is refused", () => {
  // Mutant: delete any one check in decide() and its row here publishes.
  const rows = [
    ["another commit", { commit: MAIN }, /not named/],
    ["no commit", { commit: "" }, /not named/],
    ["a shortened commit", { commit: A.slice(0, 12) }, /not named/],
    ["the first commit twice", { kept: [A] }, /already used/],
    ["the second commit twice", { commit: B, kept: [A, B] }, /already used/],
    ["the first commit after the second", { kept: [B] }, /second commit was already used/],
    ["the second commit first", { commit: B }, /first commit comes first/],
    ["the first commit, its own file half kept", { unclear: [A] }, /both commits are stopped/],
    ["the second commit, the first file half kept", { commit: B, unclear: [A] }, /both commits are stopped/],
    ["the first commit, the second file half kept", { unclear: [B] }, /both commits are stopped/],
    ["the second commit, its own file half kept", { commit: B, kept: [A], unclear: [B] }, /both commits are stopped/],
    ["exactly at the end", { now: Date.parse(END) }, /has ended/],
    ["after the end", { now: Date.parse(END) + 1 }, /has ended/],
    ["an unreadable clock", { now: NaN }, /has ended/],
    ["the first commit, no phone count", { phones: "" }, /exactly 0/],
    ["the first commit, no count given at all", { phones: undefined }, /exactly 0/],
    ["the first commit, one phone", { phones: "1" }, /exactly 0/],
    ["the first commit, two phones", { phones: "2" }, /exactly 0/],
    ["the first commit, an unreadable count", { phones: "unknown" }, /exactly 0/],
    ["the second commit, no phone count", { commit: B, kept: [A], phones: "" }, /exactly 1/],
    ["the second commit, no count given at all", { commit: B, kept: [A], phones: undefined }, /exactly 1/],
    ["the second commit, no phone", { commit: B, kept: [A], phones: "0" }, /exactly 1/],
    ["the second commit, two phones", { commit: B, kept: [A], phones: "2" }, /exactly 1/],
    ["the second commit, an unreadable count", { commit: B, kept: [A], phones: "unknown" }, /exactly 1/],
    ["a push", { event: "push" }, /manual run on main/],
    ["another branch", { ref: "refs/heads/claude/x" }, /manual run on main/],
    ["a promotion in the same run", { versionCode: "3130" }, /promotion/],
    ["a repeated attempt", { attempt: "2" }, /repeated attempt/],
    ["a commit that is not on main", { onMain: [B] }, /not on main/],
    ["two unrelated commits", { ordered: false }, /must contain the first/],
    ["a commit whose Android suite did not pass", { passed: [B] }, /did not pass/],
  ];
  for (const [name, change, reason] of rows) assert.throws(() => ask(change), reason, name);
});

test("an incomplete pass file publishes nothing", () => {
  for (const pass of [
    { endsAt: END, commits: [null, null] },
    { endsAt: END, commits: [A, null] },
    { endsAt: END, commits: [A] },
    { endsAt: END, commits: [A, B, MAIN] },
    { endsAt: END, commits: [A, A] },
    { endsAt: END, commits: [A, "main"] },
    { endsAt: "2 January", commits: [A, B] },
    { endsAt: "2027-13-45T14:00:00Z", commits: [A, B] },
    { commits: [A, B] },
    {},
  ]) assert.throws(() => parsePass(JSON.stringify(pass)), undefined, JSON.stringify(pass));
  assert.throws(() => parsePass(""));
});

test("no answer from GitHub is a refusal, never a yes", () => {
  const facts = (answer) => githubFacts("o/r", () => answer);
  assert.throws(() => facts({}).kept(A), /no clear answer/);
  assert.throws(() => facts({ assets: [] }).kept(A), /no clear answer/);
  assert.throws(() => facts({ assets: [{}] }).kept(A), /no clear answer/);
  assert.equal(facts({}).contains(MAIN, A), false);
  assert.equal(facts({ status: "diverged" }).contains(MAIN, A), false);
  assert.equal(facts({ status: "behind" }).contains(MAIN, A), false);
  assert.equal(facts({ status: "ahead" }).contains(MAIN, A), true);
  // Mutant: ask for the whole comparison, which is over 2 MB for the two named commits.
  const asked = [];
  githubFacts("o/r", (path) => { asked.push(path); return { status: "ahead" }; }).contains(B, A);
  assert.deepEqual(asked, [`repos/o/r/compare/${A}...${B}?per_page=1&page=2`]);
  assert.throws(() => facts({}).testsPassed(A), /no clear answer/);
  const run = { name: "child-android", app: { slug: "github-actions" }, conclusion: "success" };
  assert.equal(facts({ check_runs: [run] }).testsPassed(A), true);
  for (const change of [{ conclusion: "cancelled" }, { conclusion: null }, { app: { slug: "other" } }, { name: "child-android-emulator" }]) {
    assert.equal(facts({ check_runs: [{ ...run, ...change }] }).testsPassed(A), false, JSON.stringify(change));
  }
  assert.throws(() => decide({
    passText: PASS, commit: A, phones: "0", versionCode: "", event: "workflow_dispatch",
    ref: "refs/heads/main", mainSha: MAIN, attempt: "1", now: 0,
  }, githubFacts("o/r", () => { throw new Error("offline"); })), /offline/);
});

test("only a whole first pair opens the second commit, and any half or unclear pair stops both (osra#2481)", () => {
  // Mutants: accept one file, a name that only starts alike, an unfinished upload or an empty file.
  const file = (commit, ending, change = {}) => ({ name: keptName(commit) + ending, state: "uploaded", size: 9, ...change });
  const outcome = (commit, assets) => {
    const github = (path) => {
      if (path.includes("/releases/")) return { assets: [{ name: "latest.json", state: "uploaded", size: 9 }, ...assets] };
      if (path.includes("/compare/")) return { status: "ahead" };
      return { check_runs: [{ name: "child-android", app: { slug: "github-actions" }, conclusion: "success" }] };
    };
    try {
      return decide({
        passText: PASS, commit, phones: commit === A ? "0" : "1", versionCode: "", event: "workflow_dispatch",
        ref: "refs/heads/main", mainSha: MAIN, attempt: "1", now: 0,
      }, githubFacts("o/r", github)) && "go";
    } catch (error) {
      return error.message.includes("both commits are stopped") ? "stop" : "no";
    }
  };
  const [apk, hash] = [file(A, ".apk"), file(A, ".sha256")];
  const second = [file(B, ".apk"), file(B, ".sha256")];
  const rows = [
    ["nothing kept", [], "go", "no"],
    ["the whole first pair", [apk, hash], "no", "go"],
    ["the whole first pair, other order", [hash, apk], "no", "go"],
    ["both pairs", [apk, hash, ...second], "no", "no"],
    ["only the second pair", second, "no", "no"],
    ["the APK alone", [apk], "stop", "stop"],
    ["the hash alone", [hash], "stop", "stop"],
    ["another ending", [file(A, ".txt")], "stop", "stop"],
    ["a longer APK name", [file(A, ".apk.1"), hash], "stop", "stop"],
    ["a longer hash name", [apk, file(A, ".sha256.1")], "stop", "stop"],
    ["a third file beside the pair", [apk, hash, file(A, "-2.apk")], "stop", "stop"],
    ["half of the second pair", [apk, hash, second[0]], "stop", "stop"],
  ];
  for (const change of [{ state: "starter" }, { state: undefined }, { size: 0 }, { size: undefined }, { size: "9" }]) {
    rows.push([`APK ${JSON.stringify(change)}`, [file(A, ".apk", change), hash], "stop", "stop"]);
    rows.push([`hash ${JSON.stringify(change)}`, [apk, file(A, ".sha256", change)], "stop", "stop"]);
  }
  for (const [name, assets, first, then] of rows) {
    assert.deepEqual([outcome(A, assets), outcome(B, assets)], [first, then], name);
  }
});

test("the committed pass ends on Sat 2 Jan 2027 at 18:00 UAE at the latest", () => {
  // Mutant: move `endsAt` later.
  const pass = JSON.parse(fs.readFileSync(PASS_FILE, "utf8"));
  assert.ok(Date.parse(pass.endsAt) <= Date.parse(END));
  assert.equal(pass.commits.length, 2);
  if (pass.commits.some((commit) => commit !== null)) parsePass(JSON.stringify(pass));
});

test("the script refuses from the command line and writes no output", () => {
  const output = `${fs.mkdtempSync(`${process.env.RUNNER_TEMP ?? process.env.TEMP ?? "/tmp"}/update-test-`)}/out`;
  const result = spawnSync(process.execPath, ["scripts/child-update-test.mjs", "gate"], {
    env: { PATH: process.env.PATH, GITHUB_OUTPUT: output, GITHUB_EVENT_NAME: "push" }, encoding: "utf8",
  });
  assert.equal(result.status, 1);
  assert.match(result.stdout, /::error::Update test refused/);
  assert.equal(fs.existsSync(output), false);
});

/** Runs the job's own `if` text with made-up results, so that the test follows the workflow and not a copy. */
function publishes({ event, ref = "refs/heads/main", tests = "skipped", hold, gate = "skipped", commit = "", cancelled = false }) {
  const text = job("publish-staging").match(/^    if: \$\{\{ (.+) \}\}$/m)[1];
  const needs = {
    "child-android": { result: tests, outputs: {} },
    "publish-hold": { result: hold === undefined ? "failure" : "success", outputs: { active: hold } },
    "update-test-gate": { result: gate, outputs: { commit } },
  };
  const js = text.replace(/needs\.([a-z-]+)\./g, "needs['$1'].").replace(/==/g, "===").replace(/!=(?!=)/g, "!==");
  return Function("needs", "github", "cancelled", `return ${js.trim().replace(/\n\s*/g, " ")};`)(
    needs, { event_name: event, ref }, () => cancelled);
}

test("a push publishes only without the hold, a manual run only through the gate", () => {
  // Mutants: swap `&&` and `||`, drop a result check, or let the gate's commit open the push path.
  const pushed = { event: "push", tests: "success" };
  const manual = { event: "workflow_dispatch", gate: "success", commit: A };
  assert.equal(publishes({ ...pushed, hold: "false" }), true);
  assert.equal(publishes({ ...pushed, hold: "true" }), false);
  assert.equal(publishes({ ...pushed, hold: "true", gate: "success", commit: A }), false);
  assert.equal(publishes(pushed), false);
  assert.equal(publishes({ ...pushed, tests: "failure", hold: "false" }), false);
  assert.equal(publishes({ ...pushed, tests: "skipped", hold: "false" }), false);
  assert.equal(publishes({ ...manual, hold: "true" }), true);
  assert.equal(publishes({ ...manual, gate: "failure", hold: "true" }), false);
  assert.equal(publishes({ ...manual, commit: "", hold: "true" }), false);
  assert.equal(publishes({ ...manual, hold: "true", ref: "refs/heads/claude/x" }), false);
  assert.equal(publishes({ ...manual, hold: "true", cancelled: true }), false);
  assert.equal(publishes({ event: "workflow_dispatch", hold: "false" }), false);
  assert.equal(publishes({ event: "schedule", tests: "success", hold: "false" }), false);
});

test("the stable channel, the promotion and Google Play have no way past the hold", () => {
  // Mutants: give the promotion the gate as an alternative, or let the Play upload read the pass file.
  const promote = job("promote-staging");
  assert.match(promote, /^    needs: publish-hold$/m);
  assert.match(promote, /^    if: github\.ref == 'refs\/heads\/main' && github\.event_name == 'workflow_dispatch' && inputs\.version_code != '' && needs\.publish-hold\.outputs\.active == 'false'$/m);
  assert.doesNotMatch(promote, /update.test/i);
  const play = fs.readFileSync(".github/workflows/play-upload.yml", "utf8");
  assert.match(play, /\[ -e \.github\/child-android-publish-hold \]/);
  assert.doesNotMatch(play, /update.test/i);
  assert.ok(fs.existsSync(".github/child-android-publish-hold"), "this pass goes together with the hold; remove both");
});

test("the gate holds no release rights and the build uses exactly the commit it let through", () => {
  const gate = job("update-test-gate");
  assert.match(gate, /^    if: github\.ref == 'refs\/heads\/main' && github\.event_name == 'workflow_dispatch' && inputs\.update_test_commit != ''$/m);
  assert.doesNotMatch(gate, /environment:|: write|continue-on-error/);
  assert.match(gate, /run: node scripts\/child-update-test\.mjs gate/);
  const publish = job("publish-staging");
  assert.match(publish, /^          ref: \$\{\{ needs\.update-test-gate\.outputs\.commit \|\| github\.sha \}\}$/m);
  assert.doesNotMatch(publish, /continue-on-error/);
});

test("the file is checked again and kept with its hash before it is published, and stable is compared afterwards", () => {
  const publish = job("publish-staging");
  const order = [
    "- name: Verify exact staging APK signer",
    "- name: The update test may still go on",
    "- name: Keep this exact file and its hash",
    "- name: Publish rolling staging test update",
    "- name: The stable channel did not move",
  ].map((name) => publish.indexOf(name));
  assert.ok(order.every((at, index) => at > (order[index - 1] ?? 0)), `wrong order: ${order}`);
  const keep = step(publish, "Keep this exact file and its hash");
  assert.ok(keep.includes(`KEPT: ${keptName("${{ needs.update-test-gate.outputs.commit }}")}\n`));
  assert.match(keep, /cp "\$STAGING_APK_OUT" "\$RUNNER_TEMP\/kept\/\$KEPT\.apk"/);
  // Mutant: add `--clobber`, and one commit can be published twice.
  assert.equal([...keep.matchAll(/gh release upload staging-child-test /g)].length, 2);
  assert.doesNotMatch(keep, /clobber|staging-child-latest/);
  assert.match(keep, /trap 'echo "::error::[^"]*Start, delete and upload nothing, and write on osra#2481[^"]*"' ERR/);
  assert.match(step(publish, "The update test may still go on"), /child-update-test\.mjs recheck/);
  const after = step(publish, "The stable channel did not move");
  assert.match(after, /if: always\(\)/);
  assert.match(after, /cmp "\$RUNNER_TEMP\/stable-before\.json" "\$RUNNER_TEMP\/stable-after\.json"/);
});

test("a manual update test or promotion runs in a group of its own and skips the suites", () => {
  assert.match(WORKFLOW, /\(inputs\.version_code != '' \|\| inputs\.update_test_commit != ''\) && github\.run_id \|\| github\.ref/);
  for (const name of ["child-android", "child-android-emulator"]) {
    assert.match(job(name), /^    if: needs\.plan\.outputs\.full == 'true' && \(github\.event_name != 'workflow_dispatch' \|\| \(inputs\.version_code == '' && inputs\.update_test_commit == ''/m);
  }
});
