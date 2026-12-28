#!/usr/bin/env node
// Which app and which build is this Google Play bundle (#741)? Reads the package and the versionCode from the
// bundle's own manifest and prints the file's sha256. Uses no build tool, because the signing job has none.
//
//   node scripts/bundle-identity.mjs <bundle.aab> <expected package> <expected versionCode>
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import { pathToFileURL } from "node:url";

// The manifest in a bundle is aapt2's `XmlNode` message, so only its field numbers are needed here.
function fields(bytes) {
  const out = [];
  let at = 0;
  const varint = () => {
    let value = 0n;
    for (let shift = 0n; ; shift += 7n) {
      if (at >= bytes.length || shift > 63n) throw new Error("the bundle's manifest cannot be read");
      const byte = bytes[at++];
      value |= BigInt(byte & 127) << shift;
      if (byte < 128) return Number(value);
    }
  };
  while (at < bytes.length) {
    const tag = varint();
    const wire = tag & 7;
    let value;
    if (wire === 0) value = varint();
    else {
      const size = wire === 2 ? varint() : wire === 5 ? 4 : wire === 1 ? 8 : NaN;
      if (!(at + size <= bytes.length)) throw new Error("the bundle's manifest cannot be read");
      value = bytes.subarray(at, (at += size));
    }
    out.push({ number: tag >>> 3, value });
  }
  return out;
}
const all = (bytes, number) => fields(bytes).filter((f) => f.number === number).map((f) => f.value);
const text = (bytes, number) => all(bytes, number).at(-1)?.toString("utf8") ?? "";

export function identity(manifest) {
  const element = all(manifest, 1)[0];
  if (!element || text(element, 3) !== "manifest") throw new Error("the bundle's manifest cannot be read");
  const one = (name, uri) => {
    const found = all(element, 4).filter((a) => text(a, 2) === name && text(a, 1) === uri);
    if (found.length !== 1) throw new Error(`the bundle's manifest has ${found.length} "${name}" values`);
    return found[0];
  };
  const version = one("versionCode", "http://schemas.android.com/apk/res/android");
  // Android reads the compiled number (Item.prim.int_decimal_value), so that is the one that counts.
  const compiled = [[6, 7], [6]].reduce((level, path) => path.reduce((l, n) => l.flatMap((b) => all(b, n)), level), [version]);
  if (compiled.length !== 1) throw new Error("the bundle's manifest has no compiled versionCode");
  return { package: text(one("package", ""), 3), versionCode: String(compiled[0]) };
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) {
  const [file, wantPackage, wantVersion] = process.argv.slice(2);
  try {
    if (!wantPackage || !/^[1-9]\d*$/.test(wantVersion ?? "")) throw new Error("usage: <bundle.aab> <package> <versionCode>");
    const got = identity(execFileSync("unzip", ["-p", file, "base/manifest/AndroidManifest.xml"], { maxBuffer: 1 << 26 }));
    if (got.package !== wantPackage) throw new Error(`the bundle is ${got.package}, not ${wantPackage}`);
    if (got.versionCode !== wantVersion) throw new Error(`the bundle carries versionCode ${got.versionCode}, not ${wantVersion}`);
    console.log(createHash("sha256").update(fs.readFileSync(file)).digest("hex"));
    console.error(`${got.package}, versionCode ${got.versionCode}`);
  } catch (e) {
    console.error(`::error::${e.message}`);
    process.exit(1);
  }
}
