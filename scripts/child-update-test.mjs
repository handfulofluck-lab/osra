// The one way past `.github/child-android-publish-hold`: a single self-update test on one phone (#1425).
// It answers whether `publish-staging` may build and publish one named commit to the staging *test* channel.
// Every unclear answer is a refusal. The stable channel, the promotion and Google Play never ask this script.
//
//   node scripts/child-update-test.mjs gate      before the build
//   node scripts/child-update-test.mjs recheck   after the build, right before the file is kept and published
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import { pathToFileURL } from "node:url";

export const PASS_FILE = ".github/child-android-update-test.json";
const SHA = /^[0-9a-f]{40}$/;

const TEST_RELEASE = "staging-child-test";

/** The name, without its ending, of a commit's two kept files in the test release: `.apk` and `.sha256`. */
export function keptName(commit) {
  return `child-update-test-${commit}`;
}

/** Reads the two named commits and the end. Throws while the file is incomplete or malformed. */
export function parsePass(text) {
  const pass = JSON.parse(text);
  const { commits, endsAt } = pass;
  if (!Array.isArray(commits) || commits.length !== 2) throw new Error("the pass must name exactly two commits");
  if (!commits.every((commit) => typeof commit === "string" && SHA.test(commit))) {
    throw new Error("the pass does not name two full commits yet");
  }
  if (commits[0] === commits[1]) throw new Error("the two commits must differ");
  if (typeof endsAt !== "string" || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/.test(endsAt) || Number.isNaN(Date.parse(endsAt))) {
    throw new Error("the pass has no readable end");
  }
  return { commits, endsAt: Date.parse(endsAt) };
}

/**
 * Throws unless this run may publish `commit` now.
 * `facts.kept(commit)` ("none", "complete" or "unclear"), `facts.contains(newer, older)` and `facts.testsPassed(commit)` ask GitHub and throw when
 * there is no clear answer.
 */
export function decide({ passText, commit, phones, versionCode, event, ref, mainSha, attempt, now }, facts) {
  if (event !== "workflow_dispatch" || ref !== "refs/heads/main") throw new Error("only a manual run on main");
  if (versionCode) throw new Error("a promotion and the update test cannot share a run");
  // A second attempt could publish the same commit again after the first one had kept its file.
  if (attempt !== "1") throw new Error("a repeated attempt is refused; start a new run");
  const pass = parsePass(passText);
  if (!(now < pass.endsAt)) throw new Error("the update test has ended");
  const turn = pass.commits.indexOf(commit);
  if (turn === -1) throw new Error("this commit is not named in the pass");
  // The first file is installed by hand, so no phone may be able to take it over the air. The Redmi is paired
  // anew with it and only then put on the test channel, so the second run must find exactly that one phone.
  const expected = turn === 0 ? "0" : "1";
  if (phones !== expected) throw new Error(`the number of phones read on the test channel must be exactly ${expected} for this commit`);
  // Anything but a clean "none" or a whole pair stops both commits: the first file and its hash must be safe
  // before the second run, and a half-kept file is no proof of what was published.
  const kept = pass.commits.map((named) => facts.kept(named));
  if (!kept.every((state) => state === "none" || state === "complete")) {
    throw new Error("a kept file or its hash is missing, unfinished or unclear, so both commits are stopped. Start, delete and upload nothing, and write on osra#2481");
  }
  if (kept[turn] === "complete") throw new Error("this commit was already used");
  if (turn === 0 && kept[1] === "complete") throw new Error("the second commit was already used");
  if (turn === 1 && kept[0] !== "complete") throw new Error("the first commit comes first");
  if (!facts.contains(mainSha, commit)) throw new Error("this commit is not on main");
  if (!facts.contains(pass.commits[1], pass.commits[0])) throw new Error("the second commit must contain the first");
  if (!facts.testsPassed(commit)) throw new Error("the Android suite did not pass on this commit");
  return commit;
}

function api(path) {
  const result = spawnSync("gh", ["api", path], {
    encoding: "utf8", stdio: ["ignore", "pipe", "pipe"], maxBuffer: 32 * 1024 * 1024,
  });
  if (result.status !== 0) throw new Error("GitHub gave no answer");
  return JSON.parse(result.stdout);
}

/** The three questions, asked through `ask(path)`, which returns GitHub's JSON or throws. */
export function githubFacts(repo, ask = api) {
  return {
    kept(commit) {
      const { assets } = ask(`repos/${repo}/releases/tags/${TEST_RELEASE}`);
      // The release always holds the published file and its manifest, so an empty list is not an answer.
      if (!Array.isArray(assets) || assets.length === 0) throw new Error("GitHub gave no clear answer about kept files");
      if (!assets.every((asset) => typeof asset?.name === "string")) throw new Error("GitHub gave no clear answer about kept files");
      const found = assets.filter(({ name }) => name.includes(keptName(commit)));
      if (found.length === 0) return "none";
      const whole = [".apk", ".sha256"].every((ending) => found.some(({ name, state, size }) =>
        name === keptName(commit) + ending && state === "uploaded" && Number.isInteger(size) && size > 0));
      return whole && found.length === 2 ? "complete" : "unclear";
    },
    contains(newer, older) {
      // Page 2 leaves out the changed files. With them the answer is several MB for two commits a day apart.
      const { status } = ask(`repos/${repo}/compare/${older}...${newer}?per_page=1&page=2`);
      return status === "ahead" || status === "identical";
    },
    testsPassed(commit) {
      const { check_runs: runs } = ask(`repos/${repo}/commits/${commit}/check-runs?check_name=child-android&filter=latest`);
      if (!Array.isArray(runs)) throw new Error("GitHub gave no clear answer about the tests");
      return runs.some((run) => run.name === "child-android" && run.app?.slug === "github-actions" && run.conclusion === "success");
    },
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const env = process.env;
  try {
    if (!["gate", "recheck"].includes(process.argv[2])) throw new Error("expected gate or recheck");
    const commit = decide({
      passText: fs.readFileSync(new URL(`../${PASS_FILE}`, import.meta.url), "utf8"),
      commit: env.UPDATE_TEST_COMMIT,
      phones: env.TEST_CHANNEL_PHONES,
      versionCode: env.VERSION_CODE,
      event: env.GITHUB_EVENT_NAME,
      ref: env.GITHUB_REF,
      mainSha: env.GITHUB_SHA,
      attempt: env.GITHUB_RUN_ATTEMPT,
      now: Date.now(),
    }, githubFacts(env.GITHUB_REPOSITORY));
    if (process.argv[2] === "gate") fs.appendFileSync(env.GITHUB_OUTPUT, `commit=${commit}\n`);
    console.log(`update test: ${commit} may be published to the test channel`);
  } catch (error) {
    console.log(`::error::Update test refused: ${error.message}. Nothing is published.`);
    process.exitCode = 1;
  }
}
