#!/usr/bin/env node
// #741: uploads to Google Play have no stored key and work only from main. Run with `node --test`.
// scripts/play-upload.mjs runs here for real, with every network answer made up by a stand-in for fetch.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { refusal } from "./play-upload-source.mjs";

const PROVIDER = "projects/1/locations/global/workloadIdentityPools/made-up/providers/github";
const ACCOUNT = "made-up@made-up.iam.gserviceaccount.com";
const FOREIGN = "authorization_pending: made-up reason";

const STAND_IN = `
import { appendFileSync } from "node:fs";
const fail = process.env.STAND_IN_FAIL ?? "";
const answers = [
  ["proof.invalid", { value: "made-up-proof" }],
  ["sts.googleapis.com", { access_token: "made-up-federated" }],
  ["iamcredentials.googleapis.com", { accessToken: "made-up-access" }],
  ["/tracks", { tracks: [{ track: "internal" }] }],
  [":commit", {}],
  ["androidpublisher.googleapis.com", { id: "7", versionCode: 5 }],
];
globalThis.fetch = async (url, init = {}) => {
  const target = String(url);
  appendFileSync(process.env.STAND_IN_LOG, JSON.stringify({
    url: target, method: init.method ?? "GET", authorization: init.headers?.authorization ?? null,
    body: typeof init.body === "string" ? init.body : null,
  }) + "\\n");
  if ((init.method ?? "GET") === "DELETE" && process.env.STAND_IN_DELETE_FAILS) return new Response("second fault", { status: 500 });
  const [host, answer] = answers.find(([part]) => target.includes(part));
  if (fail === host) return new Response(JSON.stringify({ error: "x", error_description: ${JSON.stringify(FOREIGN)} }), { status: 403 });
  if (fail === "empty " + host) return new Response("{}", { status: 200 });
  return new Response(JSON.stringify(answer), { status: 200 });
};
`;

function upload(args, env = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "play-sign-in-"));
  const standIn = path.join(dir, "stand-in.mjs");
  const log = path.join(dir, "requests");
  fs.writeFileSync(standIn, STAND_IN);
  fs.writeFileSync(log, "");
  const run = spawnSync(process.execPath, ["--import", standIn, "scripts/play-upload.mjs", "--package", "com.osratech.child", ...args], {
    encoding: "utf8",
    env: {
      PATH: process.env.PATH,
      STAND_IN_LOG: log,
      PLAY_IDENTITY_PROVIDER: PROVIDER,
      PLAY_SERVICE_ACCOUNT: ACCOUNT,
      ACTIONS_ID_TOKEN_REQUEST_URL: "https://proof.invalid/token?api-version=2.0",
      ACTIONS_ID_TOKEN_REQUEST_TOKEN: "made-up-request",
      ...env,
    },
  });
  const requests = fs.readFileSync(log, "utf8").split("\n").filter(Boolean).map((line) => JSON.parse(line));
  return { status: run.status, output: `${run.stdout}\n${run.stderr}`, requests };
}

test("the sign-in asks GitHub, then Google, then borrows the account for 15 minutes and for Play only", () => {
  const { status, output, requests } = upload(["--check"]);
  assert.equal(status, 0, output);
  const [proof, exchange, borrow, ...play] = requests;

  const asked = new URL(proof.url);
  assert.equal(asked.searchParams.get("api-version"), "2.0", "GitHub's own parameter stays");
  assert.equal(asked.searchParams.get("audience"), `https://iam.googleapis.com/${PROVIDER}`);
  assert.equal(proof.authorization, "Bearer made-up-request");

  assert.equal(exchange.url, "https://sts.googleapis.com/v1/token");
  assert.equal(exchange.authorization, null);
  assert.deepEqual(JSON.parse(exchange.body), {
    grantType: "urn:ietf:params:oauth:grant-type:token-exchange",
    audience: `//iam.googleapis.com/${PROVIDER}`,
    scope: "https://www.googleapis.com/auth/cloud-platform",
    requestedTokenType: "urn:ietf:params:oauth:token-type:access_token",
    subjectTokenType: "urn:ietf:params:oauth:token-type:jwt",
    subjectToken: "made-up-proof",
  });

  assert.equal(borrow.url, `https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/${ACCOUNT}:generateAccessToken`);
  assert.equal(borrow.authorization, "Bearer made-up-federated");
  assert.deepEqual(JSON.parse(borrow.body), { scope: ["https://www.googleapis.com/auth/androidpublisher"], lifetime: "900s" });

  assert.deepEqual(play.map((r) => r.method), ["POST", "GET", "DELETE"], "check opens an edit, reads and throws it away");
  assert.ok(play.every((r) => r.authorization === "Bearer made-up-access"));
});

