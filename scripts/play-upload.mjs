#!/usr/bin/env node
// Uploads an Android App Bundle to a Google Play track through the Play Developer API (roadmap 5.2/5.7).
//
// No dependencies: everything goes through fetch, so no third-party action ever holds the access.
// There is no stored key. GitHub signs a short proof of who runs this job, Google checks it against the rules of
// our identity pool (this repository, `main`, the `play-publish` environment, this workflow) and lends the
// service account for 15 minutes. PLAY_IDENTITY_PROVIDER and PLAY_SERVICE_ACCOUNT are names,
// no keys; GitHub keeps them as secrets so that the public log hides them.
//
// Usage:
//   node scripts/play-upload.mjs --package com.osratech.child --check
//       Opens an edit and deletes it again: proves the sign-in and the Play Console link work. No bundle, no release.
//   node scripts/play-upload.mjs --package com.osratech.child --aab app.aab [--track internal]
//                                [--status draft|completed] [--validate-only]
//
// Play refuses API uploads for an app that has never had a bundle uploaded in Play Console, so the first
// bundle of each app goes in by hand; every later one can come from here. While an app has never been
// published, a release must stay "draft" (the default).
import { readFileSync, statSync } from "node:fs";

const API = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications";
const UPLOAD = "https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications";
const SCOPE = "https://www.googleapis.com/auth/androidpublisher";
const PACKAGES = new Set(["com.osratech.osraparent", "com.osratech.child"]);
const TRACKS = new Set(["internal", "alpha", "beta"]); // production is Karim's call, never from CI
const STATUSES = new Set(["draft", "completed"]);

function args(argv) {
  const out = { track: "internal", status: "draft", check: false, validateOnly: false };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--check") out.check = true;
    else if (a === "--validate-only") out.validateOnly = true;
    else if (["--package", "--aab", "--track", "--status"].includes(a)) out[a.slice(2)] = argv[++i];
    else throw new Error(`unknown argument ${a}`);
  }
  if (!PACKAGES.has(out.package)) throw new Error(`--package must be one of ${[...PACKAGES].join(", ")}`);
  if (!TRACKS.has(out.track)) throw new Error(`--track must be one of ${[...TRACKS].join(", ")}`);
  if (!STATUSES.has(out.status)) throw new Error(`--status must be one of ${[...STATUSES].join(", ")}`);
  if (!out.check && !out.aab) throw new Error("--aab is required unless --check");
  return out;
}

const ACCESS_SECONDS = 900;
const PROVIDER = /^projects\/\d+\/locations\/global\/workloadIdentityPools\/[a-z0-9-]+\/providers\/[a-z0-9-]+$/;
const ACCOUNT = /^[a-z0-9-]+@[a-z0-9-]+\.iam\.gserviceaccount\.com$/;

/** One step of the sign-in. An error names the step and Google's reason, never a request or a token. */
async function signInStep(step, url, init, field) {
  const res = await fetch(url, init);
  const answer = await res.json().catch(() => ({}));
  if (!res.ok) {
    const reason = answer.error_description ?? answer.error?.message ?? answer.message ?? "no reason given";
    throw new Error(`${step} failed: HTTP ${res.status}: ${String(reason).slice(0, 300)}`);
  }
  if (typeof answer[field] !== "string" || !answer[field]) throw new Error(`${step} failed: the answer has no ${field}`);
  // Hides the value in the log, should any later line print it.
  if (process.env.GITHUB_ACTIONS === "true") console.log(`::add-mask::${answer[field]}`);
  return answer[field];
}

