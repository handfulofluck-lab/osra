/**
 * Two things scripts/full-test-gate.mjs needs before it may ever block (Codex on #2535, 8181163688):
 *
 * 1. `weaker`: does a pull request ask less of the tests than main does? Jobs are compared by their key and matrix
 *    values. For every job a pull request owes today, its head, conditions and steps must still be there word for
 *    word. More jobs, matrix values, steps and paths are free. Everything else is a change that needs an exception,
 *    also one that turns out harmless: a script can't tell, two readers can.
 * 2. `exceptionsFrom` and `matches`: an exception is a comment that names one exact case. It holds only for that head
 *    and tree, that run and attempt, that job and exactly those failed rows with that number of passed ones, until it
 *    expires. It needs the signatures of an R3 change (two members who are not the author, one of another model
 *    family, one security key), each with the same block of its own. The red result stays visible.
 *
 *   Full-test-exception: rows            Full-test-exception: weaker
 *   Head: <full commit>                  Head: <full commit>
 *   Tree: <full tree>                    Tree: <full tree>
 *   Run: <id> attempt <n>                Change: <a line as the check printed it>
 *   Workflow: agent-desktop.yml          Expires: 2026-12-31T12:00:00Z
 *   Job: <name with its matrix>
 *   Passed: <number>                     — <Name>
 *   Failed: <row, one line each>
 *   Expires: 2026-12-31T12:00:00Z
 *
 *   — <Name>
 *
 * Like a signature it counts only outside code blocks and quotes, from the agent account (Ahmed's from Ahmed's own),
 * and never after an edit.
 */
import { decide as policy, parseSignatures } from "./verified-gate-policy.mjs";

export const LONGEST_DAYS = 3;
const SIGNER_LOGIN = "handfulofluck-lab", KEY_LOGIN = "ahmedyusseff", KEY_NAME = "Ahmed";

// ---- 1. weaker ----