test("a refused or empty answer stops before Play hears anything, and names the step", () => {
  const steps = { "proof.invalid": "GitHub's proof", "sts.googleapis.com": "Google's check of the proof", "iamcredentials.googleapis.com": "Borrowing the service account" };
  for (const [host, name] of Object.entries(steps)) {
    for (const [fail, reason] of [[host, FOREIGN], [`empty ${host}`, "the answer has no"]]) {
      const { status, output, requests } = upload(["--check"], { STAND_IN_FAIL: fail });
      assert.equal(status, 1, fail);
      assert.match(output, new RegExp(`::error::${name} failed`));
      assert.ok(output.includes(reason), output);
      assert.equal(requests.filter((r) => r.url.includes("androidpublisher")).length, 0);
    }
  }
});

test("a missing name or a job without an identity asks nobody", () => {
  for (const env of [
    { PLAY_IDENTITY_PROVIDER: "" },
    { PLAY_IDENTITY_PROVIDER: `${PROVIDER}/../other` },
    { PLAY_SERVICE_ACCOUNT: "" },
    { PLAY_SERVICE_ACCOUNT: "someone@example.com" },
    { ACTIONS_ID_TOKEN_REQUEST_URL: "" },
    { ACTIONS_ID_TOKEN_REQUEST_TOKEN: "" },
  ]) {
    const { status, requests } = upload(["--check"], env);
    assert.equal(status, 1, JSON.stringify(env));
    assert.equal(requests.length, 0, JSON.stringify(env));
  }
});

test("the log never shows a token, except to tell GitHub to hide it", () => {
  const secrets = ["made-up-request", "made-up-proof", "made-up-federated", "made-up-access"];
  const quiet = [upload(["--check"]), upload(["--check"], { STAND_IN_FAIL: "sts.googleapis.com" })];
  for (const { output } of quiet) for (const secret of secrets) assert.ok(!output.includes(secret), output);
  const lines = upload(["--check"], { GITHUB_ACTIONS: "true" }).output.split("\n").filter((l) => secrets.some((s) => l.includes(s)));
  assert.deepEqual(lines, ["::add-mask::made-up-proof", "::add-mask::made-up-federated", "::add-mask::made-up-access"]);
});