async function accessToken(env = process.env) {
  const provider = env.PLAY_IDENTITY_PROVIDER ?? "";
  const account = env.PLAY_SERVICE_ACCOUNT ?? "";
  if (!PROVIDER.test(provider)) throw new Error("PLAY_IDENTITY_PROVIDER is missing or malformed");
  if (!ACCOUNT.test(account)) throw new Error("PLAY_SERVICE_ACCOUNT is missing or malformed");
  if (!env.ACTIONS_ID_TOKEN_REQUEST_URL || !env.ACTIONS_ID_TOKEN_REQUEST_TOKEN) {
    throw new Error("GitHub offers this job no identity: `id-token: write` is missing, or it doesn't run on GitHub");
  }
  const post = (body, headers = {}) => ({
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: JSON.stringify(body),
  });
  const ask = new URL(env.ACTIONS_ID_TOKEN_REQUEST_URL);
  ask.searchParams.set("audience", `https://iam.googleapis.com/${provider}`);
  const proof = await signInStep("GitHub's proof", ask, {
    headers: { authorization: `Bearer ${env.ACTIONS_ID_TOKEN_REQUEST_TOKEN}` },
  }, "value");
  const federated = await signInStep("Google's check of the proof", "https://sts.googleapis.com/v1/token", post({
    grantType: "urn:ietf:params:oauth:grant-type:token-exchange",
    audience: `//iam.googleapis.com/${provider}`,
    scope: "https://www.googleapis.com/auth/cloud-platform",
    requestedTokenType: "urn:ietf:params:oauth:token-type:access_token",
    subjectTokenType: "urn:ietf:params:oauth:token-type:jwt",
    subjectToken: proof,
  }), "access_token");
  const token = await signInStep(
    "Borrowing the service account",
    `https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/${account}:generateAccessToken`,
    post({ scope: [SCOPE], lifetime: `${ACCESS_SECONDS}s` }, { authorization: `Bearer ${federated}` }),
    "accessToken",
  );
  console.log(`signed in as ${account}`);
  return token;
}

async function call(token, method, url, body, contentType = "application/json") {
  const res = await fetch(url, {
    method,
    headers: { authorization: `Bearer ${token}`, "content-type": contentType },
    body: body === undefined ? undefined : contentType === "application/json" ? JSON.stringify(body) : body,
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`${method} ${url.replace(/\?.*/, "")} -> HTTP ${res.status}: ${text.slice(0, 500)}`);
  return text ? JSON.parse(text) : {};
}

async function main() {
  const o = args(process.argv.slice(2));
  const token = await accessToken();
  const base = `${API}/${o.package}/edits`;
  const edit = await call(token, "POST", base, {});
  console.log(`opened edit ${edit.id} on ${o.package}`);
  let committed = false;
  let fault = null;
  try {
    committed = await useEdit(token, o, `${base}/${edit.id}`, edit.id);
  } catch (e) {
    fault = e;
  }
  if (!committed) {
    // A temporary edit never stays behind unseen: one that can't be thrown away fails the run. The first error stays the one shown.
    try {
      await call(token, "DELETE", `${base}/${edit.id}`);
    } catch (e) {
      const open = `the temporary edit is still open: ${e.message}`;
      if (fault) console.log(`::warning::${open}`);
      else fault = new Error(open);
    }
  }
  if (fault) throw fault;
  if (o.check) console.log("check passed: the sign-in works, no bundle was uploaded and no release was committed");
  else if (o.validateOnly) console.log("validated and discarded (--validate-only)");
}

/** Works inside one temporary edit. True only when it was committed, which closes it. */
async function useEdit(token, o, edit, id) {
  if (o.check) {
    const tracks = await call(token, "GET", `${edit}/tracks`);
    console.log(`tracks: ${(tracks.tracks || []).map((t) => t.track).join(", ") || "(none yet)"}`);
    return false;
  }

  console.log(`uploading ${o.aab} (${statSync(o.aab).size} bytes)`);
  const bundle = await call(
    token,
    "POST",
    `${UPLOAD}/${o.package}/edits/${id}/bundles?uploadType=media`,
    readFileSync(o.aab),
    "application/octet-stream",
  );
  console.log(`uploaded versionCode ${bundle.versionCode}`);
  await call(token, "PUT", `${edit}/tracks/${o.track}`, {
    track: o.track,
    releases: [{ status: o.status, versionCodes: [String(bundle.versionCode)] }],
  });
  console.log(`track ${o.track}: release ${bundle.versionCode} set to ${o.status}`);

  if (o.validateOnly) {
    await call(token, "POST", `${edit}:validate`);
    return false;
  }
  await call(token, "POST", `${edit}:commit`);
  console.log(`committed: ${o.package} versionCode ${bundle.versionCode} on ${o.track} (${o.status})`);
  return true;
}

main().catch((e) => {
  console.error(`::error::${e.message}`);
  process.exit(1);
});