const unquote = (v) => v.trim().replace(/^(["'])(.*)\1$/, "$2");

/** A workflow file in pieces: what stands before `jobs:`, and per job its head, matrix and steps. No comments. */
export function pieces(text) {
  const before = [], jobs = {};
  let part = "before", job = null, step = null;
  for (const line of text.split(/\r?\n/).map((l) => l.trimEnd())) {
    if (/^\s*(#|$)/.test(line)) continue;
    if (/^\S/.test(line)) { part = line === "jobs:" ? "jobs" : "before"; job = null; if (part === "jobs") continue; }
    if (part === "before") { before.push(line); continue; }
    const key = line.match(/^ {2}([A-Za-z0-9_-]+):$/);
    if (key) { job = jobs[key[1]] = { head: [], matrix: {}, steps: [] }; step = null; continue; }
    if (!job) { before.push(line); continue; }
    if (/^ {4}\S/.test(line)) step = line === "    steps:" ? [] : null;
    if (step === null) {
      const axis = line.match(/^ {8}([A-Za-z0-9_-]+): \[([^\]]*)\]$/);
      if (axis && !["include", "exclude"].includes(axis[1])) job.matrix[axis[1]] = axis[2].split(",").map(unquote);
      else job.head.push(line);
    } else if (/^ {6}- /.test(line)) { step = [line]; job.steps.push(step); }
    else step.push(line);
  }
  return { before, jobs };
}

const stepName = (step) => (step.find((l) => /^ {6,8}(- )?name: /.test(l)) ?? step[0]).replace(/^\s*(- )?(name: )?/, "").slice(0, 90);

/** What the head's copy of a workflow asks less than main's, for the jobs `owed`. Lines a person can read. */
export function weaker(workflow, mainText, headText, owed) {
  if (mainText === headText) return [];
  if (headText === null) return [`${workflow}: the file is gone`];
  const a = pieces(mainText), b = pieces(headText), out = [];
  const say = (m) => out.push(`${workflow}: ${m}`);
  // Only one more positive path may be added in front of the jobs.
  let at = 0;
  const ignores = b.before.some((l) => /-ignore:/.test(l));
  for (const line of b.before) {
    if (line === a.before[at]) at += 1;
    else if (ignores || !/^ {6}- (["']?)[^!"'\s][^"']*\1$/.test(line)) say(`new line before the jobs: ${line.trim()}`);
  }
  if (at < a.before.length) say(`gone or changed before the jobs: ${a.before[at].trim()}`);
  for (const key of owed) {
    const x = a.jobs[key], y = b.jobs[key];
    if (!x) continue;
    if (!y) { say(`job ${key} is gone`); continue; }
    if (x.head.join("\n") !== y.head.join("\n")) {
      const gone = x.head.filter((l) => !y.head.includes(l)), more = y.head.filter((l) => !x.head.includes(l));
      say(`job ${key}: its head changed: ${[...gone.map((l) => `-${l.trim()}`), ...more.map((l) => `+${l.trim()}`)].join(" ") || "another order"}`);
    }
    const axes = new Set([...Object.keys(x.matrix), ...Object.keys(y.matrix)]);
    for (const axis of axes) {
      if (!x.matrix[axis] || !y.matrix[axis]) { say(`job ${key}: matrix ${axis} was ${x.matrix[axis] ? "removed" : "added"}`); continue; }
      const gone = x.matrix[axis].filter((v) => !y.matrix[axis].includes(v));
      if (gone.length) say(`job ${key}: matrix ${axis} lost ${gone.join(", ")}`);
    }
    // main's steps must all be there, unchanged and in the same order.
    let from = 0;
    for (const s of x.steps) {
      const found = y.steps.findIndex((t, i) => i >= from && t.join("\n") === s.join("\n"));
      if (found < 0) say(`job ${key}: step gone, moved or changed: ${stepName(s)}`);
      else from = found + 1;
    }
  }
  return out;
}

// ---- 2. exceptions ----

/** Rows of a Windows test log. null unless the log names every failed row and its own total agrees. */
export function rowsFrom(log) {
  const lines = String(log).replace(/\x1b\[[\d;]*m/g, "").split(/\r?\n/).map((l) => l.replace(/^\uFEFF?\d{4}-\d\d-\d\dT[\d:.]+Z /, ""));
  const failed = lines.filter((l) => l.startsWith("FAIL: ")).map((l) => l.slice(6).trim());
  const totals = new Set(lines.map((l) => l.match(/(?:^|\s)(\d+) rows failed:|test failed in (\d+) rows:/)).filter(Boolean).map((m) => Number(m[1] ?? m[2])));
  if (!failed.length || totals.size !== 1 || !totals.has(failed.length)) return null;
  return { failed: failed.sort(), passed: lines.filter((l) => l.startsWith("PASS: ")).length };
}

/** The exception blocks in these comments, each with its signer. A block with a missing or doubled field is dropped. */
export function exceptionsFrom(comments) {
  const out = [];
  for (const c of comments) {
    if (![SIGNER_LOGIN, KEY_LOGIN].includes(c.login) || c.created !== c.updated) continue;
    // The merge policy's own reading of who signed, so the two can't differ.
    const name = parseSignatures(`Verified-sha: ${"0".repeat(40)}\n${c.body}`, c.app)[0]?.name;
    if (!name || (name === KEY_NAME) !== (c.login === KEY_LOGIN)) continue;
    let fenced = false;
    const lines = String(c.body).split(/\r?\n/).filter((l) => { if (/^\s*(```|~~~)/.test(l)) { fenced = !fenced; return false; } return !fenced; });
    const all = (key) => lines.filter((l) => l.startsWith(`${key}: `)).map((l) => l.slice(key.length + 2).trim());
    const one = (key) => (all(key).length === 1 ? all(key)[0] : "");
    const e = { name, created: c.created, kind: one("Full-test-exception"), head: one("Head"), tree: one("Tree"), expires: one("Expires") };
    if (e.kind === "rows") Object.assign(e, { run: one("Run"), workflow: one("Workflow"), job: one("Job"), passed: one("Passed"), items: all("Failed").sort() });
    else if (e.kind === "weaker") e.items = all("Change").sort();
    else continue;
    if (Object.values(e).some((v) => v === "") || !e.items.length) continue;
    out.push(e);
  }
  return out;
}

const same = (a, b) => a.length === b.length && a.every((x, i) => x === b[i]);

/**
 * Do these exceptions allow exactly this case? `pr` = {headRef, kimiCommits, files, head, tree}.
 * Returns the names that did, with `ends` (when the exception stops counting), or null.
 */
export function matches(exceptions, wanted, pr, now) {
  const valid = exceptions.filter((e) => {
    const ends = Date.parse(e.expires), made = Date.parse(e.created);
    return /^\d{4}-\d\d-\d\dT\d\d:\d\d(:\d\d)?Z$/.test(e.expires) && ends > now && ends - made <= LONGEST_DAYS * 864e5 &&
      e.kind === wanted.kind && e.head === pr.head && e.tree === pr.tree && same(e.items, [...wanted.items].sort()) &&
      (wanted.kind === "weaker" || (e.run === wanted.run && e.workflow === wanted.workflow && e.job === wanted.job && e.passed === String(wanted.passed)));
  });
  const names = valid.map((e) => e.name);
  const verdict = policy({ headRef: pr.headRef, kimiCommits: pr.kimiCommits, labels: ["risk:R3"], files: ["docs/exception.md"],
    signatures: names.map((name) => ({ kind: "verify", name })) });
  if (!verdict.ok) return null;
  // It ends when the first counted signature ends. A member who signed twice counts until the later end.
  const counted = [...new Set(verdict.counted)];
  const ends = Math.min(...counted.map((n) => Math.max(...valid.filter((e) => e.name === n).map((e) => Date.parse(e.expires)))));
  return Object.assign(counted, { ends });
}

/** The block a reader would sign, ready to copy. */
export function blockFor(wanted, pr) {
  return [`Full-test-exception: ${wanted.kind}`, `Head: ${pr.head}`, `Tree: ${pr.tree}`,
    ...(wanted.kind === "rows" ? [`Run: ${wanted.run}`, `Workflow: ${wanted.workflow}`, `Job: ${wanted.job}`, `Passed: ${wanted.passed}`, ...wanted.items.map((i) => `Failed: ${i}`)]
      : wanted.items.map((i) => `Change: ${i}`)),
    `Expires: <at most ${LONGEST_DAYS} days from now, like 2026-12-31T12:00:00Z>`, "", "— <Name>"].join("\n");
}
