#!/usr/bin/env node
/**
 * Reads the results of the four long test workflows for a pull request and says whether they allow a merge
 * (osra#2100 8180739817, step B, with Codex's four conditions in 8180777585). `verified-gate` reads the label
 * and the signatures; until now nothing read the test results.
 *
 * REPORT ONLY for now: the answer is posted as a grey (`neutral`) check run named `full-tests`. It blocks nothing.
 *
 * What counts as a result for head H, per workflow:
 *   - H must contain the current base. A pull request run tests H joined with the base of that moment. That base is
 *     an ancestor of today's base, so once H contains today's base the joined tree IS H's own tree, for old runs of
 *     H too. Behind the base, nothing counts and the answer is "waiting". A run from before the pull request changed
 *     its base branch doesn't count either: it may have been joined with something else.
 *   - A pull_request run of H itself, or a run started by hand on a commit of this repository with exactly H's tree.
 *     The same tree means the same workflow file too. A pull request run of ANOTHER head never counts.
 *   - A workflow with inputs counts by hand only under its exact full title (`run-name`), so an emulator-only run, a
 *     special mode, a filter or a promotion never counts.
 *   - The NEWEST counted run decides. An early green never hides a later red. A cancelled run is passed over, unless
 *     a required job in it had already failed.
 *   - Every required job must be there and `success`. Missing, skipped, cancelled and red are all "no".
 *
 * Which jobs are required comes from scripts/full-test-jobs.json on main. Only a pull request that changes that
 * file is judged by its own copy, read as data and never run, and every difference is printed for its readers.
 * `--check` (workflow-lint) keeps the file equal to the workflow files, so neither can change alone.
 *
 * Usage: node scripts/full-test-gate.mjs --selftest | --check
 *        node scripts/full-test-gate.mjs --pr <number> [--post]
 *        node scripts/full-test-gate.mjs --pr <number> --base <commit>   look back at a merged one; never posts
 *        node scripts/full-test-gate.mjs --sha <commit> [--post]   every open pull request with that head or tree
 */
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { covered, parsePaths } from "./check-ci-paths.mjs";

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const TABLE = "scripts/full-test-jobs.json";
const CHECK_NAME = "full-tests";
const WF = ".github/workflows/";
const NEEDS = ["always", "paths", "main", "manual"];
const RED = new Set(["failure", "timed_out", "startup_failure", "action_required"]);

/** The job names a workflow owes for these changed files. */
export function requiredJobs(entry, files) {
  const reached = entry.paths ? files.some((f) => new RegExp(entry.paths).test(f)) : false;
  return Object.values(entry.jobs).flatMap((j) => (j.need === "always" || (j.need === "paths" && reached) ? j.names : []));
}

/** Can this run be evidence for the head at all? Returns "" or the reason why not. */
export function whyNot(run, { repo, head, tree, workflow, entry, baseChangedAt }) {
  if (run.repo !== repo) return "another repository";
  if (run.path.split("@")[0] !== WF + workflow) return "another workflow";
  if (run.event === "pull_request") {
    if (run.headSha !== head) return "a pull request run of another head";
    if (baseChangedAt && run.createdAt <= baseChangedAt) return "from before the pull request changed its base branch";
    return "";
  }
  if (run.event !== "workflow_dispatch") return `event ${run.event}`;
  if (run.headRepo !== repo) return "started on a fork";
  if (run.tree !== tree) return "another tree";
  if (run.branch === "main") return "a run on main can publish";
  if (entry.fullTitle && run.title !== entry.fullTitle) return "not a full run (its title doesn't say so)";
  return "";
}

