#!/usr/bin/env node
/**
 * Starts the full tests once a day for every open pull request whose newest head had only the quick checks
 * (osra#2100 step C). Runs on main only (.github/workflows/daily-full-tests.yml).
 *
 * A workflow is started for a head when all of this is true:
 *   - the pull request is open, goes to main and comes from a branch of this repository;
 *   - the newest run of that head was a short one, not older than TWO_DAYS (one missed night is made up for);
 *   - no full run of that head stands beside it: green, red, waiting or going. A red one isn't repeated, a cancelled
 *     one is, as long as a short run stands beside it. A push that was full itself and was cancelled is not started
 *     again: the merge check stops that head.
 * If the first job of a run failed, nothing was tested. That is reported and turns this run red, but isn't repeated.
 * So a branch nobody pushed to costs nothing, and the same head is never tested twice.
 *
 * GitHub runs the branch's own copy of the workflow, so a start needs a copy equal to main's. Otherwise the log says
 * "join main first", which the merge needs anyway.
 * The scan takes minutes, so right before each start the pull request, the workflow and the runs are read again. It is
 * skipped if anything changed or can't be read. GitHub starts a branch, not a commit, so a push in the second between
 * that read and the start still gets through. Such a run counts only for the commit it really ran on.
 * It passes no input and never starts on main. `--check` (workflow-lint) proves that such a start can't publish: every
 * job of the four workflows that may write or publish asks for main itself, so the publication hold doesn't matter.
 *
 * Usage: node scripts/daily-full-tests.mjs [--dry-run] | --selftest | --check
 */
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { pieces } from "./full-test-exceptions.mjs";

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

/** The call that starts a workflow: the branch and nothing else, so every input has its default. */
export const startCall = (repo, workflow, ref) => ["-X", "POST", `repos/${repo}/actions/workflows/${workflow}/dispatches`, "-f", `ref=${ref}`];

