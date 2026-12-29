#!/usr/bin/env node
/**
 * Starts the full tests once a day for every open pull request whose newest head had only the quick checks
 * (osra#2100 step C). Runs on main only (.github/workflows/daily-full-tests.yml).
 *
 * A workflow is started for a head when all of this is true:
 *   - the pull request is open, goes to main and comes from a branch of this repository;
 *   - the newest run of that head was a short one, not older than TWO_DAYS (one missed night is made up for);
 *   - no full run of that head stands beside it: green, red, waiting or going. A red one isn't repeated, a cancelled
 *     one is.
 * If the first job of a run failed, nothing was tested. That is reported and turns this run red, but isn't repeated.
 * So a branch nobody pushed to costs nothing, and the same head is never tested twice.
 *
 * Usage: node scripts/daily-full-tests.mjs [--dry-run] | --selftest
 */
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const TWO_DAYS = 50 * 36e5;
const MOST = 60; // starts in one night. More than that is a mistake, not a busy day.

const RED = ["failure", "timed_out", "startup_failure", "action_required"];

/** `runs` of one head and workflow, each with its jobs. Is a full run missing? "plan" = yes, because planning failed. */
export function missing(runs, entry, now) {
  const quick = Object.values(entry.jobs).filter((j) => j.need === "short").flatMap((j) => j.names);
  const isShort = (r) => r.event === "pull_request" && r.jobs.some((j) => quick.includes(j.name) && j.conclusion !== "skipped");
  // The first job failed, so nothing was tested. That needs a repair, not one more start each night (Codex, 8186338040).
  const plan = entry.jobs.plan?.names ?? [];
  const noPlan = (r) => r.jobs.some((j) => plan.includes(j.name) && RED.includes(j.conclusion));
  // A run by hand with a filter or a special mode says so in its title and is no full run.
  const counts = (r) => r.conclusion !== "cancelled" && (r.event === "pull_request" || (r.event === "workflow_dispatch" && (!entry.fullTitle || r.title === entry.fullTitle)));
  if (runs.some((r) => !isShort(r) && !noPlan(r) && counts(r))) return false;
  const recent = (r) => Date.parse(r.createdAt) >= now - TWO_DAYS;
  if (runs.some((r) => noPlan(r) && counts(r) && recent(r))) return "plan";
  return runs.some((r) => isShort(r) && recent(r));
}

const api = (...args) => { const out = execFileSync("gh", ["api", ...args], { encoding: "utf8", maxBuffer: 1 << 28 }); return out.trim() ? JSON.parse(out) : null; };
function pages(path, pick = (x) => x) {
  const out = [];
  for (let page = 1; page <= 10; page += 1) {
    const part = pick(api(`${path}${path.includes("?") ? "&" : "?"}per_page=100&page=${page}`));
    out.push(...part);
    if (part.length < 100) return out;
  }
  throw new Error(`${path}: more than 10 pages`);
}

function main(dry) {
  const repo = process.env.REPO;
  if (!repo) throw new Error("REPO is not set");
  const table = JSON.parse(readFileSync(join(ROOT, "scripts/full-test-jobs.json"), "utf8"));
  // A push changes `updated_at`, so an older pull request had none. That keeps the reads few.
  const pulls = pages(`repos/${repo}/pulls?state=open&base=main&sort=updated&direction=desc`)
    .filter((p) => p.head.repo?.full_name === repo && Date.parse(p.updated_at) > Date.now() - TWO_DAYS);
  const start = [], seen = new Set();
  let unread = 0, broken = 0;
  for (const p of pulls) {
    if (seen.has(p.head.sha)) continue; // two pull requests from one head
    seen.add(p.head.sha);
    try {
      const all = pages(`repos/${repo}/actions/runs?head_sha=${p.head.sha}`, (x) => x.workflow_runs)
        .map((r) => ({ id: r.id, file: r.path.split("@")[0].split("/").pop(), event: r.event, conclusion: r.conclusion, createdAt: r.created_at, title: r.display_title }));
      for (const [workflow, entry] of Object.entries(table)) {
        const runs = all.filter((r) => r.file === workflow);
        if (!runs.some((r) => r.event === "pull_request" && Date.parse(r.createdAt) > Date.now() - TWO_DAYS)) continue;
        for (const r of runs) r.jobs = pages(`repos/${repo}/actions/runs/${r.id}/jobs?filter=latest`, (x) => x.jobs).map((j) => ({ name: j.name, conclusion: j.conclusion }));
        const answer = missing(runs, entry, Date.now());
        if (answer === "plan") { broken += 1; console.log(`::error::#${p.number}, ${workflow}: the first job failed, so nothing was tested. Look at its log`); }
        else if (answer) start.push({ workflow, ref: p.head.ref, number: p.number });
      }
    } catch (e) { unread += 1; console.log(`::warning::#${p.number}: can't read its runs (${String(e.message).split("\n")[0]})`); }
  }
  console.log(`${pulls.length} open pull request(s) changed since the night before last, ${start.length} full run(s) missing`);
  let failed = 0;
  for (const s of start.slice(0, MOST)) {
    console.log(`${dry ? "would start" : "start"} ${s.workflow} on ${s.ref} (#${s.number})`);
    if (dry) continue;
    try { api("-X", "POST", `repos/${repo}/actions/workflows/${s.workflow}/dispatches`, "-f", `ref=${s.ref}`); }
    catch (e) { failed += 1; console.log(`::warning::#${s.number}, ${s.workflow}: not started (${String(e.message).split("\n")[0]})`); }
  }
  if (start.length > MOST) console.log(`::error::${start.length} runs are missing, only ${MOST} were started`);
  if (failed || unread || broken || start.length > MOST) process.exit(1);
}