/** One workflow: `runs` with their jobs, in any order. */
export function judge(runs, required, ctx) {
  const notes = [];
  const usable = [];
  for (const run of runs) {
    const why = whyNot(run, ctx);
    if (why) notes.push(`run ${run.id} doesn't count: ${why}`);
    else usable.push(run);
  }
  usable.sort((a, b) => (a.startedAt < b.startedAt ? 1 : a.startedAt > b.startedAt ? -1 : b.id - a.id));
  for (const run of usable) {
    const at = `run ${run.id}, attempt ${run.attempt}`;
    const by = new Map();
    for (const j of run.jobs) by.set(j.name, [...(by.get(j.name) ?? []), j]);
    const failed = run.jobs.filter((j) => RED.has(j.conclusion)).map((j) => j.name);
    if (failed.length) return { state: "red", why: `${at}: failed: ${failed.join("; ")}`, notes };
    if (run.status !== "completed") return { state: "waiting", why: `${at} is still going`, notes };
    if (run.conclusion === "cancelled") { notes.push(`${at} was cancelled`); continue; }
    const bad = required.filter((n) => !(by.get(n)?.length && by.get(n).every((j) => j.conclusion === "success")))
      .map((n) => `${n}: ${by.has(n) ? by.get(n).map((j) => j.conclusion).join("/") : "missing"}`);
    if (bad.length) return { state: "red", why: `${at}: ${bad.join("; ")}`, notes };
    if (run.conclusion !== "success") return { state: "red", why: `${at} ended as ${run.conclusion}`, notes };
    return { state: "green", why: `${at}: ${required.length} required job(s) green`, notes };
  }
  return { state: "red", why: "no full run for this tree", notes };
}

/** The whole answer. `needed` = [{workflow, entry, runs}] for the workflows whose paths the change touches. */
export function decide({ containsBase, files, needed, ctx }) {
  if (needed.length === 0) return { state: "green", rows: [], why: "the change touches none of the four workflows' paths" };
  if (!containsBase) return { state: "waiting", rows: [], why: "the branch doesn't contain the current base; no result counts before it does" };
  const rows = needed.map(({ workflow, entry, runs }) =>
    ({ workflow, ...judge(runs, requiredJobs(entry, files), { ...ctx, workflow, entry }) }));
  const state = rows.some((r) => r.state === "red") ? "red" : rows.some((r) => r.state === "waiting") ? "waiting" : "green";
  return { state, rows, why: "" };
}

