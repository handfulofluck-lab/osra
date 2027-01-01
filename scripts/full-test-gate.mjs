#!/usr/bin/env node
/**
 * Reads the results of the four long test workflows for a pull request and says whether they allow a merge
 * (osra#2100 8180739817, step B, with Codex's four conditions in 8180777585). `verified-gate` reads the label
 * and the signatures; until now nothing read the test results.
 *
 * The answer is the check run `full-tests`: green = the results allow a merge, red = they don't, unfinished = waiting.
 * It is never grey, because GitHub lets grey pass. It stops a merge only once main's protection asks for it.
 * An answer is of its moment: an exception ends without any event. So whoever merges runs `--merge` right before. It
 * reads everything again with GitHub's clock, and an exception never goes together with auto-merge. An exception also
 * ends when main moves, because the head must contain main: a row repaired on main can't stay excepted.
 *
 * What counts as a result for head H, per workflow:
 *   - H must contain the current base. Behind it, nothing counts and the answer is "waiting".
 *   - A pull_request run of H itself, for this pull request. It tests H joined with a base commit of that moment, and
 *     GitHub's run record doesn't say which. The checkout in the run's own log does: "Merge <head> into <base>" of
 *     "pull/<number>/merge". Only when H contains that base is the joined tree H's own tree. A run of another pull
 *     request with the same head doesn't count, and one whose log doesn't say it is no evidence: "waiting".
 *   - Or a run started by hand on a commit of this repository with exactly H's tree, so with the same workflow file.
 *   - A workflow with inputs counts by hand only under its exact full title (`run-name`), so an emulator-only run, a
 *     special mode, a filter or a promotion never counts.
 *   - The NEWEST counted run decides. An early green never hides a later red. A cancelled run is passed over, unless
 *     a job in it had already failed. A cancelled REPEAT is an unfinished second look at a result: "waiting".
 *   - Every required job must be there and `success`. Missing, skipped, cancelled and red are all "no".
 *   - A run that did only the quick checks (scripts/full-or-short.mjs) is passed over, unless it is red. A later full
 *     run doesn't clear a red quick check: that has to pass on this head itself, by a repeat (Codex, 8186338040).
 *
 * Which jobs are required comes from scripts/full-test-jobs.json on main, and that is the floor. A pull request may
 * add jobs. One that asks less (a job, matrix value, condition, scope or step gone or changed) is red, whatever its
 * tests say, until two independent members sign an exception for exactly that change. The same holds for a change of
 * this script itself. The pull request's own files are read as data and never run.
 * A red Windows job can be excepted too, for exactly the failed rows of one attempt: scripts/full-test-exceptions.mjs.
 * What it can't see: a test script or test file that checks less inside the same step. That stays with the readers.
 * `--check` (workflow-lint) keeps the file equal to the workflow files, so neither can change alone.
 *
 * Usage: node scripts/full-test-gate.mjs --selftest | --check
 *        node scripts/full-test-gate.mjs --pr <number> [--post]   posting only for an open pull request into main
 *        node scripts/full-test-gate.mjs --merge <number> --head <commit>   the last look; exit 0 = may be merged now
 *        node scripts/full-test-gate.mjs --pr <number> --base <commit>   look back at a merged one; never posts
 *        node scripts/full-test-gate.mjs --sha <commit> [--post]   every open pull request with that head or tree
 */
import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { covered, parsePaths } from "./check-ci-paths.mjs";
import { blockFor, exceptionsFrom, matches, rowsFrom, weaker } from "./full-test-exceptions.mjs";

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const TABLE = "scripts/full-test-jobs.json";
const CHECK_NAME = "full-tests";
const WF = ".github/workflows/";
const OWN_FILES = ["scripts/full-test-gate.mjs", "scripts/full-test-exceptions.mjs", "scripts/full-or-short.mjs", "scripts/check-ci-paths.mjs", "scripts/verified-gate-policy.mjs", `${WF}full-tests-report.yml`];
const ROW_LOGS = new Set(["agent-desktop.yml"]); // the only logs that name every failed row and their number
const NEEDS = ["always", "paths", "main", "manual", "short"];
const RED = new Set(["failure", "timed_out", "startup_failure", "action_required"]);

/** The job names a workflow owes for these changed files. */
export function requiredJobs(entry, files) {
  const reached = entry.paths ? files.some((f) => new RegExp(entry.paths).test(f)) : false;
  return Object.values(entry.jobs).flatMap((j) => (j.need === "always" || (j.need === "paths" && reached) ? j.names : []));
}

/** Can this run be evidence for the head at all? Returns "" or the reason why not. */
export function whyNot(run, { repo, head, tree, workflow, entry, number }) {
  if (run.repo !== repo) return "another repository";
  if (run.path.split("@")[0] !== WF + workflow) return "another workflow";
  if (run.event === "pull_request") {
    if (run.headSha !== head) return "a pull request run of another head";
    if (run.tested && run.tested.number !== number) return `it tested pull request #${run.tested.number}`;
    if (run.tested && run.tested.head !== head) return "its log says it tested another head";
    if (run.tested && !run.tested.baseInHead) return "it tested this head joined with a base that the head doesn't contain";
    return "";
  }
  if (run.event !== "workflow_dispatch") return `event ${run.event}`;
  if (run.headRepo !== repo) return "started on a fork";
  if (run.tree !== tree) return "another tree";
  if (run.branch === "main") return "a run on main can publish";
  if (entry.fullTitle && run.title !== entry.fullTitle) return "not a full run (its title doesn't say so)";
  return "";
}

const newestFirst = (a, b) => (a.startedAt < b.startedAt ? 1 : a.startedAt > b.startedAt ? -1 : b.id - a.id);
const quickNames = (entry) => Object.values(entry.jobs).filter((j) => j.need === "short").flatMap((j) => j.names);

/** What the newest quick checks of this head still hold back: null, or {state, why}. */
function quickHolds(runs, ctx) {
  const quick = quickNames(ctx.entry), plan = ctx.entry.jobs.plan?.names ?? [];
  if (!quick.length) return null;
  for (const run of runs.filter((r) => !whyNot(r, ctx)).sort(newestFirst)) {
    if (run.event !== "pull_request") continue; // started by hand it is always full
    const at = `run ${run.id}, attempt ${run.attempt}`;
    const all = run.jobs.filter((j) => quick.includes(j.name)), jobs = all.filter((j) => j.conclusion !== "skipped");
    if (!jobs.length) {
      // Planned and the quick job skipped: a full run, so there was no quick check to pass.
      if (all.length && plan.every((n) => run.jobs.some((j) => j.name === n && j.conclusion === "success"))) continue;
      // Nobody knows yet what this one is. A repeat hides the attempt before it, which may have been a red quick check.
      if (run.status !== "completed") return { state: "waiting", why: `${at} is still going, and it isn't known yet whether it is a quick check` };
      if (run.attempt > 1) return { state: "waiting", why: `${at} was a repeat and ended before the quick check; repeat it` };
      continue;
    }
    if (jobs.some((j) => RED.has(j.conclusion))) return { state: "red", why: `${at}: the quick check failed and has not passed on this head since; repeat it` };
    if (jobs.every((j) => j.conclusion === "success")) return null;
    if (run.status !== "completed") return { state: "waiting", why: `${at}: the quick check is still going` };
    if (run.attempt > 1) return { state: "waiting", why: `${at}: the repeat of the quick check has no answer` };
  }
  return null;
}

/** One workflow: `runs` with their jobs, in any order. */
export function judge(runs, required, ctx) {
  const full = judgeFull(runs, required, ctx), hold = full.state === "red" ? null : quickHolds(runs, ctx);
  return hold && (hold.state === "red" || full.state !== "waiting") ? { ...hold, notes: [...full.notes, full.why] } : full;
}

function judgeFull(runs, required, ctx) {
  const notes = [];
  const usable = [];
  for (const run of runs) {
    const why = whyNot(run, ctx);
    if (why) notes.push(`run ${run.id} doesn't count: ${why}`);
    else usable.push(run);
  }
  usable.sort(newestFirst);
  for (const run of usable) {
    const at = `run ${run.id}, attempt ${run.attempt}`;
    const by = new Map();
    for (const j of run.jobs) by.set(j.name, [...(by.get(j.name) ?? []), j]);
    const red = run.jobs.filter((j) => RED.has(j.conclusion));
    const allowed = new Map();
    // An exception needs a finished run: until then another job can still go red.
    if (run.status === "completed" && run.conclusion === "failure" && ctx.allow) for (const j of red) { const by = ctx.allow(run, j, notes); if (by) allowed.set(j.name, by); }
    const failed = red.filter((j) => !allowed.has(j.name)).map((j) => j.name);
    if (failed.length) return { state: "red", why: `${at}: failed: ${failed.join("; ")}`, notes };
    // Step C: a push that ran only the quick checks. Green or still going, it says nothing about the full tests.
    const quick = quickNames(ctx.entry);
    if (run.jobs.some((j) => quick.includes(j.name) && j.conclusion !== "skipped")) { notes.push(`${at} ran only the quick checks`); continue; }
    if (run.status !== "completed") return { state: "waiting", why: `${at} is still going`, notes };
    if (run.conclusion === "cancelled" && run.attempt > 1) return { state: "waiting", why: `${at} was a repeat and was cancelled before it had an answer`, notes };
    if (run.event === "pull_request" && !run.tested && run.conclusion !== "cancelled") return { state: "waiting", why: `${at}: its log doesn't say which tree it tested`, notes };
    if (run.conclusion === "cancelled") { notes.push(`${at} was cancelled`); continue; }
    const bad = required.filter((n) => !allowed.has(n) && !(by.get(n)?.length && by.get(n).every((j) => j.conclusion === "success")))
      .map((n) => `${n}: ${by.has(n) ? by.get(n).map((j) => j.conclusion).join("/") : "missing"}`);
    if (bad.length) return { state: "red", why: `${at}: ${bad.join("; ")}`, notes };
    if (allowed.size) return { state: "excepted", why: `${at}: STILL RED, allowed for exactly these rows: ${[...allowed].map(([n, by2]) => `${n} (${by2.join(", ")})`).join("; ")}`, notes };
    if (run.conclusion !== "success") return { state: "red", why: `${at} ended as ${run.conclusion}`, notes };
    return { state: "green", why: `${at}: ${required.length} required job(s) green`, notes };
  }
  return { state: "red", why: `no full run for this tree; start one with: gh workflow run ${ctx.workflow} --ref <branch>`, notes };
}

