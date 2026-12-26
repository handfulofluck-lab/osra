#!/usr/bin/env node
/**
 * Every tamper alert type that a phone, a computer or the server can send has its own title in the Parent app, or
 * is listed below as one that keeps the generic "Protection tampered with" (#2167).
 *
 * Ahmed, 24 Dec 2026: a parent who was finishing the setup of the child's phone read "Protection tampered with",
 * because the phone sent `setup_incomplete_permissions` and the app only knew `setup_incomplete`. The senders are in
 * TypeScript, Kotlin, C# and Swift and the titles in Dart, so no single suite runs when one of them changes. This
 * runs in workflow-lint, on every pull request.
 *
 * How it finds the types: every source file with a "tamper" category is read, and every literal or constant given
 * to a `type` in it is collected. Such a file can hold other kinds of `type` too; those are named in NOT_AN_ALERT.
 * A new value is in no list, so it fails until someone decides which it is.
 *
 * Usage: node scripts/check-alert-titles.mjs [--selftest]
 */
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const TITLES_FILE = "apps/parent-app/lib/l10n/l10n.dart";
const SENDERS = ["services/api/src", "apps/child-android/app/src", "apps/child-ios", "apps/agent-desktop"];
const TEST_FILE = /(^|\/)(test|tests|androidTest|UITests|QaTool|[A-Za-z]*Test[A-Za-z]*)\/|\.test\./;

/** Tamper types that show the generic title. Adding one is a wording decision: ask the UI/UX Bureau first. */
export const GENERIC_TITLE = new Map([
  ["miui_launch_blocked", "a Xiaomi phone refused to open a protection screen; no title written yet"],
  ["device_replaced", "a newly paired phone replaced the previous one; no title written yet"],
  ["unlocked_by_parent_pin", "title comes with #2085"],
  ["tray_pipe_create_failed", "Windows: the lock screen helper could not start; no title written yet"],
  ["lock_page_disturbed", "Windows: another program keeps getting in the way of the lock screen; no title written yet"],
  ["tray_offline_fallback", "Windows: the lock screen helper stopped; no title written yet"],
  ["restriction_store_write_failed", "Windows: a lock or limit could not be saved; no title written yet"],
]);

/** Other `type` values in the same files: live events, commands and alerts of another category. */
export const NOT_AN_ALERT = new Set([
  "alert", "alert_acknowledged", "command_acked", "command_delivered", "device_restarted", "device_revoked",
  "live_activity", "rules_applied", "sos_dismissed", "update_blocked", "update_declined", "vpn_interface",
]);

const CATEGORY = /\bcategory\s*[:=]\s*"tamper"/i;
const VALUE = String.raw`(?:"([a-z][a-z0-9_]*)"|((?:[A-Za-z]+\.)*[A-Z][A-Z0-9_]*)\b)`;
const TYPE_GIVEN = [
  new RegExp(String.raw`(?<![\w"])type\s*[:=]\s*${VALUE}`, "g"), // type: "x", type = X
  new RegExp(String.raw`"type"\s*(?:to|,|:|\]\s*=)\s*${VALUE}`, "g"), // "type" to X, put("type", X), ["type"] = "x"
  new RegExp(String.raw`PostTamperAlert\(\s*${VALUE}`, "g"),
];
const TYPE_CONSTANT = /\bconst\s+val\s+(TYPE\w*)\s*=\s*"([a-z][a-z0-9_]*)"/g;
const ANY_CONSTANT = /\bconst(?:\s+val)?\s+([A-Z][A-Z0-9_]*)\s*(?::\s*\w+\s*)?=\s*"([a-z][a-z0-9_]*)"/g;