const MAIN = "github.ref == 'refs/heads/main'";
/** The outer "and" parts of a condition: "a && (b || c)" gives a and (b || c). An "or" outside brackets gives none. */
export function outerAnds(cond) {
  const parts = [""];
  let depth = 0;
  for (const t of cond.replace(/^\$\{\{(.*)\}\}$/, "$1").match(/'[^']*'|&&|\|\||[^'&|()]+|./g) ?? []) {
    if (t === "(") depth += 1;
    if (t === ")") depth -= 1;
    if (depth === 0 && t === "||") return [];
    if (depth === 0 && t === "&&") parts.push(""); else parts[parts.length - 1] += t;
  }
  return depth === 0 ? parts.map((x) => x.trim()) : [];
}
/** Jobs that could write or publish when a workflow is started on a branch. */
export function canPublish(workflow, text) {
  const { before, jobs } = pieces(text), out = [];
  // The token's rights are the real lock. The text search below is only a second net: it doesn't see every call.
  // Without a block of its own a workflow gets whatever the repository's setting says, and no file shows that.
  if (!before.some((l) => /^permissions:/.test(l))) out.push(`${workflow}: no permissions block at the top, so the repository's setting decides`);
  const writes = (lines) => lines.some((l) => /:\s*["']?write\b|write-all/.test(l.replace(/\s#.*$/, "")));
  if (writes(before)) out.push(`${workflow}: the whole workflow may write`);
  for (const [key, job] of Object.entries(jobs)) {
    const lines = [...job.head, ...job.steps.flat()];
    const publishes = lines.some((l) => /--publish\b|\bgh release (create|upload|edit|delete)\b|\bgh api\b.*(-X|--method)|\bgit push\b|\bdocker push\b/.test(l));
    if (!writes(job.head) && !publishes) continue;
    // Its own `if` must ask for main as one part of its outer "and". An "or" beside it could open another way in.
    const cond = (job.head.find((l) => /^ {4}if: /.test(l)) ?? "").replace(/^ {4}if: /, "");
    if (!outerAnds(cond).includes(MAIN)) out.push(`${workflow}: job ${key} can write or publish without being on main`);
  }
  return out;
}

/** GitHub starts the branch's own copy of a workflow. Only one equal to main's is what `--check` has read. */
export const sameCopy = (branch, main) => Boolean(branch) && branch === main;

const gh = (...args) => { const out = execFileSync("gh", ["api", ...args], { encoding: "utf8", maxBuffer: 1 << 28 }); return out.trim() ? JSON.parse(out) : null; };
const line = (e) => String(e.message).split("\n")[0];

/** One night. `call` is `gh api`; the self-test passes its own. Returns what was started and what was not. */
export function night({ call, repo, table, dry = false, now = () => Date.now(), log = console.log }) {
  const pages = (path, pick = (x) => x) => {
    const out = [];
    for (let page = 1; page <= 10; page += 1) {
      const part = pick(call(`${path}${path.includes("?") ? "&" : "?"}per_page=100&page=${page}`));
      out.push(...part);
      if (part.length < 100) return out;
    }
    throw new Error(`${path}: more than 10 pages`);
  };
  const blob = (workflow, ref) => {
    try { return call(`repos/${repo}/contents/.github/workflows/${workflow}?ref=${ref}`).sha; }
    catch (e) { if (/HTTP 404/.test(`${e.stderr ?? ""}${e.message}`)) return null; throw e; }
  };
  const recent = (at) => Date.parse(at) > now() - TWO_DAYS;
  // A run counts only for the commit it really ran on, whatever its branch was when it was asked for.
  const runsOf = (sha) => pages(`repos/${repo}/actions/runs?head_sha=${sha}`, (x) => x.workflow_runs).filter((r) => r.head_sha === sha)
    .map((r) => ({ id: r.id, file: r.path.split("@")[0].split("/").pop(), event: r.event, conclusion: r.conclusion, createdAt: r.created_at, title: r.display_title }));
  const answerFor = (all, workflow) => {
    const runs = all.filter((r) => r.file === workflow);
    if (!runs.some((r) => r.event === "pull_request" && recent(r.createdAt))) return false;
    for (const r of runs) r.jobs ??= pages(`repos/${repo}/actions/runs/${r.id}/jobs?filter=latest`, (x) => x.jobs).map((j) => ({ name: j.name, conclusion: j.conclusion }));
    return missing(runs, table[workflow], now());
  };
  const ours = (p) => p.head.repo?.full_name === repo && p.head.ref !== "main" && p.base.ref === "main";
  /** The scan takes minutes. Read again right before a start: why not to start any more, or "". */
  const outdated = (s) => {
    const p = call(`repos/${repo}/pulls/${s.number}`);
    if (p.state !== "open" || !ours(p)) return "the pull request is no longer open to main";
    if (p.head.ref !== s.ref || p.head.sha !== s.sha) return "the branch has moved, its new head gets its own turn";
    if (!sameCopy(blob(s.workflow, s.sha), blob(s.workflow, "main"))) return "its copy of the workflow no longer equals main's";
    if (answerFor(runsOf(s.sha), s.workflow) !== true) return "a full run has appeared, or none is missing any more";
    return "";
  };

  // A push changes `updated_at`, so an older pull request had none. That keeps the reads few.
  const pulls = pages(`repos/${repo}/pulls?state=open&base=main&sort=updated&direction=desc`).filter((p) => ours(p) && recent(p.updated_at));
  const queue = [], started = [], seen = new Set();
  let unread = 0, broken = 0, behind = 0, skipped = 0, failed = 0;
  const mainCopy = Object.fromEntries(Object.keys(table).map((w) => [w, blob(w, "main")]));
  for (const p of pulls) {
    if (seen.has(p.head.sha)) continue; // two pull requests from one head
    seen.add(p.head.sha);
    try {
      const all = runsOf(p.head.sha);
      for (const workflow of Object.keys(table)) {
        const answer = answerFor(all, workflow);
        if (answer === "plan") { broken += 1; log(`::error::#${p.number}, ${workflow}: the first job failed, so nothing was tested. Look at its log`); }
        else if (answer && !sameCopy(blob(workflow, p.head.sha), mainCopy[workflow])) { behind += 1; log(`::notice::#${p.number}, ${workflow}: not started, its copy of the workflow differs from main's. Join main first`); }
        else if (answer) queue.push({ workflow, ref: p.head.ref, sha: p.head.sha, number: p.number });
      }
    } catch (e) { unread += 1; log(`::warning::#${p.number}: can't read its runs (${line(e)})`); }
  }
  log(`${pulls.length} open pull request(s) changed since the night before last, ${queue.length} full run(s) missing, ${behind} more only after joining main`);
  for (const s of queue.slice(0, MOST)) {
    try {
      const why = outdated(s);
      if (why) { skipped += 1; log(`::notice::#${s.number}, ${s.workflow}: not started, ${why}`); continue; }
      log(`${dry ? "would start" : "start"} ${s.workflow} on ${s.ref} at ${s.sha.slice(0, 12)} (#${s.number})`);
      if (!dry) call(...startCall(repo, s.workflow, s.ref));
      started.push(s);
    } catch (e) { failed += 1; log(`::warning::#${s.number}, ${s.workflow}: not started (${line(e)})`); }
  }
  if (queue.length > MOST) log(`::error::${queue.length} runs are missing, only ${MOST} were looked at`);
  return { started, skipped, failed, unread, broken, behind, bad: Boolean(failed || unread || broken || queue.length > MOST) };
}

function main(dry) {
  const repo = process.env.REPO;
  if (!repo) throw new Error("REPO is not set");
  const table = JSON.parse(readFileSync(join(ROOT, "scripts/full-test-jobs.json"), "utf8"));
  if (night({ call: gh, repo, table, dry }).bad) process.exit(1);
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
  const real = (w) => readFileSync(join(ROOT, ".github/workflows", w), "utf8");
  const android = real("child-android.yml"), job = (body) => canPublish("x.yml", `on: push\npermissions:\n  contents: read\njobs:\n  a:\n${body}`).length;
  const drop = (a, b = "") => { if (!android.includes(a)) throw new Error(`not in child-android.yml: ${a}`); return canPublish("child-android.yml", android.replace(a, b)).length; };
  cases.push(
    ["a start passes the branch and no input", startCall("o/r", "x.yml", "a/b").join(" "), "-X POST repos/o/r/actions/workflows/x.yml/dispatches -f ref=a/b"],
    ["the branch has main's copy of the workflow", sameCopy("a1", "a1"), true],
    ["the branch has another copy", sameCopy("a1", "b2"), false],
    ["the branch has no such workflow", sameCopy(null, null), false],
    ["a workflow without a permissions block", canPublish("x.yml", "on: push\njobs:\n  a:\n    steps:\n      - run: x\n").length, 1],
    ["publishing no longer asks for main", drop("github.ref == 'refs/heads/main' && github.event_name == 'push'", "github.event_name == 'push'"), 1],
    ["promoting no longer asks for main", drop("github.ref == 'refs/heads/main' && github.event_name == 'workflow_dispatch' && inputs.version_code", "inputs.version_code"), 1],
    ["the publication hold is gone", canPublish("child-android.yml", android.replaceAll(" && needs.publish-hold.outputs.active == 'false'", "")).length, 0],
    ["a job that may write, on any branch", job("    permissions:\n      contents: write\n    steps:\n      - run: x\n"), 1],
    ["the same, on main or by hand", job("    if: github.ref == 'refs/heads/main' || github.event_name == 'workflow_dispatch'\n    permissions:\n      contents: write\n    steps:\n      - run: x\n"), 1],
    ["the same, on main", job("    if: github.ref == 'refs/heads/main'\n    permissions:\n      contents: write\n    steps:\n      - run: x\n"), 0],
    ["main and one of two ways", job("    if: ${{ !cancelled() && github.ref == 'refs/heads/main' && (github.event_name == 'push' || inputs.x != '') }}\n    permissions:\n      contents: write\n    steps:\n      - run: x\n"), 0],
    ["main only inside one of two ways", job("    if: ${{ !cancelled() && ((github.ref == 'refs/heads/main' && github.event_name == 'push') || inputs.x != '') }}\n    permissions:\n      contents: write\n    steps:\n      - run: x\n"), 1],
    ["main as text, not as a condition", job("    if: github.event_name == 'push' && inputs.x != 'a && github.ref == main && b'\n    permissions:\n      contents: write\n    steps:\n      - run: x\n"), 1],
    ["a release uploaded without the permission", job("    steps:\n      - run: gh release upload x y\n"), 1],
    ["only reading", job("    permissions:\n      contents: read\n    steps:\n      - run: x\n"), 0],
  );
  // A whole night against a made-up GitHub. `change` happens after the scan, before the queue is worked through.
  const fake = (change = () => {}, start = () => {}) => {
    const w = { copy: { main: "v2", A: "v2", B: "v2" }, runs: { A: [short], B: [short] }, sent: 0 };
    w.pull = { number: 7, state: "open", updated_at: "2026-12-30T12:00:00Z", base: { ref: "main" }, head: { ref: "topic", sha: "A", repo: { full_name: "o/r" } } };
    start(w);
    const call = (...args) => {
      const path = args.find((a) => a.startsWith("repos/")), at = path.match(/(?:ref|head_sha)=(\w+)/)?.[1];
      if (path.endsWith("/dispatches")) { w.sent += 1; return null; }
      if (path.includes("/pulls?")) return structuredClone([w.pull]);
      if (path.includes("/pulls/")) { change(w); return structuredClone(w.pull); }
      if (path.includes("/contents/")) return { sha: w.copy[at] };
      if (path.includes("/jobs?")) { const [, sha, n] = path.match(/runs\/(\w)(\d+)\//); return { jobs: w.runs[sha][n].jobs }; }
      return { workflow_runs: w.runs[at].map((r, n) => ({ id: `${at}${n}`, head_sha: r.sha ?? at, path: ".github/workflows/x.yml@main", event: r.event, conclusion: r.conclusion, created_at: r.createdAt, display_title: r.title })) };
    };
    return { w, call };
  };
  const sent = (change, start, dry) => { const { w, call } = fake(change, start); const out = night({ call, repo: "o/r", table: { "x.yml": entry }, dry, now: () => now, log: () => {} }); return `${w.sent} ${out.bad ? "red" : "green"}`; };
  cases.push(
    ["night: nothing changed", sent(), "1 green"],
    ["night: a dry run starts nothing", sent(undefined, undefined, true), "0 green"],
    ["night: an older workflow", sent(undefined, (w) => { w.copy.A = "v1"; }), "0 green"],
    ["night: the branch moved after the scan", sent((w) => { w.pull.head.sha = "B"; }), "0 green"],
    ["night: closed after the scan", sent((w) => { w.pull.state = "closed"; }), "0 green"],
    ["night: now goes to another branch", sent((w) => { w.pull.base.ref = "other"; }), "0 green"],
    ["night: another branch name", sent((w) => { w.pull.head.ref = "renamed"; }), "0 green"],
    ["night: the branch's repository is gone", sent((w) => { w.pull.head.repo = null; }), "0 green"],
    ["night: main's workflow changed after the scan", sent((w) => { w.copy.main = "v3"; }), "0 green"],
    ["night: a full run appeared after the scan", sent((w) => { w.runs.A = [short, hand({ conclusion: null })]; }), "0 green"],
    ["night: a full run of another commit doesn't count", sent((w) => { w.runs.A = [short, hand({ sha: "B" })]; }), "1 green"],
    ["night: can't be read again", sent(() => { throw new Error("HTTP 502"); }), "0 red"],
  );
  let bad = 0;
  for (const [name, got, want] of cases) { if (got !== want) bad += 1; console.log(`${got === want ? "PASS" : "FAIL"}  ${name}`); }
  console.log(`daily-full-tests self-test: ${cases.length - bad}/${cases.length} cases`);
  process.exit(bad ? 1 : 0);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (process.argv.includes("--selftest")) selftest();
  else if (process.argv.includes("--check")) {
    const table = Object.keys(JSON.parse(readFileSync(join(ROOT, "scripts/full-test-jobs.json"), "utf8")));
    const found = table.flatMap((w) => canPublish(w, readFileSync(join(ROOT, ".github/workflows", w), "utf8")));
    for (const f of found) console.log(`ERROR ${f}`);
    console.log(`daily-full-tests: ${table.length} workflow(s), ${found.length} job(s) that a start on a branch could publish with`);
    process.exit(found.length ? 1 : 0);
  }
  else main(process.argv.includes("--dry-run"));
}