/**
 * The whole answer. `needed` = [{workflow, entry, runs}] for the workflows whose paths the change touches.
 * `less` = what the change asks less of the tests than main; `lessAllowed` = who signed an exception for exactly that.
 */
export function decide({ containsBase, files, needed, ctx, less = [], lessAllowed = null }) {
  if (!containsBase) return { state: "waiting", rows: [], why: "the branch doesn't contain the current base; no result counts before it does" };
  const rows = needed.map(({ workflow, entry, runs }) =>
    ({ workflow, ...judge(runs, requiredJobs(entry, files), { ...ctx, workflow, entry }) }));
  if (less.length) rows.unshift({ workflow: "required tests", notes: less, ...(lessAllowed ? { state: "excepted", why: `asks less than main, allowed by ${lessAllowed.join(", ")}` } : { state: "red", why: "asks less than main, and no exception is signed for exactly this" }) });
  const state = ["red", "waiting", "excepted"].find((s) => rows.some((r) => r.state === s)) ?? "green";
  return { state, rows, why: rows.length ? "" : "the change touches none of the four workflows' paths" };
}

/** A file that decides what is owed can't be read: never "nothing is owed". */
export const unreadable = (path) => ({ state: "red", rows: [], why: `${path} can't be read, so nobody knows which tests are owed` });