const withoutComments = (text) => text.replace(/\/\*[\s\S]*?\*\//g, " ").replace(/(^|\s)\/\/[^\n]*/g, "$1");

/** `[{ file, type }]` for every type given in a file that sends a tamper alert, and the constants it can't resolve. */
export function sentTypes(files) {
  const sources = files.map(({ file, text }) => ({ file, text: withoutComments(text) }));
  // `TYPE` is a name several objects use, so an object's constant is also kept under the file's name.
  const constants = new Map();
  for (const { file, text } of sources) {
    const owner = file.split("/").pop().replace(/\.\w+$/, "");
    for (const [, name, value] of text.matchAll(ANY_CONSTANT)) {
      constants.set(`${owner}.${name}`, value);
      constants.set(`${file}#${name}`, value);
      if (!constants.has(name)) constants.set(name, value);
    }
  }
  const sent = [], unresolved = [];
  for (const { file, text } of sources) {
    if (!CATEGORY.test(text)) continue;
    const found = new Set();
    for (const pattern of TYPE_GIVEN) {
      for (const [, literal, constant] of text.matchAll(pattern)) {
        if (literal) { found.add(literal); continue; }
        const short = constant.split(".").slice(-2).join(".");
        const value = constants.get(`${file}#${constant}`) ?? constants.get(short) ?? constants.get(constant.split(".").pop());
        if (value) found.add(value); else unresolved.push({ file, constant });
      }
    }
    for (const [, , value] of text.matchAll(TYPE_CONSTANT)) found.add(value);
    for (const type of found) sent.push({ file, type });
  }
  return { sent, unresolved };
}

/** The types with a title of their own in `alertTitleFor`'s tamper branch. */
export function titledTypes(dart) {
  const branch = withoutComments(dart).match(/'tamper'\s*=>\s*switch\s*\(tamperType\)\s*\{([\s\S]*?)\n\s*\},/)?.[1];
  if (!branch) return null;
  const titled = new Set();
  for (const [, cases, title] of branch.matchAll(/((?:'[a-z0-9_]+'\s*(?:\|\|\s*)?)+)=>\s*(\w+)/g)) {
    if (title === "alertTitleTamper") continue;
    for (const [, type] of cases.matchAll(/'([a-z0-9_]+)'/g)) titled.add(type);
  }
  return titled;
}

export function check(files, dart) {
  const titled = titledTypes(dart);
  if (!titled?.size) return { errors: [`${TITLES_FILE}: the tamper titles in alertTitleFor were not found; update this script`], types: 0 };
  const { sent, unresolved } = sentTypes(files);
  const errors = unresolved.map(({ file, constant }) => `${file}: the value of ${constant} was not found; update this script`);
  if (!sent.length) errors.push("no tamper alert was found in any sender; update this script");
  const alertTypes = new Set();
  for (const { file, type } of sent) {
    if (NOT_AN_ALERT.has(type)) continue;
    alertTypes.add(type);
    if (titled.has(type) || GENERIC_TITLE.has(type)) continue;
    errors.push(
      `${file}: a parent would read "Protection tampered with" for "${type}". Give it a title in alertTitleFor ` +
        `(${TITLES_FILE}), or add it to a list in scripts/check-alert-titles.mjs`,
    );
  }
  return { errors, types: alertTypes.size };
}

function selftest() {
  const dart = (cases) => `  'tamper' => switch (tamperType) {\n ${cases}\n  _ => alertTitleTamper,\n },\n`;
  const titles = dart("'known' || 'other' => alertTitleKnown, 'plain' => alertTitleTamper,");
  const run = (file, text, d = titles, more = []) => check([{ file, text }, ...more], d).errors;
  const cases = [
    ["a titled type passes", run("a.ts", 'category: "tamper", metadata: { type: "known" }'), 0],
    ["the second name of a shared title passes", run("a.ts", 'category: "tamper", metadata: { type: "other" }'), 0],
    ["a new server type fails", run("a.ts", 'category: "tamper", metadata: { type: "fresh" }'), 1],
    ["a type mapped to the generic title fails", run("a.ts", 'category: "tamper", metadata: { type: "plain" }'), 1],
    ["a type on the generic list passes", run("a.ts", 'category: "tamper", metadata: { type: "device_replaced" }'), 0],
    ["a live event in the same file passes", run("a.ts", 'category: "tamper", { type: "known" }, { type: "alert" }'), 0],
    ["a server constant is resolved", run("a.ts", 'const FRESH_ONE = "fresh"; category: "tamper", { type: FRESH_ONE }'), 1],
    ["a constant from another file is resolved", run("a.ts", 'category: "tamper", { type: FAR }', titles, [{ file: "b.ts", text: 'export const FAR = "fresh";' }]), 1],
    ["an unknown constant fails", run("a.ts", 'category: "tamper", { type: NOWHERE }'), 2],
    ["a new Android constant fails", run("A.kt", 'category = "tamper"\nconst val TYPE_FRESH = "fresh"'), 1],
    ["an Android map fails", run("A.kt", 'category = "tamper", metadata = mapOf("type" to "fresh")'), 1],
    ["an Android put fails", run("A.kt", 'category = "tamper"; put("type", Policy.TYPE)', titles, [{ file: "Policy.kt", text: 'const val TYPE = "fresh"' }]), 1],
    ["a Windows dictionary fails", run("A.cs", 'Category = "tamper", Metadata = new() { ["type"] = "fresh" }'), 1],
    ["a Windows helper call fails", run("A.cs", 'Category = "tamper"; PostTamperAlert("fresh", "body")'), 1],
    ["another category is left alone", run("a.ts", 'category: "sos", { type: "fresh" }', titles, [{ file: "b.ts", text: 'category: "tamper", { type: "known" }' }]), 0],
    ["a comment is not a sender", run("a.ts", '// { type: "fresh" }\ncategory: "tamper", { type: "known" }'), 0],
    ["no sender at all fails", run("a.ts", "nothing"), 1],
    ["titles that can't be read fail", run("a.ts", 'category: "tamper", { type: "known" }', "nothing"), 1],
  ];
  const failed = cases.filter(([, errors, count]) => errors.length !== count);
  for (const [name, errors, count] of failed) console.error(`self-test: ${name}: expected ${count} error(s), got ${JSON.stringify(errors)}`);
  if (failed.length) process.exit(1);
  console.log(`alert titles self-test: ${cases.length} cases pass`);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (process.argv.includes("--selftest")) {
    selftest();
  } else {
    const files = execFileSync("git", ["ls-files", "--", ...SENDERS], { cwd: ROOT, encoding: "utf8", maxBuffer: 64 * 1024 * 1024 })
      .split("\n")
      .filter((file) => /\.(ts|kt|cs|swift)$/.test(file) && !TEST_FILE.test(file))
      .map((file) => ({ file, text: readFileSync(join(ROOT, file), "utf8") }));
    const { errors, types } = check(files, readFileSync(join(ROOT, TITLES_FILE), "utf8"));
    for (const error of errors) console.error(`::error::${error}`);
    if (errors.length) process.exit(1);
    console.log(`alert titles: ${types} tamper types, each with its own title or on the generic list`);
  }
}
