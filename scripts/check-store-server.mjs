#!/usr/bin/env node
// The store file of OSRA Kids must carry the live server's address, and only that one (#630).
//
// Without OSRA_API_BASE a release build still succeeds, and the app then asks the child to type an address.
// The setting alone proves nothing about the file, so this reads the finished file: every string in its code.
//
//   node scripts/check-store-server.mjs <file.aab|file.apk>
//   node scripts/check-store-server.mjs --must-refuse <file>   # red example: passes only if the file is refused
//   node scripts/check-store-server.mjs --selftest
import { execFileSync } from "node:child_process";
import assert from "node:assert/strict";
import { pathToFileURL } from "node:url";

const LIVE = "https://api.osratech.com";
// `NetworkModule` always holds the address with a slash at the end, so that one says nothing about the setting.
const ALWAYS_THERE = `${LIVE}/`;

/** Every string of one dex file, read from its string table. */
export function dexStrings(dex) {
  if (dex.length < 0x70 || dex.toString("latin1", 0, 4) !== "dex\n") throw new Error("this is not a dex file");
  const count = dex.readUInt32LE(0x38);
  const table = dex.readUInt32LE(0x3c);
  const out = [];
  for (let i = 0; i < count; i++) {
    let at = dex.readUInt32LE(table + 4 * i);
    while (dex[at] & 0x80) at++; // the length, seven bits per byte
    at++;
    const end = dex.indexOf(0, at);
    if (end < 0) throw new Error("the string table of the dex file is broken");
    out.push(dex.toString("latin1", at, end));
  }
  return out;
}

/** Why this file must not go to the store, or null. */
export function refusal(strings) {
  const other = strings.find((s) => /osratech\.com/i.test(s) && /\/\/api\./i.test(s) && s !== LIVE && !s.startsWith(ALWAYS_THERE));
  if (other) return `the file names another server: ${other}`;
  if (!strings.includes(LIVE)) return `the file has no built-in server, it needs exactly ${LIVE}`;
  return null;
}

function stringsOf(file) {
  const run = (...args) => execFileSync("unzip", args, { maxBuffer: 1 << 28 });
  const names = run("-Z1", file).toString().split("\n").filter((n) => /^(base\/dex\/)?classes\d*\.dex$/.test(n));
  if (!names.length) throw new Error(`${file} holds no code to read`);
  return names.flatMap((n) => dexStrings(run("-p", file, n)));
}

function fakeDex(strings) {
  const head = Buffer.alloc(0x70 + 4 * strings.length);
  head.write("dex\n035\0", 0, "latin1");
  head.writeUInt32LE(strings.length, 0x38);
  head.writeUInt32LE(0x70, 0x3c);
  let at = head.length;
  const parts = strings.map((s, i) => {
    head.writeUInt32LE(at, 0x70 + 4 * i);
    const n = s.length;
    const part = Buffer.concat([Buffer.from(n < 128 ? [n] : [(n & 0x7f) | 0x80, n >> 7]), Buffer.from(`${s}\0`, "latin1")]);
    at += part.length;
    return part;
  });
  return Buffer.concat([head, ...parts]);
}

function selftest() {
  const verdict = (...strings) => refusal(dexStrings(fakeDex(["x".repeat(300), ...strings])));
  assert.equal(verdict(ALWAYS_THERE, LIVE), null);
  assert.match(verdict(ALWAYS_THERE), /no built-in server/);
  assert.match(verdict(), /no built-in server/);
  assert.match(verdict(`${LIVE}.example`), /another server/);
  assert.match(verdict(LIVE, "https://api.staging.osratech.com"), /another server/);
  assert.match(verdict("http://api.osratech.com"), /another server/);
  assert.match(verdict("https://api.example.com"), /no built-in server/);
  assert.throws(() => dexStrings(Buffer.from("not code")), /not a dex file/);
  console.log("store server self-test: 8 cases pass");
}

function main(argv) {
  if (argv[0] === "--selftest") return selftest();
  const mustRefuse = argv[0] === "--must-refuse";
  const file = argv[mustRefuse ? 1 : 0];
  if (!file) throw new Error("name the file to check");
  const why = refusal(stringsOf(file));
  if (mustRefuse) {
    if (!why) throw new Error(`${file} should have been refused, so this check proves nothing`);
    console.log(`red example refused as it should be: ${why}`);
  } else {
    if (why) throw new Error(why);
    console.log(`built-in server of ${file}: ${LIVE}`);
  }
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) {
  try {
    main(process.argv.slice(2));
  } catch (e) {
    console.error(`::error::${e.message}`);
    process.exit(1);
  }
}