test("only the upload job on main has the environment and the identity, and no workflow reads a Play key", () => {
  // Mutants: drop the environment, borrow `ci-test`, give the identity to the whole workflow, or bring the key back.
  const dir = ".github/workflows";
  const files = fs.readdirSync(dir).filter((f) => /\.ya?ml$/.test(f)).map((f) => [f, fs.readFileSync(path.join(dir, f), "utf8")]);
  assert.deepEqual(files.filter(([, text]) => text.includes("PLAY_SERVICE_ACCOUNT_JSON")).map(([f]) => f), []);
  assert.deepEqual(files.filter(([, text]) => /environment:\s*(?:\n\s+name:\s*)?["']?play-publish/.test(text)).map(([f]) => f), ["play-upload.yml"]);
  assert.doesNotMatch(fs.readFileSync("scripts/play-upload.mjs", "utf8"), /private_key|createSign|SERVICE_ACCOUNT_JSON/);

  const workflow = files.find(([f]) => f === "play-upload.yml")[1];
  const [head, job] = workflow.split(/^jobs:\n/m);
  assert.deepEqual([...job.matchAll(/^  (\S+):$/gm)].map((m) => m[1]), ["play-upload"], "one job");
  assert.match(head, /^on:\n  workflow_dispatch:\n/m);
  assert.doesNotMatch(head, /id-token|^  (?:push|pull_request|schedule|workflow_run|workflow_call)/m);
  assert.match(job, /^    if: github\.ref == 'refs\/heads\/main'$/m);
  assert.match(job, /^    environment: play-publish$/m);
  assert.match(job, /^    permissions:\n      contents: read\n      actions: read\n      id-token: write/m);
  // The two names are secrets only so that the public log hides them. No other secret, and neither name in the open.
  assert.deepEqual([...workflow.matchAll(/secrets\s*(?:\.\s*(\w+)|\[)/g)].map((m) => m[1]).sort(), ["PLAY_IDENTITY_PROVIDER", "PLAY_SERVICE_ACCOUNT"]);
  assert.doesNotMatch(workflow, /\bvars\b/);
  // Every action in this job could ask for the identity: only GitHub's own, each fixed to a commit, no login left behind.
  const actions = [...job.matchAll(/uses: (\S+)/g)].map((m) => m[1]);
  assert.ok(actions.length > 0 && actions.every((a) => /^actions\/[a-z-]+@[0-9a-f]{40}$/.test(a)), actions.join(", "));
  assert.match(job, /uses: actions\/checkout@\S+ # \S+\n        with:\n          persist-credentials: false\n/);
  // The origin of the bundle is looked at before it is downloaded, and never skipped for `validate` or `upload`.
  assert.match(job, /        if: inputs\.mode != 'check'\n        env:\n(?: {10}\S.*\n)+        run: node scripts\/play-upload-source\.mjs\n      - name: Download the bundle\n/);
});

test("a temporary edit is always thrown away, and the first error is the one shown", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "play-bundle-"));
  const aab = path.join(dir, "made-up.aab");
  fs.writeFileSync(aab, "made up");
  const play = (r) => r.requests.filter((q) => q.url.includes("androidpublisher")).map((q) => q.method);

  for (const extra of [{}, { STAND_IN_DELETE_FAILS: "1" }]) {
    const read = upload(["--check"], { STAND_IN_FAIL: "/tracks", ...extra });
    assert.equal(read.status, 1);
    assert.deepEqual(play(read), ["POST", "GET", "DELETE"]);
    assert.match(read.output, /::error::GET \S+\/tracks -> HTTP 403/);
    assert.doesNotMatch(read.output, /check passed/);
  }
  const track = upload(["--aab", aab], { STAND_IN_FAIL: "/tracks" });
  assert.equal(track.status, 1);
  assert.deepEqual(play(track), ["POST", "POST", "PUT", "DELETE"], "no commit");

  for (const [ask, calls] of [[["--check"], ["POST", "GET", "DELETE"]], [["--aab", aab, "--validate-only"], ["POST", "POST", "PUT", "POST", "DELETE"]]]) {
    const open = upload(ask, { STAND_IN_DELETE_FAILS: "1" });
    assert.equal(open.status, 1, "an edit left open is never a success");
    assert.deepEqual(play(open), calls);
    assert.match(open.output, /::error::the temporary edit is still open: DELETE \S+ -> HTTP 500/);
    assert.doesNotMatch(open.output, /check passed|validated and discarded/);
  }

  const validated = upload(["--aab", aab, "--validate-only"]);
  assert.equal(validated.status, 0, validated.output);
  assert.deepEqual(play(validated), ["POST", "POST", "PUT", "POST", "DELETE"]);
  const sent = upload(["--aab", aab]);
  assert.equal(sent.status, 0, sent.output);
  assert.deepEqual(play(sent), ["POST", "POST", "PUT", "POST"], "a committed edit is closed, nothing is thrown away");
  assert.ok(sent.requests.at(-1).url.endsWith(":commit"));
});

test("only a green build that main itself made can be sent", () => {
  const good = {
    repository: { id: 1 }, head_repository: { id: 1 }, path: ".github/workflows/child-android.yml", event: "push",
    head_branch: "main", status: "completed", conclusion: "success",
  };
  const ahead = { status: "ahead" };
  assert.equal(refusal("child", good, ahead, 1), null);
  assert.equal(refusal("child", good, { status: "identical" }, 1), null);
  assert.equal(refusal("parent", { ...good, path: ".github/workflows/parent-app.yml" }, ahead, 1), null);
  for (const [name, change, position = ahead, app = "child"] of [
    ["another repository", { repository: { id: 2 } }],
    ["a fork", { head_repository: { id: 2 } }],
    ["a fork that is gone", { head_repository: null }],
    ["the other app's build", {}, ahead, "parent"],
    ["another workflow", { path: ".github/workflows/child-android-copy.yml" }],
    ["a pull request", { event: "pull_request" }],
    ["started by hand", { event: "workflow_dispatch" }],
    ["a branch", { head_branch: "claude/made-up" }],
    ["still running", { status: "in_progress", conclusion: null }],
    ["being run again", { status: "in_progress" }],
    ["red", { conclusion: "failure" }],
    ["cancelled", { conclusion: "cancelled" }],
    ["a tag called main", {}, { status: "diverged" }],
    ["no comparison", {}, null],
    ["an unknown app", {}, ahead, "toString"],
  ]) assert.ok(refusal(app, { ...good, ...change }, position, 1), name);
});

test("a run number that isn't one asks nobody", () => {
  for (const RUN_ID of ["", "12a", "1/../2"]) {
    const run = spawnSync(process.execPath, ["scripts/play-upload-source.mjs"], { encoding: "utf8", env: { PATH: process.env.PATH, APP: "child", RUN_ID, GITHUB_API_URL: "http://127.0.0.1:9" } });
    assert.equal(run.status, 1);
    assert.match(run.stderr, /::error::run_id must be/);
  }
});