/** Jobs that one table owes and the other doesn't. */
export function tableChanges(before, after) {
  const flat = (t) => new Set(Object.entries(t).flatMap(([w, e]) => Object.values(e.jobs).flatMap((j) => j.names.map((n) => `${w}: ${n} [${j.need}${j.need === "paths" ? ` ${e.paths}` : ""}]`))));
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
  if (entry.paths && !text.includes(`'${entry.paths}'`)) say("the scope step's pattern differs from \"paths\" in the table");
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

function evaluate(repo, pr, lookBack) {
  const head = pr.head.sha, base = lookBack ?? `origin/${pr.base.ref}`;
  const mainTable = JSON.parse(readFileSync(join(ROOT, TABLE), "utf8"));
  const files = git("-c", "core.quotepath=off", "diff", "--name-only", "--no-renames", `${base}...${head}`).split("\n").filter(Boolean);
  let table = mainTable, changes = [];
  if (files.includes(TABLE)) {
    const own = show(head, TABLE);
    if (own) { table = JSON.parse(own); changes = tableChanges(mainTable, table); }
  }
  const timeline = pages(`repos/${repo}/issues/${pr.number}/events`, undefined, 30);
  const baseChangedAt = timeline.filter((e) => e.event === "base_ref_changed").map((e) => e.created_at).sort().at(-1);
  const tree = git("rev-parse", `${head}^{tree}`);
  const containsBase = isAncestor(base, head);
  const since = new Date(Date.now() - 14 * 864e5).toISOString().slice(0, 10);
  const needed = [];
  // main's workflows as well as the table's: a pull request can't leave a workflow out by editing its own copy.
  for (const workflow of new Set([...Object.keys(mainTable), ...Object.keys(table)])) {
    const lists = [show(base, WF + workflow), show(head, WF + workflow)].filter(Boolean).map((t) => parsePaths(t).pull_request ?? ["**"]);
    if (!files.some((f) => lists.some((globs) => covered(f, globs)))) continue;
    const entry = table[workflow] ?? mainTable[workflow];
    let runs = [];
    if (containsBase) {
      const seen = new Map();
      const pick = (x) => x.workflow_runs;
      for (const r of pages(`repos/${repo}/actions/workflows/${workflow}/runs?head_sha=${head}`, pick)) seen.set(r.id, shape(r));
      for (const r of pages(`repos/${repo}/actions/workflows/${workflow}/runs?event=workflow_dispatch&created=%3E%3D${since}`, pick)) if (r.head_commit?.tree_id === tree) seen.set(r.id, shape(r));
      runs = [...seen.values()];
      const ctx = { repo, head, tree, workflow, entry, baseChangedAt };
      for (const r of runs) r.jobs = whyNot(r, ctx) ? [] : pages(`repos/${repo}/actions/runs/${r.id}/jobs?filter=latest`, (x) => x.jobs).map((j) => ({ name: j.name, conclusion: j.conclusion }));
    }
    needed.push({ workflow, entry, runs });
  }
  return { ...decide({ containsBase, files, needed, ctx: { repo, head, tree, baseChangedAt } }), changes, head, number: pr.number };
}

function report(a) {
  const lines = [`${a.state.toUpperCase()} for #${a.number} at ${a.head}${a.why ? `: ${a.why}` : ""}`];
  for (const r of a.rows) { lines.push(`- ${r.workflow}: ${r.state.toUpperCase()}, ${r.why}`); for (const n of r.notes) lines.push(`    ${n}`); }
  if (a.changes.length) lines.push("This pull request changes which jobs are required. Its readers must agree:", ...a.changes.map((c) => `- ${c}`));
  return lines.join("\n");
}

function post(repo, a) {
  const body = {
    name: CHECK_NAME, head_sha: a.head, status: "completed", conclusion: "neutral",
    output: { title: `Report only: would be ${a.state}`, summary: report(a).slice(0, 60000) },
  };
  // One check per head, brought up to date, so an old answer never stands beside a new one.
  const old = api(`repos/${repo}/commits/${a.head}/check-runs?check_name=${CHECK_NAME}&filter=latest`).check_runs.find((c) => c.app?.slug === "github-actions");
  if (old) delete body.head_sha;
  run("gh", ["api", "-X", old ? "PATCH" : "POST", `repos/${repo}/check-runs${old ? `/${old.id}` : ""}`, "--input", "-"], { input: JSON.stringify(body) });
}

function main(args) {
  const value = (flag) => (args.includes(flag) ? args[args.indexOf(flag) + 1] : null);
  const repo = process.env.REPO ?? "handfulofluck-lab/osra";
  const pr = value("--pr"), sha = value("--sha"), lookBack = value("--base");
  if (pr ? !/^\d+$/.test(pr) : !/^[0-9a-f]{40}$/.test(sha ?? "")) { console.error("give --pr <number> or --sha <full commit>"); process.exit(2); }
  if (lookBack && (!/^[0-9a-f]{40}$/.test(lookBack) || args.includes("--post"))) { console.error("--base takes a full commit and never posts"); process.exit(2); }
  let list;
  if (pr) list = [api(`repos/${repo}/pulls/${pr}`)];
  else {
    const tree = api(`repos/${repo}/git/commits/${sha}`).tree.sha;
    const treeOf = (s) => { try { return run("git", ["-C", ROOT, "rev-parse", "--verify", "-q", `${s}^{tree}`], { stdio: ["pipe", "pipe", "ignore"] }).trim(); } catch { return null; } };
    list = pages(`repos/${repo}/pulls?state=open&base=main`).filter((p) => p.head.sha === sha || treeOf(p.head.sha) === tree);
  }
  if (!list.length) console.log("no open pull request has this head or tree");
  for (const p of list) {
    git("fetch", "-q", "--no-tags", "origin", `+refs/heads/${p.base.ref}:refs/remotes/origin/${p.base.ref}`, `+refs/pull/${p.number}/head:refs/full-tests/${p.number}`);
    const now = git("rev-parse", `refs/full-tests/${p.number}`);
    if (now !== p.head.sha) { console.log(`#${p.number} has a newer head; its own run answers`); continue; }
    const a = evaluate(repo, p, lookBack);
    console.log(report(a));
    if (args.includes("--post")) post(repo, a);
  }
}

function check() {
  const table = JSON.parse(readFileSync(join(ROOT, TABLE), "utf8"));
  const problems = Object.entries(table).flatMap(([w, e]) => (existsSync(join(ROOT, WF, w)) ? checkEntry(w, e, readFileSync(join(ROOT, WF, w), "utf8")) : [`${w}: missing`]));
  for (const w of ["ios-ci.yml", "child-android.yml", "agent-desktop.yml", "parent-app.yml"]) if (!table[w]) problems.push(`${w} is not in ${TABLE}`);
  for (const p of problems) console.log(`ERROR ${p}`);
  console.log(`full-test table: ${Object.keys(table).length} workflow(s), ${problems.length} problem(s)`);
  process.exit(problems.length ? 1 : 0);
}

function selftest() {
  const table = JSON.parse(readFileSync(join(ROOT, TABLE), "utf8"));
  const H = "a".repeat(40), O = "b".repeat(40), repo = "o/r";
  const base = { repo, head: H, tree: "T" };
  const ok = (names) => names.map((name) => ({ name, conclusion: "success" }));
  const make = (workflow, names, over = {}) => ({
    id: 1, attempt: 1, event: "pull_request", status: "completed", conclusion: "success", title: "a change", branch: "x/y", headSha: H, tree: "T",
    path: WF + workflow, repo, headRepo: repo, createdAt: "2026-12-29T10:00:00Z", startedAt: over.createdAt ?? "2026-12-29T10:00:00Z", jobs: ok(names), ...over,
  });
  const A = "child-android.yml", W = "agent-desktop.yml", P = "parent-app.yml", I = "ios-ci.yml";
  const file = { [A]: "apps/child-android/x.kt", [W]: "apps/agent-desktop/x.cs", [P]: "apps/parent-app/lib/x.dart", [I]: "apps/parent-app/ios/x.swift" };
  const need = (w, files = [file[w]]) => requiredJobs(table[w], files);
  const ask = (w, runs, { files = [file[w]], containsBase = true, ctx = {} } = {}) => decide({ containsBase, files, needed: [{ workflow: w, entry: table[w], runs }], ctx: { ...base, ...ctx } }).state;
  const later = { id: 2, createdAt: "2026-12-29T11:00:00Z", startedAt: "2026-12-29T11:00:00Z" };
  const hand = { event: "workflow_dispatch", headSha: O, title: "Child Android (full)" };
  const without = (w, name, conclusion) => need(w).filter((n) => conclusion || n !== name).map((n) => ({ name: n, conclusion: n === name ? conclusion : "success" }));
  const red = (w) => ({ conclusion: "failure", jobs: without(w, need(w)[0], "failure") });
  const cases = [
    ["a green pull request run of the head", ask(A, [make(A, need(A))]), "green"],
    ["main-only and manual jobs aren't owed", need(A).join() + need(I).length, "child-android,child-android-emulator2"],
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
    ["a run from before the base branch was changed", ask(A, [make(A, need(A))], { ctx: { baseChangedAt: "2026-12-29T10:30:00Z" } }), "red"],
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
    ["a change that touches none of the four", decide({ containsBase: false, files: ["docs/x.md"], needed: [], ctx: base }).state, "green"],
    ["one green and one red workflow", decide({ containsBase: true, files: Object.values(file), needed: [{ workflow: A, entry: table[A], runs: [make(A, need(A))] }, { workflow: W, entry: table[W], runs: [] }], ctx: base }).state, "red"],
  ];
  // The table against the workflow files: each change on one side alone is found.
  const wf = readFileSync(join(ROOT, WF, W), "utf8"), ios = readFileSync(join(ROOT, WF, I), "utf8");
  const found = (w, text, entry = table[w]) => (checkEntry(w, entry, text).length ? "found" : "clean");
  const swap = (text, a, b) => { if (!text.includes(a)) throw new Error(`fixture is out of date: ${a}`); return text.replace(a, b); };
  const removed = structuredClone(table); delete removed[W].jobs["web-filter"];
  cases.push(
    ["the table equals the Windows workflow", found(W, wf), "clean"],
    ["a matrix part taken out of the workflow", found(W, swap(wf, "part: [web-filter, tray, lock-screen, lock-help]", "part: [web-filter, tray]")), "found"],
    ["a job taken out of the table", found(W, wf, removed[W]), "found"],
    ["an `if` that switches a job off", found(W, swap(wf, "  web-filter:\n", "  web-filter:\n    if: false\n")), "found"],
    ["a scope pattern that was narrowed", found(I, swap(ios, "'^apps/child-ios/|", "'^apps/child-ios/Sources/|")), "found"],
    ["a removed job is named to the readers", tableChanges(table, removed)[0]?.slice(0, 37), "REMOVED agent-desktop.yml: web-filter"],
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
