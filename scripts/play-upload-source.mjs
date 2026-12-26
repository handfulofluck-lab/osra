#!/usr/bin/env node
// #741: which build may be sent to Google Play? Only one that `main` itself made. A run number typed by hand could
// also name a run of a branch or a fork that made a bundle under the same name. Used by play-upload.yml, before the
// bundle is downloaded:  APP=child RUN_ID=123 node scripts/play-upload-source.mjs
import { pathToFileURL } from "node:url";

const WORKFLOW = { child: ".github/workflows/child-android.yml", parent: ".github/workflows/parent-app.yml" };

/** The reason to refuse, or null. `position` is GitHub's comparison of the run's commit with today's main. */
export function refusal(app, run, position, repositoryId) {
  if (!Object.hasOwn(WORKFLOW, app)) return "unknown app";
  if (run?.repository?.id !== repositoryId || run.head_repository?.id !== repositoryId) return "the run isn't from this repository";
  if (run.path?.split("@")[0] !== WORKFLOW[app]) return `the run isn't one of ${WORKFLOW[app]}`;
  if (run.event !== "push" || run.head_branch !== "main") return "the run wasn't started by a merge into main";
  if (run.status !== "completed" || run.conclusion !== "success") return "the run didn't end green";
  // A tag may be called main too. So the commit itself must be part of main's history.
  if (!["ahead", "identical"].includes(position?.status)) return "the run's commit isn't part of main";
  return null;
}

async function read(path, env) {
  const res = await fetch(`${env.GITHUB_API_URL}/repos/${env.GITHUB_REPOSITORY}/${path}`, {
    headers: { authorization: `Bearer ${env.GITHUB_TOKEN}`, accept: "application/vnd.github+json" },
  });
  if (!res.ok) throw new Error(`GitHub didn't answer about ${path.split("/")[0]}: HTTP ${res.status}`);
  return res.json();
}

async function main(env = process.env) {
  if (!/^\d+$/.test(env.RUN_ID ?? "")) throw new Error("run_id must be the number of a green build run");
  const run = await read(`actions/runs/${env.RUN_ID}`, env);
  const position = await read(`compare/${run.head_sha}...main`, env);
  const reason = refusal(env.APP, run, position, Number(env.GITHUB_REPOSITORY_ID));
  if (reason) throw new Error(`Nothing was sent: ${reason}.`);
  console.log(`bundle of run ${run.id}, commit ${run.head_sha}`);
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) {
  main().catch((e) => { console.error(`::error::${e.message}`); process.exitCode = 1; });
}