function selftest() {
  const entry = { fullTitle: "X (full)", jobs: { plan: { need: "always", names: ["plan"] }, quick: { need: "short", names: ["quick"] }, long: { need: "always", names: ["long"] } } };
  const now = Date.parse("2026-12-30T22:00:00Z");
  const run = (quick, over = {}) => ({ event: "pull_request", conclusion: "success", createdAt: "2026-12-30T12:00:00Z", title: "a change", jobs: [{ name: "quick", conclusion: quick }, { name: "long", conclusion: quick === "skipped" ? "success" : "skipped" }], ...over });
  const short = run("success"), full = run("skipped"), hand = (over) => run("skipped", { event: "workflow_dispatch", title: "X (full)", ...over });
  const noPlan = (over = {}) => ({ ...run("skipped"), conclusion: "failure", jobs: [{ name: "plan", conclusion: "failure" }, { name: "quick", conclusion: "skipped" }, { name: "long", conclusion: "skipped" }], ...over });
  const cases = [
    ["only a short run", missing([short], entry, now), true],
    ["a red quick check still gets its full run", missing([run("failure", { conclusion: "failure" })], entry, now), true],
    ["no run at all", missing([], entry, now), false],
    ["the push itself was full", missing([full], entry, now), false],
    ["a full run by hand is there", missing([short, hand()], entry, now), false],
    ["a red one isn't repeated", missing([short, hand({ conclusion: "failure" })], entry, now), false],
    ["one is still going", missing([short, hand({ conclusion: null })], entry, now), false],
    ["it was cancelled", missing([short, hand({ conclusion: "cancelled" })], entry, now), true],
    ["by hand, but with a filter", missing([short, hand({ title: "X (filtered)" })], entry, now), true],
    ["the push is three days old", missing([run("success", { createdAt: "2026-12-27T12:00:00Z" })], entry, now), false],
    ["a short run, then planning failed", missing([short, noPlan()], entry, now), "plan"],
    ["only a run whose planning failed", missing([noPlan()], entry, now), "plan"],
    ["planning failed by hand", missing([short, noPlan({ event: "workflow_dispatch", title: "X (full)" })], entry, now), "plan"],
    ["planning failed, then a full run by hand", missing([noPlan(), hand()], entry, now), false],
    ["planning failed three days ago", missing([noPlan({ createdAt: "2026-12-27T12:00:00Z" })], entry, now), false],
    ["one night was missed", missing([run("success", { createdAt: "2026-12-29T12:00:00Z" })], entry, now), true],
  ];
  let bad = 0;
  for (const [name, got, want] of cases) { if (got !== want) bad += 1; console.log(`${got === want ? "PASS" : "FAIL"}  ${name}`); }
  console.log(`daily-full-tests self-test: ${cases.length - bad}/${cases.length} cases`);
  process.exit(bad ? 1 : 0);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (process.argv.includes("--selftest")) selftest();
  else main(process.argv.includes("--dry-run"));
}
