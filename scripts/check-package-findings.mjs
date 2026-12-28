#!/usr/bin/env node
/**
 * Turns red when a package we ship has a known high or critical security finding that nobody has looked at.
 * The scan of the finished server image reads the operating system's packages only, not ours from npm.
 *
 * `scripts/package-findings-accepted.json` lists the findings that were read against our code and accepted for a
 * time. Each names the advisory, the exact installed version it was read for, and the day the acceptance ends. A
 * new finding, another version and an ended acceptance are all red. The reasons are not in this public
 * repository; they are on the private security issue.
 *
 * Usage: node scripts/check-package-findings.mjs [--selftest]
 * Exit 0 green, 1 a finding needs a person, 2 the audit itself gave no usable answer.
 */
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";

const ACCEPTED = new URL("package-findings-accepted.json", import.meta.url);
const SERIOUS = new Set(["high", "critical"]);
const DAY = /^\d{4}-\d{2}-\d{2}$/;

/** @returns {{ errors: string[], notes: string[] }} */
export function judge(audit, accepted, today) {
  const errors = [];
  const notes = [];
  const used = new Set();
  for (const a of accepted) {
    if (!a.id || !a.package || !a.version || !DAY.test(a.until ?? "")) errors.push(`incomplete entry in the accepted list: ${JSON.stringify(a)}`);
  }
  for (const f of Object.values(audit.advisories)) {
    if (!SERIOUS.has(f.severity)) continue;
    for (const version of new Set(f.findings.map((x) => x.version))) {
      const name = `${f.severity} ${f.github_advisory_id} in ${f.module_name} ${version}`;
      const entry = accepted.find((a) => a.id === f.github_advisory_id && a.package === f.module_name && a.version === version);
      if (!entry) errors.push(`${name}: update the package, or have it read against our code and accepted`);
      else if (!(today <= entry.until)) errors.push(`${name}: the acceptance ended on ${entry.until}`);
      if (entry) used.add(entry);
    }
  }
  for (const a of accepted) if (!used.has(a)) notes.push(`${a.id} (${a.package} ${a.version}) is no longer reported: remove it from the accepted list`);
  return { errors, notes };
}

/** `pnpm audit` exits 1 when it finds something, so its output decides, not its exit code. */
export function readAudit(stdout) {
  let audit;
  try {
    audit = JSON.parse(stdout);
  } catch {
    return null;
  }
  const looked = audit?.metadata?.dependencies ?? audit?.metadata?.totalDependencies;
  return audit?.advisories && looked > 0 ? audit : null;
}

function selftest() {
  const finding = (id, severity = "high", version = "1.0.0") => ({ github_advisory_id: id, module_name: "p", severity, findings: [{ version, paths: [] }] });
  const audit = (...f) => ({ advisories: Object.fromEntries(f.map((x, i) => [i, x])), metadata: { dependencies: 3 } });
  const ok = { id: "GHSA-a", package: "p", version: "1.0.0", until: "2027-01-31" };
  const rows = [
    ["nothing found", judge(audit(), [], "2026-12-25"), 0, 0],
    ["a new high finding", judge(audit(finding("GHSA-a")), [], "2026-12-25"), 1, 0],
    ["a new critical finding", judge(audit(finding("GHSA-a", "critical")), [], "2026-12-25"), 1, 0],
    ["a moderate finding", judge(audit(finding("GHSA-a", "moderate")), [], "2026-12-25"), 0, 0],
    ["accepted, on its last day", judge(audit(finding("GHSA-a")), [ok], "2027-01-31"), 0, 0],
    ["accepted, one day too late", judge(audit(finding("GHSA-a")), [ok], "2027-02-01"), 1, 0],
    ["accepted for another version", judge(audit(finding("GHSA-a", "high", "1.0.1")), [ok], "2026-12-25"), 1, 1],
    ["two versions, one accepted", judge(audit({ ...finding("GHSA-a"), findings: [{ version: "1.0.0" }, { version: "2.0.0" }] }), [ok], "2026-12-25"), 1, 0],
    ["accepted, gone", judge(audit(), [ok], "2026-12-25"), 0, 1],
    ["an entry without an end", judge(audit(finding("GHSA-a")), [{ ...ok, until: undefined }], "2026-12-25"), 2, 0],
  ];
  const bad = rows.filter(([, r, errors, notes]) => r.errors.length !== errors || r.notes.length !== notes).map(([name]) => name);
  if (readAudit("") || readAudit('{"error":{"code":"ERR"}}') || readAudit('{"advisories":{},"metadata":{"dependencies":0}}')) bad.push("an empty or failed audit was taken as an answer");
  if (!readAudit(JSON.stringify(audit()))) bad.push("a real audit was refused");
  if (bad.length) {
    console.error(`selftest failed: ${bad.join("; ")}`);
    process.exit(1);
  }
  console.log(`selftest: ${rows.length + 4} rows as expected`);
}

if (process.argv.includes("--selftest")) selftest();
else {
  const run = spawnSync("pnpm", ["audit", "--prod", "--json"], { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });
  const audit = readAudit(run.stdout ?? "");
  if (!audit) {
    console.error(`pnpm audit gave no usable answer (exit ${run.status}): ${String(run.stderr || run.stdout || run.error).slice(0, 400)}`);
    process.exit(2);
  }
  const { errors, notes } = judge(audit, JSON.parse(readFileSync(ACCEPTED, "utf8")), new Date().toISOString().slice(0, 10));
  for (const n of notes) console.log(`note: ${n}`);
  for (const e of errors) console.error(e);
  console.log(errors.length ? `${errors.length} finding(s) need a person` : "no high or critical finding without an acceptance");
  process.exit(errors.length ? 1 : 0);
}
