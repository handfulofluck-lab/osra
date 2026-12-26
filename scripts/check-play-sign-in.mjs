#!/usr/bin/env node
// #741: uploads to Google Play have no stored key and work only from main. Run with `node --test`.
// scripts/play-upload.mjs runs here for real, with every network answer made up by a stand-in for fetch.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";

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
  ["androidpublisher.googleapis.com", { id: "7", versionCode: 5 }],
];
globalThis.fetch = async (url, init = {}) => {
  const target = String(url);
  appendFileSync(process.env.STAND_IN_LOG, JSON.stringify({
    url: target, method: init.method ?? "GET", authorization: init.headers?.authorization ?? null,
    body: typeof init.body === "string" ? init.body : null,
  }) + "\\n");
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
  assert.doesNotMatch(job, /\$\{\{\s*secrets\./);
  // Every action in this job could ask for the identity, so only GitHub's own are allowed here.
  const actions = [...job.matchAll(/uses: (\S+)/g)].map((m) => m[1]);
  assert.ok(actions.length > 0 && actions.every((a) => a.startsWith("actions/")), actions.join(", "));
});