/** What a run's own checkout says it tested: {number, head, base}, or null. `git` prints both lines itself. */
export function testedFrom(log) {
  const lines = String(log).split(/\r?\n/).map((l) => l.replace(/^\uFEFF?\d{4}-\d\d-\d\dT[\d:.]+Z /, ""));
  const at = lines.findIndex((l) => /^\[command\].*git(\.exe)?"? checkout --progress --force refs\/remotes\/pull\/\d+\/merge$/.test(l));
  if (at < 0) return null;
  // The first checkout only, and before the next step starts: a later step could print anything.
  const end = lines.findIndex((l, i) => i > at && l.startsWith("##["));
  const now = lines.slice(at + 1, end < 0 ? undefined : end).map((l) => l.match(/^HEAD is now at [0-9a-f]{7,40} Merge ([0-9a-f]{40}) into ([0-9a-f]{40})$/)).find(Boolean);
  return now ? { number: Number(lines[at].match(/pull\/(\d+)\/merge$/)[1]), head: now[1], base: now[2] } : null;
}

/** What a pull request asks less. `at(rev, path)` reads a file; the head's table must also equal the head's workflows. */
export function asksLess(mainTable, table, files, mainFile, headFile) {
  const out = tableChanges(mainTable, table).filter((c) => c.startsWith("REMOVED")).map((c) => `${TABLE}: ${c}`);
  for (const workflow of new Set([...Object.keys(mainTable), ...Object.keys(table)])) {
    if (!files.includes(WF + workflow) && !files.includes(TABLE)) continue;
    const before = mainFile(WF + workflow), after = headFile(WF + workflow);
    const owed = Object.entries(mainTable[workflow]?.jobs ?? {}).filter(([, j]) => ["always", "paths"].includes(j.need)).map(([k]) => k);
    if (before !== null) out.push(...weaker(workflow, before, after, owed));
    if (after !== null && table[workflow]) out.push(...checkEntry(workflow, table[workflow], after));
  }
  for (const f of OWN_FILES) if (files.includes(f)) out.push(`${f}: this check itself changes`);
  return [...new Set(out)];
}

/** Jobs that one table owes and the other doesn't. */
export function tableChanges(before, after) {
  const flat = (t) => new Set(Object.entries(t).flatMap(([w, e]) => [`${w}: title of a full run "${e.fullTitle ?? ""}"`, ...Object.values(e.jobs).flatMap((j) => j.names.map((n) => `${w}: ${n} [${j.need}${j.need === "paths" ? ` ${e.paths}` : ""}]`))]));
  const a = flat(before), b = flat(after);
  return [...[...a].filter((x) => !b.has(x)).map((x) => `REMOVED ${x}`), ...[...b].filter((x) => !a.has(x)).map((x) => `added ${x}`)];
}

/** Jobs of a workflow file: key, `if`, and every name GitHub shows, a matrix written out. Only the shape these files use. */
export function parseJobs(text) {
  const jobs = {};
  let inJobs = false, job = null, inMatrix = false;
  for (const line of text.split(/\r?\n/)) {
    if (/^\s*#/.test(line) || line.trim() === "") continue;
    if (/^\S/.test(line)) { inJobs = /^jobs:\s*$/.test(line); job = null; continue; }
    if (!inJobs) continue;
    const key = line.match(/^ {2}([A-Za-z0-9_-]+):\s*$/);
    if (key) { job = jobs[key[1]] = { key: key[1], name: null, if: undefined, matrix: [], odd: [] }; inMatrix = false; continue; }
    if (!job) continue;
    const top = line.match(/^ {4}(name|if):\s*(.+?)\s*$/);
    if (top) { job[top[1]] = top[2].replace(/^(["'])(.*)\1$/, "$2"); inMatrix = false; continue; }
    if (/^ {6}matrix:\s*$/.test(line)) { inMatrix = true; continue; }
    if (/^ {6}matrix:/.test(line)) { job.odd.push("a matrix this check can't read"); continue; }
    if (inMatrix && /^ {0,6}\S/.test(line)) inMatrix = false;
    if (inMatrix) {
      const axis = line.match(/^ {8}([A-Za-z0-9_-]+): \[([^\]]*)\]\s*(?:#.*)?$/);
      if (axis && !["include", "exclude"].includes(axis[1])) job.matrix.push(axis[2].split(",").map((v) => v.trim().replace(/^(["'])(.*)\1$/, "$2")));
      else job.odd.push(`a matrix line this check can't read: ${line.trim()}`);
    }
  }
  for (const j of Object.values(jobs)) {
    const combos = j.matrix.reduce((acc, axis) => acc.flatMap((a) => axis.map((v) => [...a, v])), [[]]);
    j.names = combos.map((c) => (c.length ? `${j.name ?? j.key} (${c.join(", ")})` : j.name ?? j.key));
    if (j.name?.includes("${{")) j.odd.push("a name with an expression");
  }
  return jobs;
}

/** Is the table the same as the workflow file? */
export function checkEntry(workflow, entry, text) {
  const problems = [];
  const say = (m) => problems.push(`${workflow}: ${m}`);
  const real = parseJobs(text);
  for (const [key, j] of Object.entries(real)) {
    const e = entry.jobs[key];
    if (!e) { say(`job ${key} is not in ${TABLE}`); continue; }
    for (const o of j.odd) say(`job ${key}: ${o}`);
    if (!NEEDS.includes(e.need)) say(`job ${key}: unknown need "${e.need}"`);
    if ((e.if ?? "") !== (j.if ?? "")) say(`job ${key}: its "if" differs from the table`);
    if ([...e.names].sort().join("\n") !== [...j.names].sort().join("\n")) say(`job ${key}: its names differ from the table (${j.names.join("; ")})`);
    if (e.need !== "always" && !j.if) say(`job ${key} always runs, but the table says "${e.need}"`);
  }
  for (const key of Object.keys(entry.jobs)) if (!real[key]) say(`${TABLE} names job ${key}, which the workflow doesn't have`);
  const byPaths = Object.values(entry.jobs).some((j) => j.need === "paths");
  if (byPaths !== Boolean(entry.paths)) say("the table needs \"paths\" exactly when a job depends on them");
  // The scope step reads the pattern from the table, or an older file spells it out.
  if (entry.paths && !text.includes(`node scripts/full-or-short.mjs ${workflow}`) && !text.includes(`'${entry.paths}'`)) say("the scope step's pattern differs from \"paths\" in the table");
  const byHandInputs = /^ {2}workflow_dispatch:\s*\n(?:\s*#.*\n)* {4}inputs:/m.test(text);
  if (byHandInputs && !entry.fullTitle) say("it takes inputs, so the table needs the title of a full run");
  return problems;
}

// ---- the repository and GitHub ----

const run = (cmd, args, opts = {}) => execFileSync(cmd, args, { encoding: "utf8", maxBuffer: 1 << 28, stdio: ["pipe", "pipe", "inherit"], ...opts });
const git = (...args) => run("git", ["-C", ROOT, ...args]).trim();
const api = (path, ...args) => JSON.parse(run("gh", ["api", path, ...args]));
const isAncestor = (a, b) => { try { run("git", ["-C", ROOT, "merge-base", "--is-ancestor", a, b]); return true; } catch (e) { if (e.status === 1) return false; throw e; } };
function pages(path, pick = (x) => x, max = 10) {
  const out = [];
  for (let page = 1; page <= max; page += 1) {
    const got = pick(api(`${path}${path.includes("?") ? "&" : "?"}per_page=100&page=${page}`));
    out.push(...got);
    if (got.length < 100) return out;
  }
  throw new Error(`${path}: more than ${max} pages, refusing to answer from a part`);
}
const show = (rev, path) => { try { return run("git", ["-C", ROOT, "show", `${rev}:${path}`], { stdio: ["pipe", "pipe", "ignore"] }); } catch { return null; } };

const shape = (r) => ({
  id: r.id, attempt: r.run_attempt, event: r.event, status: r.status, conclusion: r.conclusion, title: r.display_title, branch: r.head_branch,
  headSha: r.head_sha, tree: r.head_commit?.tree_id, path: r.path, repo: r.repository?.full_name, headRepo: r.head_repository?.full_name,
  createdAt: r.created_at, startedAt: r.run_started_at ?? r.created_at,
});

/** GitHub's clock, not this machine's: an exception must end when it says. */
function githubTime() {
  const at = Date.parse(run("gh", ["api", "-i", "rate_limit"]).match(/^date: (.+?)\r?$/im)?.[1] ?? "");
  if (Number.isNaN(at)) throw new Error("GitHub's answer has no time");
  return at;
}

/**
 * A job's whole log, for the parsers here only: it holds colour codes and is never printed.
 * Newer versions of gh refuse such a log without this flag, and older ones don't know the flag.
 */
export function jobLog(repo, id, env = process.env) {
  const read = (...flags) => run("gh", ["api", ...flags, `repos/${repo}/actions/jobs/${id}/logs`], { stdio: ["ignore", "pipe", "pipe"], env });
  try { return read("--allow-escape-sequences"); } catch (e) {
    if (/unknown flag: --allow-escape-sequences/.test(e.stderr ?? "")) return read();
    throw e;
  }
}

/** All jobs of a run test the same commit, so the first finished job with a checkout answers for all. */
function testedBy(jobs, logOf, head) {
  for (const j of jobs.filter((x) => ["success", "failure"].includes(x.conclusion)).slice(0, 4)) {
    let tested = null;
    try { tested = testedFrom(logOf(j.id)); } catch { console.log(`the log of job ${j.id} can't be read`); }
    if (tested) return { ...tested, baseInHead: known(tested.base) && isAncestor(tested.base, head) };
  }
  return null;
}
const known = (sha) => { try { run("git", ["-C", ROOT, "cat-file", "-e", `${sha}^{commit}`], { stdio: ["pipe", "pipe", "ignore"] }); return true; } catch { return false; } };

/** May this red job stand? Only when its log names each failed row and an exception names exactly those. */
export const allowRows = (ask, logOf) => (run, job, notes) => {
  const workflow = run.path.split("@")[0].slice(WF.length);
  if (!ROW_LOGS.has(workflow) || job.conclusion !== "failure") return null;
  if (job.steps.filter((s) => s.conclusion !== "success" && s.conclusion !== "skipped").length !== 1) { notes.push(`${job.name}: more than one step didn't succeed, so no exception can cover it`); return null; }
  let rows = null;
  try { rows = rowsFrom(logOf(job.id)); } catch { notes.push(`${job.name}: its log can't be read`); return null; }
  if (!rows) { notes.push(`${job.name}: its log doesn't name every failed row, so it needs a clean run`); return null; }
  notes.push(`${job.name}: ${rows.failed.length} row(s) failed, ${rows.passed} passed: ${rows.failed.join("; ")}`);
  return ask({ kind: "rows", run: `${run.id} attempt ${run.attempt}`, workflow, job: job.name, passed: rows.passed, items: rows.failed });
};

// GitHub can include the report we posted in an Actions run's jobs (#2485). It has a check URL,
// no runner and no steps. Verify its exact identity against the Checks API before excluding it.
// Keep ambiguous rows. Errors reading the receipt go through the usual fail-closed path.
function workflowJobs(repo, r, jobs, receipt) {
  return jobs.filter((j) => {
    if (j.name !== CHECK_NAME || j.run_id !== r.id || j.head_sha !== r.headSha || !Number.isSafeInteger(j.id) ||
        j.runner_id !== null || !Array.isArray(j.steps) || j.steps.length !== 0 ||
        j.html_url !== `https://github.com/${repo}/runs/${j.id}` ||
        j.check_run_url !== `https://api.github.com/repos/${repo}/check-runs/${j.id}`) return true;
    const c = receipt();
    return !(c?.id === j.id && c.head_sha === j.head_sha && c.name === CHECK_NAME &&
      c.app?.slug === "github-actions" && c.html_url === j.html_url);
  });
}

function reportCheck(repo, head) {
  return api(`repos/${repo}/commits/${head}/check-runs?check_name=${CHECK_NAME}&filter=latest`).check_runs.find((c) => c.app?.slug === "github-actions");
}

function exceptionComment(c) {
  return {
    login: c.user?.login, body: c.body, created: c.created_at, updated: c.updated_at,
    app: c.performed_via_github_app?.slug,
  };
}

function evaluate(repo, pr, lookBack) {
  const head = pr.head.sha, base = lookBack ?? `origin/${pr.base.ref}`;
  const mainTable = JSON.parse(readFileSync(join(ROOT, TABLE), "utf8"));
  const files = git("-c", "core.quotepath=off", "diff", "--name-only", "--no-renames", `${base}...${head}`).split("\n").filter(Boolean);
  let table = mainTable;
  if (files.includes(TABLE)) {
    try { table = JSON.parse(show(head, TABLE)); if (!table || typeof table !== "object") throw new Error("empty"); }
    catch { return { ...unreadable(TABLE), changes: [], blocks: [], head, number: pr.number }; }
  }
  const changes = tableChanges(mainTable, table).filter((c) => c.startsWith("added"));
  const tree = git("rev-parse", `${head}^{tree}`);
  const containsBase = isAncestor(base, head);
  const less = containsBase ? asksLess(mainTable, table, files, (p) => show(base, p), (p) => show(head, p)) : [];
  const kimiCommits = pages(`repos/${repo}/pulls/${pr.number}/commits`).filter((c) => c.parents.length === 1 && c.commit.author?.email === "kimi@familyshield.local").length;
  const who = { headRef: pr.head.ref, kimiCommits, head, tree };
  const now = githubTime();
  const signed = exceptionsFrom(pages(`repos/${repo}/issues/${pr.number}/comments`, undefined, 30).map(exceptionComment));
  const blocks = [];
  let ends = null; // the first end of the exceptions this answer rests on
  const ask = (wanted) => {
    const by = matches(signed, wanted, who, now);
    if (by) ends = Math.min(ends ?? Infinity, by.ends); else blocks.push(blockFor(wanted, who));
    return by;
  };
  const lessAllowed = less.length ? ask({ kind: "weaker", items: less }) : null;
  const logOf = (id) => jobLog(repo, id);
  const allow = allowRows(ask, logOf);
  const since = new Date(Date.now() - 14 * 864e5).toISOString().slice(0, 10);
  const needed = [];
  // main's workflows as well as the table's: a pull request can't leave a workflow out by editing its own copy.
  for (const workflow of new Set([...Object.keys(mainTable), ...Object.keys(table)])) {
    const texts = [show(base, WF + workflow), show(head, WF + workflow)];
    // A workflow main has and nobody can read is not "no tests needed".
    if (!texts[0] && mainTable[workflow] || texts.some((t) => t !== null && !/^jobs:\s*$/m.test(t))) return { ...unreadable(WF + workflow), changes, blocks, head, number: pr.number };
    const lists = texts.filter(Boolean).map((t) => parsePaths(t).pull_request ?? ["**"]);
    if (!files.some((f) => lists.some((globs) => covered(f, globs)))) continue;
    const entry = table[workflow] ?? mainTable[workflow];
    let runs = [];
    if (containsBase) {
      const seen = new Map();
      const pick = (x) => x.workflow_runs;
      for (const r of pages(`repos/${repo}/actions/workflows/${workflow}/runs?head_sha=${head}`, pick)) seen.set(r.id, shape(r));
      for (const r of pages(`repos/${repo}/actions/workflows/${workflow}/runs?event=workflow_dispatch&created=%3E%3D${since}`, pick)) if (r.head_commit?.tree_id === tree) seen.set(r.id, shape(r));
      runs = [...seen.values()];
      const ctx = { repo, head, tree, workflow, entry, number: pr.number };
      for (const r of runs) {
        const listed = whyNot(r, ctx) ? [] : pages(`repos/${repo}/actions/runs/${r.id}/jobs?filter=latest`, (x) => x.jobs);
        r.jobs = workflowJobs(repo, r, listed, () => reportCheck(repo, r.headSha))
          .map((j) => ({ id: j.id, name: j.name, conclusion: j.conclusion, steps: j.steps ?? [] }));
        if (r.event === "pull_request" && r.jobs.length) r.tested = testedBy(r.jobs, logOf, head);
      }
    }
    needed.push({ workflow, entry, runs });
  }
  const answer = decide({ containsBase, files, needed, less, lessAllowed, ctx: { repo, head, tree, number: pr.number, allow } });
  return { ...answer, ends: answer.state === "excepted" ? ends : null, changes, blocks, head, number: pr.number };
}

function report(a) {
  const lines = [`${a.state.toUpperCase()} for #${a.number} at ${a.head}${a.why ? `: ${a.why}` : ""}`];
  for (const r of a.rows) { lines.push(`- ${r.workflow}: ${r.state.toUpperCase()}, ${r.why}`); for (const n of r.notes) lines.push(`    ${n}`); }
  if (a.changes.length) lines.push("This pull request asks for more:", ...a.changes.map((c) => `- ${c}`));
  if (a.blocks.length) lines.push("", "An exception needs two members who aren't the author, one of another model family and one security key. Each posts every block in a comment of its own, outside a code block:", ...a.blocks.flatMap((b) => ["", "```", b, "```"]));
  return lines.join("\n");
}

const TITLE = { green: "the results allow the merge", excepted: "allows the merge with a signed exception; the red result stays", waiting: "waiting", red: "the results don't allow the merge" };

/** Several pull requests can share a head, and a head has one check: the worst answer stands. */
export const worst = (answers) => ["red", "waiting", "excepted", "green"].map((s) => answers.find((a) => a.state === s)).find(Boolean);

/** What is posted. Never `neutral` or `skipped`: GitHub counts both as passed. An unknown state is red. */
export function checkBody(a) {
  const end = a.ends ? ` until ${new Date(a.ends).toISOString()}` : "";
  const output = { title: `${TITLE[a.state] ?? "unknown answer"}${end}`, summary: `${a.ends ? `Valid until: ${new Date(a.ends).toISOString()}\n\n` : ""}${report(a)}`.slice(0, 60000) };
  if (a.state === "waiting") return { name: CHECK_NAME, status: "in_progress", output };
  return { name: CHECK_NAME, status: "completed", conclusion: ["green", "excepted"].includes(a.state) ? "success" : "failure", output };
}

/** Post one answer. `call(method, path, body)` returns GitHub's record of the check. */
export function postWith(call, repo, a, old) {
  const body = checkBody(a);
  // One check per head, brought up to date, so an old answer never stands beside a new one.
  const took = (now) => now?.status === body.status && (now.conclusion ?? null) === (body.conclusion ?? null);
  let now = null, why = "GitHub's reply shows another answer";
  try { now = old ? call("PATCH", `repos/${repo}/check-runs/${old.id}`, body) : call("POST", `repos/${repo}/check-runs`, { ...body, head_sha: a.head }); }
  catch (e) { why = String(e.message).split("\n")[0]; }
  if (took(now)) return;
  // GitHub refused it, or didn't open a finished check again. The old green must not stand: make it red.
  const id = old?.id ?? now?.id;
  if (!id) throw new Error(`the answer wasn't posted: ${why}`);
  const red = call("PATCH", `repos/${repo}/check-runs/${id}`, { ...body, status: "completed", conclusion: "failure" });
  if (red?.status !== "completed" || red.conclusion !== "failure") throw new Error(`check ${id} may still show an old answer: ${why}`);
}

/** The answer when the look itself broke off. */
export const unread = (p, e) => ({ state: "red", number: p.number, head: p.head.sha, rows: [], changes: [], blocks: [], ends: null, why: `the results can't be read now (${String(e.message).split("\n")[0].slice(0, 200)}); start the report again` });

function post(repo, a) {
  const call = (method, path, body) => JSON.parse(run("gh", ["api", "-X", method, path, "--input", "-"], { input: JSON.stringify(body) }));
  postWith(call, repo, a, reportCheck(repo, a.head));
}

/** Why nothing may be posted for this pull request, or "". */
export const notPostable = (p, repo) => (p.state !== "open" ? "it isn't open" : p.base.ref !== "main" || p.base.repo.full_name !== repo ? "it doesn't go into main" : "");

/**
 * The last look before a merge: "" or the reason to stop. `before` and `after` are the pull request read around it,
 * `mainRead` is the commit of main the answer was made with and `mainNow` the one at the end. The pull request's own
 * `base.sha` isn't used for that: GitHub doesn't bring it up to date each time main moves.
 */
export function mergeStop({ repo, head, before, after, mainRead, mainNow, answer, now }) {
  for (const p of [before, after]) {
    if (p.head.sha !== head) return `the head is ${p.head.sha}, not ${head}`;
    const why = notPostable(p, repo);
    if (why) return why;
  }
  if (!mainRead || mainRead !== mainNow) return "main moved during the look";
  if (!["green", "excepted"].includes(answer.state)) return `the answer is ${answer.state}`;
  if (answer.state === "excepted") {
    if (!(answer.ends > now)) return "the exception has ended";
    if (after.auto_merge) return "auto-merge is on, and an exception could end before it merges";
  }
  return "";
}

/** Lines of the other workflows that could post a `full-tests` answer of their own, or start other workflows. */
export function impostors(name, text) {
  const out = [];
  text.split(/\r?\n/).forEach((line, i) => {
    const l = line.replace(/(^|\s)#.*$/, "");
    if (name !== "daily-full-tests.yml" && /["']?\bactions\b["']?\s*:\s*["']?write\b/i.test(l)) out.push(`${name}:${i + 1}: only daily-full-tests.yml may start workflows`);
    // `write-all` holds the right to start workflows, so nobody gets it, these two included.
    if (name === "full-tests-report.yml") { if (/\bwrite-all\b/i.test(l)) out.push(`${name}:${i + 1}: write-all gives more than checks`); return; }
    if (/["']?\b(checks|statuses)\b["']?\s*:\s*["']?write\b/i.test(l) || /\bwrite-all\b/i.test(l)) out.push(`${name}:${i + 1}: only full-tests-report.yml may write checks or statuses`);
    if (/(^|[^\w/.-])full-tests(?![\w.-])/i.test(l)) out.push(`${name}:${i + 1}: the name full-tests belongs to full-tests-report.yml`);
  });
  return out;
}

/**
 * One answer per pull request, by head. Once its head is known, whatever breaks off while posting (the fetch too)
 * becomes a red answer for it: an old green must not stand because the results can't be read now. The others go on.
 */
export function look(list, { repo, posting, fetched, evaluate, say = console.log }) {
  const answers = new Map();
  let failed = false;
  for (const p of list) {
    const no = posting ? notPostable(p, repo) : "";
    if (no) { say(`#${p.number}: nothing is posted, ${no}`); failed = true; continue; }
    let a;
    try {
      if (!fetched(p)) { say(`#${p.number} has a newer head; its own run answers`); continue; }
      a = evaluate(p);
    } catch (e) {
      if (!posting) throw e;
      a = unread(p, e);
      failed = true;
    }
    say(report(a));
    answers.set(a.head, [...(answers.get(a.head) ?? []), a]);
  }
  return { answers, failed };
}

function main(args) {
  const value = (flag) => (args.includes(flag) ? args[args.indexOf(flag) + 1] : null);
  const repo = process.env.REPO ?? "handfulofluck-lab/osra";
  if (args.includes("--merge")) return lastLook(repo, value("--merge"), value("--head"));
  const pr = value("--pr"), sha = value("--sha"), lookBack = value("--base");
  if (pr ? !/^\d+$/.test(pr) : !/^[0-9a-f]{40}$/.test(sha ?? "")) { console.error("give --pr <number> or --sha <full commit>"); process.exit(2); }
  if (lookBack && (!/^[0-9a-f]{40}$/.test(lookBack) || args.includes("--post"))) { console.error("--base takes a full commit and never posts"); process.exit(2); }
  let list;
  if (pr) {
    list = [api(`repos/${repo}/pulls/${pr}`)];
    // The check belongs to the head, so the others with this head are asked too before one is posted.
    if (args.includes("--post") && !notPostable(list[0], repo)) list.push(...pages(`repos/${repo}/pulls?state=open&base=main`).filter((p) => p.head.sha === list[0].head.sha && p.number !== list[0].number));
  }
  else {
    const tree = api(`repos/${repo}/git/commits/${sha}`).tree.sha;
    const treeOf = (s) => { try { return run("git", ["-C", ROOT, "rev-parse", "--verify", "-q", `${s}^{tree}`], { stdio: ["pipe", "pipe", "ignore"] }).trim(); } catch { return null; } };
    list = pages(`repos/${repo}/pulls?state=open&base=main`).filter((p) => p.head.sha === sha || treeOf(p.head.sha) === tree);
  }
  if (!list.length) console.log("no open pull request has this head or tree");
  const posting = args.includes("--post");
  const { answers, failed } = look(list, { repo, posting, fetched, evaluate: (p) => evaluate(repo, p, lookBack) });
  if (failed) process.exitCode = 1;
  if (posting) for (const same of answers.values()) {
    // One that fails doesn't keep the others from being posted, but the job is red.
    try { post(repo, worst(same)); } catch (e) { console.error(`::error::${same[0].head}: ${e.message}`); process.exitCode = 1; }
  }
}

/** main and the pull request's head, freshly fetched. False when the head has moved on. */
function fetched(p) {
  git("fetch", "-q", "--no-tags", "origin", `+refs/heads/${p.base.ref}:refs/remotes/origin/${p.base.ref}`, `+refs/pull/${p.number}/head:refs/full-tests/${p.number}`);
  return git("rev-parse", `refs/full-tests/${p.number}`) === p.head.sha;
}

function lastLook(repo, number, head) {
  if (!/^\d+$/.test(number ?? "") || !/^[0-9a-f]{40}$/.test(head ?? "")) { console.error("give --merge <number> --head <full commit>"); process.exit(2); }
  const read = () => api(`repos/${repo}/pulls/${number}`);
  const before = read();
  let answer = { state: "red" }, mainRead = null;
  if (before.head.sha === head && !notPostable(before, repo) && fetched(before)) {
    mainRead = git("rev-parse", "origin/main");
    answer = evaluate(repo, before);
    console.log(report(answer));
  }
  const after = read(), mainNow = api(`repos/${repo}/git/ref/heads/main`).object.sha;
  const stop = mergeStop({ repo, head, before, after, mainRead, mainNow, answer, now: githubTime() });
  console.log(stop ? `STOP, don't merge #${number}: ${stop}` : `#${number} may be merged now, and only with sha=${head}${answer.ends ? `, before ${new Date(answer.ends).toISOString()}` : ""}`);
  process.exit(stop ? 1 : 0);
}

function check() {
  const table = JSON.parse(readFileSync(join(ROOT, TABLE), "utf8"));
  const problems = Object.entries(table).flatMap(([w, e]) => (existsSync(join(ROOT, WF, w)) ? checkEntry(w, e, readFileSync(join(ROOT, WF, w), "utf8")) : [`${w}: missing`]));
  for (const w of ["ios-ci.yml", "child-android.yml", "agent-desktop.yml", "parent-app.yml"]) if (!table[w]) problems.push(`${w} is not in ${TABLE}`);
  for (const f of readdirSync(join(ROOT, WF)).filter((x) => /\.ya?ml$/.test(x))) problems.push(...impostors(f, readFileSync(join(ROOT, WF, f), "utf8")));
  for (const p of problems) console.log(`ERROR ${p}`);
  console.log(`full-test table: ${Object.keys(table).length} workflow(s), ${problems.length} problem(s)`);
  process.exit(problems.length ? 1 : 0);
}

function selftest() {
  const table = JSON.parse(readFileSync(join(ROOT, TABLE), "utf8"));
  const H = "a".repeat(40), O = "b".repeat(40), repo = "o/r";
  const base = { repo, head: H, tree: "T", number: 7 };
  const ok = (names) => names.map((name) => ({ name, conclusion: "success" }));
  const make = (workflow, names, over = {}) => ({
    id: 1, attempt: 1, event: "pull_request", status: "completed", conclusion: "success", title: "a change", branch: "x/y", headSha: H, tree: "T",
    path: WF + workflow, repo, headRepo: repo, createdAt: "2026-12-29T10:00:00Z", startedAt: over.createdAt ?? "2026-12-29T10:00:00Z", tested: { number: 7, head: H, base: O, baseInHead: true }, jobs: ok(names), ...over,
  });
  const A = "child-android.yml", W = "agent-desktop.yml", P = "parent-app.yml", I = "ios-ci.yml";
  const file = { [A]: "apps/child-android/x.kt", [W]: "apps/agent-desktop/x.cs", [P]: "apps/parent-app/lib/x.dart", [I]: "apps/parent-app/ios/x.swift" };
  const need = (w, files = [file[w]]) => requiredJobs(table[w], files);
  const ask = (w, runs, { files = [file[w]], containsBase = true, ctx = {} } = {}) => decide({ containsBase, files, needed: [{ workflow: w, entry: table[w], runs }], ctx: { ...base, ...ctx } }).state;
  const later = { id: 2, createdAt: "2026-12-29T11:00:00Z", startedAt: "2026-12-29T11:00:00Z" };
  const hand = { event: "workflow_dispatch", headSha: O, title: "Child Android (full)" };
  const without = (w, name, conclusion) => need(w).filter((n) => conclusion || n !== name).map((n) => ({ name: n, conclusion: n === name ? conclusion : "success" }));
  const red = (w) => ({ conclusion: "failure", jobs: without(w, need(w)[0], "failure") });
  // Mutants: counting the report as its own failed job blocks a green build. Dropping by name alone can hide a real failure.
  const reportRow = { name: CHECK_NAME, id: 77, head_sha: H, run_id: 1, conclusion: "failure", steps: [], runner_id: null,
    html_url: "https://github.com/o/r/runs/77", check_run_url: "https://api.github.com/repos/o/r/check-runs/77" };
  const check = { name: CHECK_NAME, id: 77, head_sha: H, app: { slug: "github-actions" }, html_url: reportRow.html_url };
  const recorded = (change = {}, receipt = check, jobs = ok(need(P))) => {
    const r = make(P, []);
    r.jobs = workflowJobs(repo, r, [...jobs, { ...reportRow, ...change }], () => receipt);
    return ask(P, [r]);
  };
  const cases = [
    ["a previous red report in the jobs list is not a test failure", recorded(), "green"],
    ["a real job even with the same name", recorded({ html_url: "https://github.com/o/r/actions/runs/1/job/77" }), "red"],
    ["a real job whose check has the same address", recorded({ html_url: "https://github.com/o/r/actions/runs/1/job/77" }, { ...check, html_url: "https://github.com/o/r/actions/runs/1/job/77" }), "red"],
    ["a runner is never the report", recorded({ runner_id: 9 }), "red"],
    ["an entry with a step is never the report", recorded({ steps: [{}] }), "red"],
    ["no check receipt", recorded({}, null), "red"],
    ["a different check id", recorded({}, { ...check, id: 78 }), "red"],
    ["another app", recorded({}, { ...check, app: { slug: "other" } }), "red"],
    ["another head", recorded({}, { ...check, head_sha: O }), "red"],
    ["another run", recorded({ run_id: 2 }), "red"],
    ["a row for another head", recorded({ head_sha: O }), "red"],
    ["a missing runner field", recorded({ runner_id: undefined }), "red"],
    ["a missing steps field", recorded({ steps: undefined }), "red"],
    ["a different check URL", recorded({ check_run_url: "other" }), "red"],
    ["a different receipt URL", recorded({}, { ...check, html_url: "other" }), "red"],
    ["another check name", recorded({}, { ...check, name: "other" }), "red"],
    ["another job name", recorded({ name: "other" }), "red"],
    ["the report cannot cover a missing job", recorded({}, check, []), "red"],
    ["the report cannot hide an unrelated failure", recorded({}, check, [...ok(need(P)), { name: "another", conclusion: "failure" }]), "red"],
    ["a green pull request run of the head", ask(A, [make(A, need(A))]), "green"],
    ["main-only and manual jobs aren't owed", need(A).join() + need(I).length, "Full tests or quick checks?,child-android,child-android-emulator2"],
    ["no run at all", ask(A, []), "red"],
    ["a run that is still going", ask(A, [make(A, [], { status: "in_progress", conclusion: null })]), "waiting"],
    ["a job already red while the run still goes", ask(A, [make(A, [], { status: "in_progress", conclusion: null, jobs: [{ name: "child-android", conclusion: "failure" }] })]), "red"],
    ["a red job", ask(A, [make(A, need(A), red(A))]), "red"],
    ["a required job was skipped, the run is green", ask(A, [make(A, [], { jobs: without(A, "child-android-emulator", "skipped") })]), "red"],
    ["a required job was cancelled", ask(A, [make(A, [], { jobs: without(A, "child-android-emulator", "cancelled") })]), "red"],
    ["a matrix member is missing", ask(W, [make(W, [], { jobs: without(W, "windows-11 (win-x64, lock-help)") })]), "red"],
    ["the whole Windows matrix is there", ask(W, [make(W, need(W))]), "green"],
    ["an early green, a later red", ask(A, [make(A, need(A)), make(A, need(A), { ...later, ...red(A) })]), "red"],
    ["the same in the other order of the list", ask(A, [make(A, need(A), { ...later, ...red(A) }), make(A, need(A))]), "red"],
    ["an early red, a later green", ask(A, [make(A, need(A), red(A)), make(A, need(A), later)]), "green"],
    ["an early green, a later run still going", ask(A, [make(A, need(A)), make(A, [], { ...later, status: "queued", conclusion: null })]), "waiting"],
    ["a repeat of an old run that is red now is the newest", ask(A, [make(A, need(A), later), make(A, need(A), { attempt: 2, startedAt: "2026-12-29T12:00:00Z", ...red(A) })]), "red"],
    ["a cancelled later run doesn't hide a green one", ask(A, [make(A, need(A)), make(A, [], { ...later, conclusion: "cancelled" })]), "green"],
    ["a cancelled run in which a job had failed", ask(A, [make(A, need(A)), make(A, [], { ...later, conclusion: "cancelled", jobs: without(A, "child-android", "failure") })]), "red"],
    ["only a cancelled run", ask(A, [make(A, [], { conclusion: "cancelled" })]), "red"],
    ["the branch doesn't contain the base (it moved)", ask(A, [make(A, need(A))], { containsBase: false }), "waiting"],
    ["the same head joined with a base it doesn't contain (another tree)", ask(A, [make(A, need(A), { tested: { number: 7, head: H, base: O, baseInHead: false } })]), "red"],
    ["the same head in another pull request", ask(A, [make(A, need(A), { tested: { number: 8, head: H, base: O, baseInHead: true } })]), "red"],
    ["two pull requests from one head: only the own run counts", ask(A, [make(A, need(A)), make(A, need(A), { ...later, ...red(A), tested: { number: 8, head: H, base: O, baseInHead: false } })]), "green"],
    ["the same two, seen from the other pull request", ask(A, [make(A, need(A)), make(A, need(A), { ...later, ...red(A), tested: { number: 8, head: H, base: O, baseInHead: true } })], { ctx: { number: 8 } }), "red"],
    ["no log says which tree was tested", ask(A, [make(A, need(A), { tested: null })]), "waiting"],
    ["a log that names another head", ask(A, [make(A, need(A), { tested: { number: 7, head: O, base: O, baseInHead: true } })]), "red"],
    ["a repeat that was cancelled, after a green run", ask(A, [make(A, need(A)), make(A, [], { ...later, attempt: 2, conclusion: "cancelled" })]), "waiting"],
    ["a full run by hand on the same tree", ask(A, [make(A, need(A), hand)]), "green"],
    ["the same with another tree", ask(A, [make(A, need(A), { ...hand, tree: "U" })]), "red"],
    ["yesterday's green of an older head", ask(A, [make(A, need(A), { headSha: O, tree: "U" })]), "red"],
    ["a pull request run of another head, even with the same tree", ask(A, [make(A, need(A), { headSha: O })]), "red"],
    ["an Android run by hand that doesn't say it was full", ask(A, [make(A, need(A), { ...hand, title: "Child Android" })]), "red"],
    ["an emulator series", ask(A, [make(A, need(A), { ...hand, title: "Child Android (emulator only)" })]), "red"],
    ["a filtered iOS run", ask(I, [make(I, need(I), { ...hand, title: "iOS CI (filtered)" })]), "red"],
    ["a full iOS run by hand", ask(I, [make(I, need(I), { ...hand, title: "iOS CI (full)" })]), "green"],
    ["a run by hand on main", ask(A, [make(A, need(A), { ...hand, branch: "main" })]), "red"],
    ["a push run", ask(A, [make(A, need(A), { event: "push" })]), "red"],
    ["a run by hand on a fork", ask(A, [make(A, need(A), { ...hand, headRepo: "x/r" })]), "red"],
    ["a pull request run from a fork", ask(A, [make(A, need(A), { headRepo: "x/r" })]), "green"],
    ["another repository", ask(A, [make(A, need(A), { repo: "x/r" })]), "red"],
    ["another workflow with the same job names", ask(A, [make(P, need(A))]), "red"],
    ["the scope step wrongly said no Mac", ask(I, [make(I, need(I))], { files: ["apps/child-ios/a.swift"] }), "red"],
    ["the scope step rightly said no Mac (#2514's case, the iPhone app)", ask(I, [make(I, need(I))]), "green"],
    ["no iOS build owed for a Dart file, both picture jobs are (#2514)", String(need(P).includes("iOS build (no code signing)")) + need(P).includes("Pictures of every screen") + need(P).includes("Generate ring UI screenshots"), "falsetruetrue"],
    ["the iOS build is owed for the pubspec", ask(P, [make(P, need(P))], { files: ["apps/parent-app/pubspec.lock"] }), "red"],
    ["a job nobody asked for is red", ask(P, [make(P, need(P), { conclusion: "failure", jobs: [...ok(need(P)), { name: "new", conclusion: "failure" }] })]), "red"],
    ["a change that touches none of the four, behind the base", decide({ containsBase: false, files: ["docs/x.md"], needed: [], ctx: base }).state, "waiting"],
    ["a file that decides what is owed can't be read", unreadable(TABLE).state, "red"],
    ["a change that touches none of the four", decide({ containsBase: true, files: ["docs/x.md"], needed: [], ctx: base }).state, "green"],
    ["one green and one red workflow", decide({ containsBase: true, files: Object.values(file), needed: [{ workflow: A, entry: table[A], runs: [make(A, need(A))] }, { workflow: W, entry: table[W], runs: [] }], ctx: base }).state, "red"],
  ];
  // Step C: a push that ran only the quick checks. The long jobs stand there as skipped.
  const short = (w, how = "success", over = {}) => {
    const quick = Object.values(table[w].jobs).find((j) => j.need === "short").names[0], [plan, ...long] = need(w);
    return make(w, [], { conclusion: how, jobs: [{ name: plan, conclusion: "success" }, { name: quick, conclusion: how }, ...long.map((name) => ({ name, conclusion: "skipped" }))], ...over });
  };
  cases.push(
    ...[A, W, P, I].map((w) => [`only a green short run: ${w}`, ask(w, [short(w)]), "red"]),
    ["a short run, then a full run by hand on the same head", ask(A, [short(A), make(A, need(A), { ...hand, ...later })]), "green"],
    ["a full run, then a green short run of the same head", ask(A, [make(A, need(A), hand), short(A, "success", later)]), "green"],
    ["a full run, then a red quick check on the same head", ask(A, [make(A, need(A), hand), short(A, "failure", later)]), "red"],
    ["a red quick check, then a green full run", ask(A, [short(A, "failure"), make(A, need(A), { ...hand, ...later })]), "red"],
    ["the same, the quick check passed in a repeat", ask(A, [short(A, "success", { attempt: 2 }), make(A, need(A), { ...hand, ...later })]), "green"],
    ["the same, its repeat still goes", ask(A, [short(A, null, { attempt: 2, status: "in_progress", conclusion: null }), make(A, need(A), { ...hand, ...later })]), "waiting"],
    ["the same, its repeat was cancelled", ask(A, [short(A, "cancelled", { attempt: 2, conclusion: "cancelled" }), make(A, need(A), { ...hand, ...later })]), "waiting"],
    ...[A, W, P, I].flatMap((w) => {
      const [first] = need(w), q = quickNames(table[w])[0];
      const full = (over) => make(w, need(w), { ...hand, title: table[w].fullTitle ?? "x", ...over, id: 6 }), again = (over) => make(w, [], { attempt: 2, id: 5, ...over });
      const shapes = {
        "its repeat waits without jobs": { status: "queued", conclusion: null, jobs: [] },
        "its repeat is still planning": { status: "in_progress", conclusion: null, jobs: [{ name: first, conclusion: null }] },
        "its repeat was cancelled while planning": { conclusion: "cancelled", jobs: [{ name: first, conclusion: "cancelled" }, { name: q, conclusion: "skipped" }] },
        "its repeat was cancelled without jobs": { conclusion: "cancelled", jobs: [] },
      };
      return [
        ...Object.entries(shapes).flatMap(([n, shape]) => [
          [`${w}: ${n}, then a full run`, ask(w, [again(shape), full(later)]), "waiting"],
          [`${w}: a full run, then ${n}`, ask(w, [full({}), again({ ...shape, ...later })]), "waiting"],
        ]),
        [`${w}: the repeat passed, then a full run`, ask(w, [short(w, "success", { attempt: 3, id: 5 }), full(later)]), "green"],
        [`${w}: a full run, then the repeat passed`, ask(w, [full({}), short(w, "success", { attempt: 3, id: 5, ...later })]), "green"],
        [`${w}: a repeat that was planned as full holds nothing`, ask(w, [make(w, [...need(w)], { attempt: 2, id: 5, jobs: [...ok(need(w)), { name: q, conclusion: "skipped" }] }), full(later)]), "green"],
      ];
    }),
    ["a first run cancelled while planning, then a full run", ask(A, [make(A, [], { conclusion: "cancelled" }), make(A, need(A), { ...hand, ...later, id: 6 })]), "green"],
    ["a red quick check, a newer one cancelled while planning, and a full run", ask(A, [short(A, "failure"), make(A, [], { ...later, conclusion: "cancelled", id: 5 }), make(A, need(A), { ...hand, ...later, id: 6 })]), "red"],
    ["a red quick check, a newer one passed, and a full run", ask(A, [short(A, "failure"), short(A, "success", { ...later, id: 5 }), make(A, need(A), { ...hand, ...later, id: 6 })]), "green"],
    ["a red quick check of another head doesn't hold", ask(A, [short(A, "failure", { headSha: O }), make(A, need(A), { ...hand, ...later })]), "green"],
    ["a red full run isn't hidden by a green short one", ask(A, [make(A, need(A), { ...hand, ...red(A) }), short(A, "success", later)]), "red"],
    ["a short run while the full run by hand still goes", ask(A, [short(A), make(A, [], { ...hand, ...later, status: "in_progress", conclusion: null })]), "waiting"],
    ["a full run skipped one long job", ask(A, [make(A, [], { ...hand, jobs: without(A, "child-android", "skipped") })]), "red"],
    ["yesterday's full run, today's head has only a short one", ask(A, [make(A, need(A), { ...hand, tree: "U" }), short(A, "success", later)]), "red"],
  );
  // The table against the workflow files: each change on one side alone is found.
  const wf = readFileSync(join(ROOT, WF, W), "utf8"), ios = readFileSync(join(ROOT, WF, I), "utf8");
  const found = (w, text, entry = table[w]) => (checkEntry(w, entry, text).length ? "found" : "clean");
  const swap = (text, a, b) => { if (!text.includes(a)) throw new Error(`fixture is out of date: ${a}`); return text.replace(a, b); };
  const whenFull = "    needs: plan\n    if: needs.plan.outputs.full == 'true'\n";
  const removed = structuredClone(table); delete removed[W].jobs["web-filter"];
  cases.push(
    ["the table equals the Windows workflow", found(W, wf), "clean"],
    ["a matrix part taken out of the workflow", found(W, swap(wf, "part: [web-filter, tray, lock-screen, lock-help]", "part: [web-filter, tray]")), "found"],
    ["a job taken out of the table", found(W, wf, removed[W]), "found"],
    ["an `if` that switches a job off", found(W, swap(wf, `  web-filter:\n${whenFull}`, "  web-filter:\n    needs: plan\n    if: false\n")), "found"],
    ["the scope step no longer asks the shared script", found(I, swap(ios, "node scripts/full-or-short.mjs ios-ci.yml", "echo full=true")), "found"],
    ["a removed job is named to the readers", tableChanges(table, removed)[0]?.slice(0, 37), "REMOVED agent-desktop.yml: web-filter"],
  );
  // A pull request that asks less: the head's own copies of the workflow and of the table, against main's.
  const less = (w, text, own = table, files = [WF + w, TABLE]) => {
    const list = asksLess(table, own, files, (f) => (f === WF + w ? readFileSync(join(ROOT, WF, w), "utf8") : null), (f) => (f === WF + w ? text : null));
    return decide({ containsBase: true, files, less: list, needed: [{ workflow: w, entry: own[w], runs: [make(w, need(w))] }], ctx: base }).state;
  };
  const edit = (w, change) => { const t = structuredClone(table); change(t[w]); return t; };
  const and = readFileSync(join(ROOT, WF, A), "utf8");
  const job11 = "  windows-11:\n    needs: plan\n";
  cases.push(
    ["an untouched workflow", less(W, wf), "green"],
    ["only a comment changes", less(W, swap(wf, job11, `  # a comment\n${job11}`)), "green"],
    ["a job gets another key, in both files", less(W, swap(wf, "  oldest-windows:\n", "  old-windows:\n"), edit(W, (e) => { e.jobs["old-windows"] = { need: "always", names: e.jobs["oldest-windows"].names.map((n) => n.replace("oldest", "old")) }; delete e.jobs["oldest-windows"]; })), "red"],
    ["a job gets another shown name, in both files", less(W, swap(wf, job11, `${job11}    name: Windows\n`), edit(W, (e) => { e.jobs["windows-11"].names = e.jobs["windows-11"].names.map((n) => n.replace("windows-11 ", "Windows ")); })), "red"],
    ["the name stays, a new condition skips the job, in both files", less(W, swap(wf, `  windows-11:\n${whenFull}`, `${job11}    if: github.event_name == 'push'\n`), edit(W, (e) => { e.jobs["windows-11"].if = "github.event_name == 'push'"; })), "red"],
    ["a job is called main-only in the table alone", less(A, and, edit(A, (e) => { e.jobs["child-android-emulator"].need = "main"; })), "red"],
    ["a matrix value goes, in both files", less(W, swap(wf, "part: [web-filter, tray, lock-screen, lock-help]", "part: [web-filter, tray, lock-screen]"), edit(W, (e) => { e.jobs["web-filter"].names.pop(); })), "red"],
    ["a step goes", less(W, swap(wf, "      - name: Test the release signing script with a made-up helper\n        shell: pwsh\n        run: ../../scripts/windows-release/test-sign-msi.ps1\n", "")), "red"],
    ["a step may fail now", less(W, swap(wf, "      - name: Install WiX v5 CLI\n", "      - name: Install WiX v5 CLI\n        continue-on-error: true\n")), "red"],
    ["a job may fail now", less(W, swap(wf, job11, `${job11}    continue-on-error: true\n`)), "red"],
    ["a scope is narrowed", less(I, ios, edit(I, (e) => { e.paths = e.paths.slice(0, 18); })), "red"],
    ["the title of a full run changes in the table", less(A, and, edit(A, (e) => { e.fullTitle = "Child Android"; })), "red"],
    ["the workflow changes, the table doesn't follow", less(W, `${wf}  extra:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n`, table, [WF + W]), "red"],
    ["a new job, wrongly listed as main-only", less(W, `${wf}  extra:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n`, edit(W, (e) => { e.jobs.extra = { need: "main", names: ["extra"] }; })), "red"],
    ["a new job listed as always asks for more, not less, but must have run", asksLess(table, edit(W, (e) => { e.jobs.extra = { need: "always", names: ["extra"] }; }), [WF + W, TABLE], (f) => (f === WF + W ? wf : null), (f) => (f === WF + W ? `${wf}  extra:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n` : null)).length + less(W, `${wf}  extra:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n`, edit(W, (e) => { e.jobs.extra = { need: "always", names: ["extra"] }; })), "0red"],
    ["one more step", less(W, swap(wf, "      - name: Install WiX v5 CLI\n", "      - run: echo more\n      - name: Install WiX v5 CLI\n")), "green"],
    ["the workflow alone: a job's key is gone", weaker(W, wf, swap(wf, "  oldest-windows:\n", "  old-windows:\n"), ["oldest-windows"]).join(), "agent-desktop.yml: job oldest-windows is gone"],
    ["the workflow alone: a matrix value is gone", weaker(W, wf, swap(wf, "rid: [win-arm64, win-x64]", "rid: [win-x64]"), ["windows-11"]).join(), "agent-desktop.yml: job windows-11: matrix rid lost win-arm64"],
    ["the workflow alone: a matrix value more", weaker(W, wf, swap(wf, "rid: [win-arm64, win-x64]", "rid: [win-arm64, win-x64, win-x86]"), ["windows-11"]).length, 0],
    ["the workflow alone: one more path, then a path that is taken out again", [`      - 'apps/x/**'\n`, `      - '!apps/x/**'\n`].map((l) => weaker(W, "on:\n  pull_request:\n    paths:\n      - 'a/**'\njobs:\n", `on:\n  pull_request:\n    paths:\n      - 'a/**'\n${l}jobs:\n`, []).length).join(), "0,1"],
    ["this check itself changes", String(asksLess(table, table, ["scripts/full-test-gate.mjs"], () => null, () => null).length), "1"],
  );
  // Exceptions for red rows, with the two rows the lead allowed on 28 December as they stand in a real log.
  const two = ["page in front, app 3: front", "page in front, app 3: report"], extra = "a second lock: the tray's page is in front";
  const log = (rows, total = rows.length) => ["PASS: one", "PASS: two", ...rows.map((r) => `FAIL: ${r}`), "832 | if ($failures.Count) { throw \"$($failures.Count) rows failed:", `\u001b[31;1m     | \u001b[31;1m${total} rows failed: ${rows.join(" ")}\u001b[0m`].map((l) => `2026-12-28T10:00:00.1234567Z ${l}`).join("\n");
  const LOCK = "windows-11 (win-x64, lock-screen)", now = Date.parse("2026-12-29T12:00:00Z");
  const who = { headRef: "claude/x", kimiCommits: 0, head: H, tree: "T" };
  const wanted = { kind: "rows", run: "1 attempt 1", workflow: W, job: LOCK, passed: 2, items: two };
  const say = (name, over = {}) => {
    const body = blockFor({ ...wanted, ...over.wanted }, { ...who, ...over.who }).replace(/<at most[^>]*>/, over.expires ?? "2026-12-30T12:00:00Z").replace("<Name>", name);
    return { login: name === "Ahmed" ? "ahmedyusseff" : "handfulofluck-lab", created: "2026-12-29T11:30:00Z", updated: "2026-12-29T11:30:00Z", body, ...over.comment };
  };
  // Use the same GitHub response mapping as evaluate, so losing the slug in transit fails here.
  const viaClaude = (name, over) => {
    const c = say(name, over);
    return exceptionComment({
      user: { login: c.login }, body: c.body, created_at: c.created, updated_at: c.updated,
      performed_via_github_app: { slug: "claude" },
    });
  };
  const both = (over) => [say("Codex", over), say("Ahmed", over)];
  const redLock = (over = {}) => make(W, [], { conclusion: "failure", jobs: need(W).map((name, id) => ({ id, name, conclusion: name === LOCK ? "failure" : "success", steps: [{ conclusion: "success" }, { conclusion: name === LOCK ? "failure" : "success" }] })), ...over });
  const ruled = (comments, { rows = two, text = log(rows), runs = [redLock()], pr = who } = {}) => ask(W, runs, { ctx: { allow: allowRows((w) => matches(exceptionsFrom(comments), w, pr, now), () => text) } });
  const withJob = (name, conclusion) => { const r = redLock(); r.jobs.find((j) => j.name === name).conclusion = conclusion; return r; };
  cases.push(
    ["two accepted rows, signed by Codex and Ahmed", ruled(both()), "excepted"],
    ["the same two rows and one more", ruled(both(), { rows: [...two, extra] }), "red"],
    ["only one of the two rows", ruled(both(), { rows: [two[0]] }), "red"],
    ["the same rows, but fewer rows passed", ruled(both(), { text: log(two).replace(/^.*PASS: one\n/, "") }), "red"],
    ["the log's total disagrees with its rows", ruled(both(), { text: log(two, 3) }), "red"],
    ["a log that can't be read", ruled(both(), { text: "" }), "red"],
    ["no exception", ruled([]), "red"],
    ["only Codex signed", ruled([say("Codex")]), "red"],
    ["the author signed, with Ahmed", ruled([say("Claude"), say("Ahmed")]), "red"],
    ["Codex is the author", ruled(both(), { pr: { ...who, headRef: "codex/x" } }), "red"],
    ["the shared account signs as Ahmed", ruled([say("Codex"), say("Ahmed", { comment: { login: "handfulofluck-lab" } })]), "red"],
    // Mutant: a disallowed app signature completes an otherwise valid pair.
    ["Claude app cannot supply Codex's block", ruled([viaClaude("Codex"), say("Ahmed")]), "red"],
    ["Ahmed may use Claude on his own account", ruled([say("Codex"), viaClaude("Ahmed")]), "excepted"],
    ["a stranger's comment", ruled([say("Codex", { comment: { login: "x" } }), say("Ahmed")]), "red"],
    ["an edited comment", ruled([say("Codex", { comment: { updated: "2026-12-29T11:40:00Z" } }), say("Ahmed")]), "red"],
    ["a block shown as an example", ruled([say("Codex", { comment: { body: `\`\`\`\n${say("Codex").body.replace("— Codex", "")}\n\`\`\`\n— Codex` } }), say("Ahmed")]), "red"],
    ["the two name different rows", ruled([say("Codex", { wanted: { items: [...two, extra] } }), say("Ahmed")]), "red"],
    ["expired", ruled(both({ expires: "2026-12-29T11:59:00Z" })), "red"],
    ["longer than three days", ruled(both({ expires: "2027-01-05T12:00:00Z" })), "red"],
    ["for an older head", ruled(both({ who: { head: O } })), "red"],
    ["for another tree", ruled(both({ who: { tree: "U" } })), "red"],
    ["for the attempt before", ruled(both(), { runs: [redLock({ attempt: 2 })] }), "red"],
    ["for the run before", ruled(both(), { runs: [redLock(), redLock(later)] }), "red"],
    ["for another machine", ruled(both({ wanted: { job: LOCK.replace("x64", "arm64") } })), "red"],
    ["a second red job beside it", ruled(both(), { runs: [withJob("windows-11 (win-x64, tray)", "failure")] }), "red"],
    ["a red job nobody asked for beside it", ruled(both(), { runs: [(() => { const x = redLock(); x.jobs.push({ id: 99, name: "new", conclusion: "failure", steps: [] }); return x; })()] }), "red"],
    ["a cancelled job beside it", ruled(both(), { runs: [withJob("windows-11 (win-x64, tray)", "cancelled")] }), "red"],
    ["the run is still going", ruled(both(), { runs: [redLock({ status: "in_progress", conclusion: null })] }), "red"],
    ["the red job timed out", ruled(both(), { runs: [withJob(LOCK, "timed_out")] }), "red"],
    ["an Android job can't be excepted", ask(A, [make(A, need(A), red(A))], { ctx: { allow: allowRows(() => ["Codex", "Ahmed"], () => log(two)) } }), "red"],
    ["no Claude app signature for Antigravity on a step change", (() => {
      const change = { kind: "weaker", items: ["x: job y is gone"] };
      return String(matches(exceptionsFrom([say("Codex", { wanted: change }), viaClaude("Antigravity", { wanted: change })]), change, who, now));
    })(), "null"],
    ["a signed exception for asking less", (matches(exceptionsFrom(both({ wanted: { kind: "weaker", items: ["x: job y is gone"] } })), { kind: "weaker", items: ["x: job y is gone"] }, who, now) ?? []).join(), "Codex,Ahmed"],
    ["an exception ends with its first signature, and a second one of the same member can be later", String(new Date(matches(
      ["2026-12-30T12:00:00Z", "2026-12-31T00:00:00Z"].map((expires) => ({ name: "Codex", expires })).concat({ name: "Ahmed", expires: "2026-12-31T06:00:00Z" })
        .map((e) => ({ ...e, created: "2026-12-29T09:00:00Z", kind: "weaker", head: who.head, tree: who.tree, items: ["x"] })), { kind: "weaker", items: ["x"] }, who, Date.parse("2026-12-29T10:00:00Z"))?.ends).toISOString()), "2026-12-31T00:00:00.000Z"],
    ["the same for one more change", String(matches(exceptionsFrom(both({ wanted: { kind: "weaker", items: ["x: job y is gone"] } })), { kind: "weaker", items: ["x: job y is gone", "x: job z is gone"] }, who, now)), "null"],
  );
  // What the checkout prints, as it stands in real logs (Linux, macOS and Windows).
  const checkout = (git, middle = [], merged = `HEAD is now at c3df30c Merge ${H} into ${O}`) => [`[command]${git} checkout --progress --force refs/remotes/pull/7/merge`, ...middle, merged, "##[endgroup]"].map((l) => `2026-12-29T09:02:13.8998150Z ${l}`).join("\r\n");
  const said = (log) => { const t = testedFrom(log); return t ? `${t.number} ${t.head === H} ${t.base === O}` : "nothing"; };
  cases.push(
    ["the checkout on Linux", said(checkout("/usr/bin/git", ["Note: switching to 'refs/remotes/pull/7/merge'."])), "7 true true"],
    ["the checkout on Windows", said(checkout('"C:\\Program Files\\Git\\bin\\git.exe"')), "7 true true"],
    ["a checkout of a branch", said(checkout("/usr/bin/git").replace("refs/remotes/pull/7/merge", "refs/remotes/origin/x")), "nothing"],
    ["the line comes from a later step", said(checkout("/usr/bin/git", ["##[endgroup]"])), "nothing"],
    ["an empty log", said(""), "nothing"],
  );
  // A real process on a real pipe, once like a new gh, once like an old one, once without a log.
  const coloured = `\u001b[36;1mgit version\u001b[0m\r\n${checkout("/usr/bin/git")}`;
  const throughGh = (kind) => {
    const dir = mkdtempSync(join(tmpdir(), "gate-gh-"));
    try {
      writeFileSync(join(dir, "log"), coloured);
      writeFileSync(join(dir, "gh"), `#!/bin/sh
case "${kind} $*" in
  *"--allow-escape-sequences repos/o/r/actions/jobs/5/logs") flag=1 ;;
  *" api repos/o/r/actions/jobs/5/logs") flag=0 ;;
  *) echo "wrong call" >&2; exit 2 ;;
esac
if [ ${kind} = none ]; then echo "HTTP 410" >&2; exit 1; fi
if [ ${kind} = new ] && [ $flag = 0 ]; then echo "the response contains terminal escape sequences" >&2; exit 1; fi
if [ ${kind} = old ] && [ $flag = 1 ]; then echo "unknown flag: --allow-escape-sequences" >&2; exit 1; fi
cat "${dir}/log"
`, { mode: 0o755 });
      const log = jobLog("o/r", 5, { ...process.env, PATH: `${dir}:${process.env.PATH}` });
      return `${log === coloured} ${said(log)}`;
    } catch (e) { return `error ${e.status}`; } finally { rmSync(dir, { recursive: true, force: true }); }
  };
  cases.push(
    ["a log with colour codes, new gh", throughGh("new"), "true 7 true true"],
    ["a log with colour codes, old gh", throughGh("old"), "true 7 true true"],
    ["a log that is gone is an error, not an empty log", throughGh("none"), "error 1"],
  );
  // What is posted, and the last look.
  const answerOf = (state, more = {}) => ({ state, number: 7, head: H, why: "", rows: [], changes: [], blocks: [], ...more });
  const shown = (state) => { const b = checkBody(answerOf(state)); return `${b.status} ${b.conclusion ?? "-"}`; };
  const END = Date.parse("2026-12-31T12:00:00Z");
  // `replies`: what GitHub answers to each call in turn; "ok" takes it, "throw" refuses it, else the record it returns.
  const talk = (old, a, ...replies) => {
    const said = [];
    try {
      postWith((m, path, b) => {
        said.push(`${m} ${b.status} ${b.conclusion ?? "-"}`);
        const reply = replies.shift() ?? "ok";
        if (reply === "throw") throw new Error("HTTP 422");
        return reply === "ok" ? { id: 9, status: b.status, conclusion: b.conclusion ?? null } : { id: 9, ...reply };
      }, repo, a, old);
    } catch { said.push("ERROR"); }
    return said.join(", ");
  };
  const OLD = { id: 9 }, kept = { status: "completed", conclusion: "success" }, half = { status: "in_progress", conclusion: "success" };
  const seen = (p) => answerOf("green", { number: p.number, head: p.head.sha });
  const looked = (numbers, over) => {
    const { answers, failed } = look(numbers.map((n) => ({ ...pull({ head: { sha: String(n).repeat(40) } }), number: n })), { repo, posting: true, fetched: () => true, evaluate: seen, say: () => {}, ...over });
    return `${failed ? "failed: " : ""}${[...answers.values()].map((same) => `${worst(same).number} ${worst(same).state}`).join(", ")}`;
  };
  const pull = (over = {}) => ({ state: "open", head: { sha: H }, base: { ref: "main", repo: { full_name: repo } }, auto_merge: null, ...over });
  const last = (over) => mergeStop({ repo, head: H, before: pull(), after: pull(), mainRead: O, mainNow: O, answer: answerOf("green"), now: END - 1, ...over }) || "go";
  const excepted = answerOf("excepted", { ends: END });
  const hits = (text, name = "x.yml") => impostors(name, text).length;
  cases.push(
    ["posted: green", shown("green"), "completed success"],
    ["posted: a signed exception", shown("excepted"), "completed success"],
    ["posted: red", shown("red"), "completed failure"],
    ["posted: waiting is unfinished, never grey", shown("waiting"), "in_progress -"],
    ["posted: an unknown state is red", shown("other"), "completed failure"],
    ["the end of an exception is in the answer", String(checkBody(excepted).output.summary.startsWith("Valid until: 2026-12-31T12:00:00.000Z")), "true"],
    ["a new answer", talk(null, answerOf("green")), "POST completed success"],
    ["waiting again after a green", talk(OLD, answerOf("waiting")), "PATCH in_progress -"],
    ["GitHub keeps the old green: it is made red", talk(OLD, answerOf("waiting"), kept), "PATCH in_progress -, PATCH completed failure"],
    ["GitHub refuses to open it again: it is made red", talk(OLD, answerOf("waiting"), "throw"), "PATCH in_progress -, PATCH completed failure"],
    ["open again but still a success: it is made red", talk(OLD, answerOf("waiting"), half), "PATCH in_progress -, PATCH completed failure"],
    ["the red is refused too: the job fails", talk(OLD, answerOf("waiting"), "throw", "throw"), "PATCH in_progress -, PATCH completed failure, ERROR"],
    ["the red isn't taken: the job fails", talk(OLD, answerOf("waiting"), "throw", kept), "PATCH in_progress -, PATCH completed failure, ERROR"],
    ["the red isn't finished: the job fails", talk(OLD, answerOf("waiting"), kept, { status: "in_progress", conclusion: "failure" }), "PATCH in_progress -, PATCH completed failure, ERROR"],
    ["a red answer that is refused once is tried again", talk(OLD, answerOf("red"), "throw"), "PATCH completed failure, PATCH completed failure"],
    ["a first answer that is refused: the job fails", talk(null, answerOf("green"), "throw"), "POST completed success, ERROR"],
    ["a first waiting answer that comes back as success is made red", talk(null, answerOf("waiting"), kept), "POST in_progress -, PATCH completed failure"],
    ["the fetch breaks off for one of two: red for it, the other goes on", looked([1, 2], { fetched: (p) => { if (p.number === 1) throw new Error("fetch"); return true; } }), "failed: 1 red, 2 green"],
    ["reading breaks off for one of two", looked([1, 2], { evaluate: (p) => { if (p.number === 1) throw new Error("HTTP 502"); return seen(p); } }), "failed: 1 red, 2 green"],
    ["the fetch breaks off for one of two with the same head: the worst is posted", looked([1, 1], { fetched: (() => { let n = 0; return () => { n += 1; if (n === 1) throw new Error("fetch"); return true; }; })() }), "failed: 1 red"],
    ["a newer head is a skip, not a red", looked([1, 2], { fetched: (p) => p.number !== 1 }), "2 green"],
    ["without posting a break-off stays an error", (() => { try { return looked([1], { posting: false, fetched: () => { throw new Error("fetch"); } }); } catch (e) { return `threw ${e.message}`; } })(), "threw fetch"],
    ["results that can't be read are posted red", checkBody(unread({ number: 7, head: { sha: H } }, new Error("HTTP 502"))).conclusion, "failure"],
    ["two pull requests, one head: the worst stands", worst([answerOf("green"), answerOf("red"), answerOf("waiting")]).state, "red"],
    ["two pull requests, one head: waiting before excepted", worst([excepted, answerOf("waiting")]).state, "waiting"],
    ["by hand: a closed pull request", notPostable(pull({ state: "closed" }), repo), "it isn't open"],
    ["by hand: another base", notPostable(pull({ base: { ref: "x", repo: { full_name: repo } } }), repo), "it doesn't go into main"],
    ["by hand: open into main", notPostable(pull(), repo), ""],
    ["last look: green", last({}), "go"],
    ["last look: another head", last({ after: pull({ head: { sha: O } }) }), `the head is ${O}, not ${H}`],
    ["last look: main moved", last({ mainNow: H }), "main moved during the look"],
    ["last look: waiting", last({ answer: answerOf("waiting") }), "the answer is waiting"],
    ["last look: red", last({ answer: answerOf("red") }), "the answer is red"],
    ["last look: closed meanwhile", last({ after: pull({ state: "closed" }) }), "it isn't open"],
    ["last look: an exception that holds", last({ answer: excepted }), "go"],
    ["last look: an exception that has just ended", last({ answer: excepted, now: END }), "the exception has ended"],
    ["last look: an exception without an end", last({ answer: answerOf("excepted") }), "the exception has ended"],
    ["last look: an exception with auto-merge", last({ answer: excepted, after: pull({ auto_merge: {} }) }), "auto-merge is on, and an exception could end before it merges"],
    ["last look: green with auto-merge", last({ after: pull({ auto_merge: {} }) }), "go"],
    ["another workflow writes checks", String(hits("permissions:\n  checks: write\n")), "1"],
    ["another workflow writes checks, in braces and quotes", String(hits("permissions: { contents: read, 'checks': 'write' }")), "1"],
    ["another workflow writes statuses", String(hits("permissions:\n  statuses: write\n")), "1"],
    ["another workflow writes everything", String(hits("permissions: write-all")), "1"],
    ["a job key full-tests", String(hits("jobs:\n  full-tests:\n")), "1"],
    ["a job called full-tests", String(hits('jobs:\n  a:\n    name: "full-tests"\n')), "1"],
    ["a matrix value full-tests", String(hits("        name: [a, full-tests]")), "1"],
    ["reading checks, a comment and longer names are fine", String(hits("permissions:\n  checks: read # checks: write\n# full-tests\n  daily-full-tests:\n    run: node scripts/full-tests.mjs")), "0"],
    ["another workflow may start workflows", String(hits("permissions:\n  actions: write\n")), "1"],
    ["the report may not either", String(hits("permissions: { actions: write, checks: write }", "full-tests-report.yml")), "1"],
    ["the report with every right", String(hits("permissions: write-all", "full-tests-report.yml")), "1"],
    ["the nightly start with every right", String(hits("permissions: write-all", "daily-full-tests.yml")), "1"],
    ["the nightly start may, and nothing else", String(hits("actions: write\nchecks: write", "daily-full-tests.yml")), "1"],
    ["reading runs is fine", String(hits("  actions: read")), "0"],
    ["the report itself may", String(hits("checks: write", "full-tests-report.yml")), "0"],
  );
  let bad = 0;
  for (const [name, got, want] of cases) { if (got !== want) bad += 1; console.log(`${got === want ? "PASS" : "FAIL"}  ${name}${got === want ? "" : `: ${got}, expected ${want}`}`); }
  console.log(`full-test gate self-test: ${cases.length - bad}/${cases.length} cases`);
  process.exit(bad ? 1 : 0);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const args = process.argv.slice(2);
  if (args.includes("--selftest")) selftest();
  else if (args.includes("--check")) check();
  else main(args);
}
