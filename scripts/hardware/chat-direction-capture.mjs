#!/usr/bin/env node
/**
 * #1748: Zero-PII Android open-chat accessibility screen-tree capture kit for the 13 non-WhatsApp
 * monitored apps (`MonitoredApps.APP_KEYS - "whatsapp"`).
 *
 * Security & device rules:
 *   1. Runs ONLY on test accounts on Ahmed's Redmi (after build 1945 promotes). NEVER on Karim's
 *      personal Galaxy Z Flip4 (`R5CW116Y6GF`, `SM-F721*`, `b4q`). The script hard-refuses the Flip4
 *      by serial AND by `ro.product.model`/`ro.product.device`/`ro.product.name`, and requires
 *      `--test-account-confirmed`.
 *   2. Zero chat content written to host disk or output: dumps the accessibility tree into
 *      shell-private `/data/local/tmp/osra_1748_<nonce>.xml`, streams it straight over `adb exec-out`
 *      into this process's in-memory redactor (never writing an unredacted XML file on the host),
 *      and always removes `/data/local/tmp/osra_1748_<nonce>.xml` in a `finally` block.
 *   3. Every human-text attribute (`text`, `content-desc`, `hint`, `tooltip-text`, `pane-title`,
 *      `state-description`) is replaced by a per-run salted SHA-256 prefix (`sha256_12`), length,
 *      script class (`latin`, `arabic`, `mixed`, `digits_only`, `symbols_only`, `empty`), a boolean
 *      timestamp-pattern flag, and (only on an exact whole-string match) a small non-PII UI chrome
 *      allowlist (e.g. `sent`, `delivered`, `seen`, `read`). A final recursive guard asserts no raw
 *      text attribute survives before writing the redacted JSON artifact.
 *
 * Usage:
 *   node scripts/hardware/chat-direction-capture.mjs \
 *     --serial <REDMI_SERIAL> \
 *     --app telegram \
 *     --locale ar \
 *     --layout rtl \
 *     --expect both \
 *     --out ./dumps/telegram-ar-rtl.json \
 *     --test-account-confirmed
 */
import { execFileSync } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

/** Exact 13 non-WhatsApp monitored apps (parity-checked against `MonitoredApps.kt` in unit tests). */
export const NON_WHATSAPP_APPS = Object.freeze({
  instagram: Object.freeze(["com.instagram.android"]),
  tiktok: Object.freeze(["com.zhiliaoapp.musically", "com.ss.android.ugc.trill"]),
  snapchat: Object.freeze(["com.snapchat.android"]),
  twitter: Object.freeze(["com.twitter.android", "com.x.android"]),
  discord: Object.freeze(["com.discord"]),
  roblox: Object.freeze(["com.roblox.client"]),
  line: Object.freeze(["jp.naver.line.android"]),
  youtube: Object.freeze(["com.google.android.youtube", "com.google.android.apps.youtube.kids"]),
  telegram: Object.freeze(["org.telegram.messenger", "org.telegram.plus"]),
  reddit: Object.freeze(["com.reddit.frontpage"]),
  messenger: Object.freeze(["com.facebook.orca"]),
  facebook: Object.freeze(["com.facebook.katana"]),
  facebook_lite: Object.freeze(["com.facebook.lite"]),
});

export const NON_WHATSAPP_APP_KEYS = Object.freeze(Object.keys(NON_WHATSAPP_APPS));

/** Karim's personal phone — hard-refused by serial and hardware model identifiers. */
export const BLOCKED_SERIALS = Object.freeze(["R5CW116Y6GF"]);
const BLOCKED_DEVICE_RE = /\b(sm-f721[a-z0-9]*|flip\s*4|b4q)\b/i;

/** Attributes that may contain user chat text, contact names, or draft input and must NEVER survive raw. */
export const SENSITIVE_TEXT_ATTRS = Object.freeze([
  "text",
  "content-desc",
  "hint",
  "tooltip-text",
  "pane-title",
  "state-description",
]);

/**
 * Exact whole-string non-PII UI chrome allowlist (case-insensitive, trimmed).
 * NEVER matched by substring so user messages containing words like "sent" cannot leak.
 */
export const EXACT_UI_CHROME_ALLOWLIST = Object.freeze(
  new Set([
    "sent",
    "delivered",
    "seen",
    "read",
    "sending",
    "unread",
    "failed",
    "send",
    "back",
    "navigate up",
    "more options",
    "search",
    "camera",
    "call",
    "video call",
    "voice call",
    "voice message",
    "emoji",
    "attach",
    "like",
    "message",
    "online",
    "typing...",
    "typing…",
    "today",
    "yesterday",
  ]),
);

const ALLOWED_LAYOUTS = new Set(["ltr", "rtl"]);
const ALLOWED_EXPECTATIONS = new Set(["sent", "received", "both", "one_sided"]);
const BOUNDS_RE = /^\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]$/;
const TIMESTAMP_RE = /(?:^|\s)\d{1,2}:\d{2}(?:\s*[ap]m)?(?:\s|$)/i;
const ARABIC_SCRIPT_RE = /[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF]/;
const LATIN_SCRIPT_RE = /[A-Za-z\u00C0-\u024F]/;
const DIGITS_ONLY_RE = /^[\d\u0660-\u0669\u06F0-\u06F9\s:.,/-]+$/;

export class DeviceRefusedError extends Error {
  constructor(message) {
    super(message);
    this.name = "DeviceRefusedError";
  }
}

export class CaptureInputError extends Error {
  constructor(message) {
    super(message);
    this.name = "CaptureInputError";
  }
}

export class RedactionViolationError extends Error {
  constructor(message) {
    super(message);
    this.name = "RedactionViolationError";
  }
}

/** Hard interlock refusing Karim's Flip4 (serial or model/device/name) and unconfirmed runs. */
export function assertSafeTargetDevice({ serial, model = "", device = "", name = "", testAccountConfirmed }) {
  if (!testAccountConfirmed) {
    throw new DeviceRefusedError(
      "Refusing capture: pass --test-account-confirmed only after verifying a test account on Ahmed's Redmi.",
    );
  }
  const normalizedSerial = String(serial ?? "").trim();
  if (BLOCKED_SERIALS.some((blocked) => blocked.toLowerCase() === normalizedSerial.toLowerCase())) {
    throw new DeviceRefusedError(
      `Refusing capture on blocked personal phone serial (${normalizedSerial}). Use Ahmed's Redmi test device only.`,
    );
  }
  for (const [label, value] of [
    ["ro.product.model", model],
    ["ro.product.device", device],
    ["ro.product.name", name],
  ]) {
    if (BLOCKED_DEVICE_RE.test(String(value ?? ""))) {
      throw new DeviceRefusedError(
        `Refusing capture on blocked personal phone (${label}=${value}). Use Ahmed's Redmi test device only.`,
      );
    }
  }
}

/** Decodes standard XML character entities so hashing and script classification operate on logical text. */
export function decodeXmlEntities(raw) {
  return String(raw ?? "")
    .replace(/&#x([0-9a-fA-F]+);/g, (_, hex) => String.fromCodePoint(parseInt(hex, 16)))
    .replace(/&#(\d+);/g, (_, dec) => String.fromCodePoint(parseInt(dec, 10)))
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&amp;/g, "&");
}

/** Classifies text script without emitting any characters from the original text. */
export function classifyScript(text) {
  const trimmed = String(text ?? "").trim();
  if (!trimmed) return "empty";
  const hasArabic = ARABIC_SCRIPT_RE.test(trimmed);
  const hasLatin = LATIN_SCRIPT_RE.test(trimmed);
  if (hasArabic && hasLatin) return "mixed";
  if (hasArabic) return "arabic";
  if (hasLatin) return "latin";
  if (DIGITS_ONLY_RE.test(trimmed)) return "digits_only";
  return "symbols_only";
}

/** Replaces a raw text/content-desc string with a per-run salted SHA-256 summary and non-PII metadata. */
export function summarizeSensitiveText(rawValue, salt) {
  const decoded = decodeXmlEntities(rawValue ?? "");
  const trimmed = decoded.trim();
  if (!trimmed) {
    return { present: false, len: 0, sha256_12: null, scriptClass: "empty", hasTimestamp: false, chromeToken: null };
  }
  const digest = createHash("sha256").update(`${salt}:${trimmed}`, "utf8").digest("hex").slice(0, 12);
  const lower = trimmed.toLowerCase();
  const chromeToken = EXACT_UI_CHROME_ALLOWLIST.has(lower) ? lower : null;
  return {
    present: true,
    len: [...trimmed].length,
    sha256_12: digest,
    scriptClass: classifyScript(trimmed),
    hasTimestamp: TIMESTAMP_RE.test(trimmed),
    chromeToken,
  };
}

export function parseBounds(rawBounds) {
  const match = BOUNDS_RE.exec(String(rawBounds ?? "").trim());
  if (!match) return null;
  const left = Number(match[1]);
  const top = Number(match[2]);
  const right = Number(match[3]);
  const bottom = Number(match[4]);
  return { left, top, right, bottom, width: right - left, height: bottom - top };
}

/**
 * Exact horizontal bubble-side classifier matching `ConversationCapturePolicy.kt:136-160`:
 *   - `maxAnchorMargin = 20%` of container width
 *   - `minAsymmetry    = 15%` of container width
 */
export function classifyBubbleSide(bubbleBounds, containerBounds) {
  if (!bubbleBounds || !containerBounds) return "AMBIGUOUS";
  const containerWidth = containerBounds.right - containerBounds.left;
  const bubbleWidth = bubbleBounds.right - bubbleBounds.left;
  if (containerWidth <= 0 || bubbleWidth <= 0) return "AMBIGUOUS";
  if (
    bubbleBounds.left < containerBounds.left - Math.trunc(containerWidth / 10) ||
    bubbleBounds.right > containerBounds.right + Math.trunc(containerWidth / 10)
  ) {
    return "AMBIGUOUS";
  }
  const leftMargin = Math.max(0, bubbleBounds.left - containerBounds.left);
  const rightMargin = Math.max(0, containerBounds.right - bubbleBounds.right);
  const maxAnchorMargin = Math.trunc((containerWidth * 20) / 100);
  const minAsymmetry = Math.trunc((containerWidth * 15) / 100);
  if (rightMargin <= maxAnchorMargin && leftMargin - rightMargin >= minAsymmetry) return "RIGHT";
  if (leftMargin <= maxAnchorMargin && rightMargin - leftMargin >= minAsymmetry) return "LEFT";
  return "AMBIGUOUS";
}

function roundPct(value, total) {
  if (!total || total <= 0) return null;
  return Math.round((value / total) * 1000) / 10;
}

function parseAttributes(attrSource) {
  const attrs = Object.create(null);
  const attrRe = /([A-Za-z_][\w:.-]*)="([^"]*)"/g;
  let match;
  while ((match = attrRe.exec(attrSource)) !== null) {
    attrs[match[1]] = match[2];
  }
  return attrs;
}

/**
 * Parses `uiautomator dump` XML in memory and outputs a zero-PII JSON object containing only
 * structural geometry, resource IDs, widget classes, flags, salted text summaries, and a compact
 * table of text-bearing candidate nodes.
 */
export function redactUiTreeXml(xml, options = {}) {
  const source = String(xml ?? "");
  if (!source.includes("<node") && !source.includes("<hierarchy")) {
    throw new CaptureInputError("Input does not look like a uiautomator XML hierarchy dump.");
  }
  const salt = options.salt ?? randomBytes(16).toString("hex");
  const tagRe = /<(\/?)(node|hierarchy)\b([^>]*?)(\/?)>/g;

  let depth = 0;
  let rootBounds = null;
  const nodes = [];
  const candidates = [];
  let hierarchyRotation = null;

  let match;
  while ((match = tagRe.exec(source)) !== null) {
    const [, closingSlash, tagName, attrSource, selfClosingSlash] = match;
    if (tagName === "hierarchy") {
      if (!closingSlash) {
        const attrs = parseAttributes(attrSource);
        if (attrs.rotation !== undefined) hierarchyRotation = Number(attrs.rotation);
      }
      continue;
    }
    if (closingSlash) {
      depth = Math.max(0, depth - 1);
      continue;
    }

    const attrs = parseAttributes(attrSource);
    const bounds = parseBounds(attrs.bounds);
    if (!rootBounds && bounds && bounds.width > 0 && bounds.height > 0) {
      rootBounds = bounds;
    }

    const textSummary = summarizeSensitiveText(attrs.text ?? "", salt);
    const contentDescSummary = summarizeSensitiveText(attrs["content-desc"] ?? "", salt);
    const otherSensitivePresent = {};
    for (const attr of SENSITIVE_TEXT_ATTRS) {
      if (attr === "text" || attr === "content-desc") continue;
      if (attrs[attr]) {
        otherSensitivePresent[`${attr}_summary`] = summarizeSensitiveText(attrs[attr], salt);
      }
    }

    const screenWidth = rootBounds?.width ?? 0;
    const bubbleSide = classifyBubbleSide(bounds, rootBounds);
    const leftPct = bounds && rootBounds ? roundPct(bounds.left - rootBounds.left, screenWidth) : null;
    const rightPct = bounds && rootBounds ? roundPct(bounds.right - rootBounds.left, screenWidth) : null;
    const centerXPct =
      bounds && rootBounds ? roundPct((bounds.left + bounds.right) / 2 - rootBounds.left, screenWidth) : null;
    const widthPct = bounds && rootBounds ? roundPct(bounds.width, screenWidth) : null;

    const record = {
      id: nodes.length,
      depth,
      index: attrs.index !== undefined ? Number(attrs.index) : null,
      package: attrs.package ?? "",
      class: attrs.class ?? "",
      resourceId: attrs["resource-id"] ?? "",
      bounds,
      geometry: { leftPct, rightPct, centerXPct, widthPct, bubbleSide },
      flags: {
        clickable: attrs.clickable === "true",
        enabled: attrs.enabled === "true",
        focused: attrs.focused === "true",
        selected: attrs.selected === "true",
        checked: attrs.checked === "true",
        checkable: attrs.checkable === "true",
        scrollable: attrs.scrollable === "true",
        longClickable: attrs["long-clickable"] === "true",
        password: attrs.password === "true",
        editable: (attrs.class ?? "").includes("EditText"),
      },
      textSummary,
      contentDescSummary,
      ...(Object.keys(otherSensitivePresent).length > 0 ? { extraTextSummaries: otherSensitivePresent } : {}),
    };

    nodes.push(record);
    if (textSummary.present || contentDescSummary.present) {
      candidates.push({
        id: record.id,
        depth: record.depth,
        package: record.package,
        class: record.class,
        resourceId: record.resourceId,
        editable: record.flags.editable,
        focused: record.flags.focused,
        geometry: record.geometry,
        textSummary,
        contentDescSummary,
      });
    }

    if (!selfClosingSlash) {
      depth += 1;
    }
  }

  const result = {
    schemaVersion: "osra-chat-direction-capture-v1",
    issue: "#1748",
    capturedAtUtc: options.capturedAtUtc ?? new Date().toISOString(),
    redaction: {
      rawTextRetained: false,
      saltMode: "per-run-random-128bit",
      hashAlgorithm: "sha256-12hex",
      strippedAttributes: [...SENSITIVE_TEXT_ATTRS],
    },
    meta: {
      appKey: options.appKey ?? null,
      expectedPackages: options.appKey ? [...(NON_WHATSAPP_APPS[options.appKey] ?? [])] : [],
      locale: options.locale ?? null,
      layoutDirection: options.layout ?? null,
      expectation: options.expect ?? null,
      androidApiLevel: options.androidApiLevel ?? null,
      appVersionName: options.appVersionName ?? null,
      rotation: hierarchyRotation,
      screenBounds: rootBounds,
      nodeCount: nodes.length,
      candidateCount: candidates.length,
    },
    candidateSummary: candidates,
    nodes,
  };

  assertNoRawTextLeaked(result);
  return result;
}

/** Final recursive fail-closed guard asserting zero raw sensitive text keys exist in the output tree. */
export function assertNoRawTextLeaked(obj) {
  const forbiddenKeys = new Set([
    "text",
    "content-desc",
    "contentDesc",
    "hint",
    "tooltip-text",
    "tooltipText",
    "pane-title",
    "paneTitle",
    "state-description",
    "stateDescription",
  ]);
  const walk = (value, path) => {
    if (Array.isArray(value)) {
      for (let i = 0; i < value.length; i += 1) walk(value[i], `${path}[${i}]`);
      return;
    }
    if (value && typeof value === "object") {
      for (const [k, v] of Object.entries(value)) {
        if (forbiddenKeys.has(k)) {
          throw new RedactionViolationError(`Forbidden raw text key '${k}' found at ${path}.${k}`);
        }
        walk(v, `${path}.${k}`);
      }
    }
  };
  walk(obj, "$");
}

function defaultExecAdb(args) {
  return execFileSync("adb", args, { encoding: "utf8", maxBuffer: 32 * 1024 * 1024 });
}

function adbArgs(serial, rest) {
  return serial ? ["-s", serial, ...rest] : rest;
}

/**
 * Live device capture: verifies target is NOT Karim's Flip4, dumps into `/data/local/tmp/`, streams
 * directly into in-memory redaction (zero unredacted host XML file), and always deletes the temp
 * dump file on the device inside `finally`.
 */
export function captureFromDevice(options, execAdb = defaultExecAdb) {
  const { serial, appKey, locale, layout, expect, testAccountConfirmed } = options;
  if (!NON_WHATSAPP_APP_KEYS.includes(appKey)) {
    throw new CaptureInputError(
      `Unsupported --app '${appKey}'. Must be one of the 13 non-WhatsApp keys: ${NON_WHATSAPP_APP_KEYS.join(", ")}`,
    );
  }
  if (!ALLOWED_LAYOUTS.has(layout)) {
    throw new CaptureInputError(`Invalid --layout '${layout}'. Expected 'ltr' or 'rtl'.`);
  }
  if (!ALLOWED_EXPECTATIONS.has(expect)) {
    throw new CaptureInputError(
      `Invalid --expect '${expect}'. Expected one of: ${[...ALLOWED_EXPECTATIONS].join(", ")}.`,
    );
  }

  // First guard checks CLI serial & confirmation flag before any adb call.
  assertSafeTargetDevice({ serial, testAccountConfirmed });

  const resolvedSerial = serial || execAdb(["get-serialno"]).trim();
  const model = execAdb(adbArgs(resolvedSerial, ["shell", "getprop", "ro.product.model"])).trim();
  const device = execAdb(adbArgs(resolvedSerial, ["shell", "getprop", "ro.product.device"])).trim();
  const name = execAdb(adbArgs(resolvedSerial, ["shell", "getprop", "ro.product.name"])).trim();
  // Second guard checks actual device properties returned by adb.
  assertSafeTargetDevice({ serial: resolvedSerial, model, device, name, testAccountConfirmed });

  const androidApiLevel = execAdb(adbArgs(resolvedSerial, ["shell", "getprop", "ro.build.version.sdk"])).trim();
  const candidatePackages = NON_WHATSAPP_APPS[appKey];
  let appVersionName = null;
  for (const pkg of candidatePackages) {
    try {
      const dump = execAdb(adbArgs(resolvedSerial, ["shell", "dumpsys", "package", pkg]));
      const m = /versionName=([^\s]+)/.exec(dump);
      if (m) {
        appVersionName = `${pkg}@${m[1]}`;
        break;
      }
    } catch {
      // Package variant not installed; try next candidate package.
    }
  }

  const remotePath = `/data/local/tmp/osra_1748_${randomBytes(6).toString("hex")}.xml`;
  let rawXml = "";
  try {
    execAdb(adbArgs(resolvedSerial, ["shell", "uiautomator", "dump", remotePath]));
    rawXml = execAdb(adbArgs(resolvedSerial, ["exec-out", "cat", remotePath]));
  } finally {
    try {
      execAdb(adbArgs(resolvedSerial, ["shell", "rm", "-f", remotePath]));
    } catch {
      // Best-effort cleanup even if adb disconnected.
    }
  }

  return redactUiTreeXml(rawXml, {
    appKey,
    locale,
    layout,
    expect,
    androidApiLevel,
    appVersionName,
  });
}

export function parseCliArgs(argv) {
  const opts = {
    serial: "",
    appKey: "",
    locale: "",
    layout: "",
    expect: "",
    out: "",
    inputXml: "",
    testAccountConfirmed: false,
    help: false,
  };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--help" || arg === "-h") opts.help = true;
    else if (arg === "--test-account-confirmed") opts.testAccountConfirmed = true;
    else if (arg === "--serial") opts.serial = argv[++i] ?? "";
    else if (arg === "--app") opts.appKey = argv[++i] ?? "";
    else if (arg === "--locale") opts.locale = argv[++i] ?? "";
    else if (arg === "--layout") opts.layout = argv[++i] ?? "";
    else if (arg === "--expect") opts.expect = argv[++i] ?? "";
    else if (arg === "--out") opts.out = argv[++i] ?? "";
    else if (arg === "--input-fixture-xml") opts.inputXml = argv[++i] ?? "";
    else throw new CaptureInputError(`Unknown argument: ${arg}`);
  }
  return opts;
}

function main() {
  const opts = parseCliArgs(process.argv.slice(2));
  if (opts.help) {
    process.stdout.write(
      [
        "OSRA #1748 Zero-PII Open-Chat Screen-Tree Capture Kit",
        "Required: --app <13-app-key> --locale <en|ar|ur> --layout <ltr|rtl> --expect <sent|received|both|one_sided> --out <file.json> --test-account-confirmed",
        "Optional: --serial <redmi-serial>  (NEVER Flip4 R5CW116Y6GF)",
        "Offline fixture mode: --input-fixture-xml <synthetic.xml>",
      ].join("\n") + "\n",
    );
    return;
  }

  const redacted = opts.inputXml
    ? redactUiTreeXml(readFileSync(opts.inputXml, "utf8"), {
        appKey: opts.appKey || null,
        locale: opts.locale || null,
        layout: opts.layout || null,
        expect: opts.expect || null,
      })
    : captureFromDevice(opts);

  if (!opts.out) {
    throw new CaptureInputError("Missing --out <path-to-redacted.json>.");
  }
  const outPath = resolve(opts.out);
  mkdirSync(dirname(outPath), { recursive: true });
  writeFileSync(outPath, JSON.stringify(redacted, null, 2) + "\n", "utf8");
  process.stdout.write(
    JSON.stringify({
      ok: true,
      out: outPath,
      appKey: redacted.meta.appKey,
      locale: redacted.meta.locale,
      layoutDirection: redacted.meta.layoutDirection,
      nodeCount: redacted.meta.nodeCount,
      candidateCount: redacted.meta.candidateCount,
      rawTextRetained: redacted.redaction.rawTextRetained,
    }) + "\n",
  );
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  try {
    main();
  } catch (error) {
    const code = error instanceof DeviceRefusedError ? 2 : 1;
    process.stderr.write(`${error.name}: ${error.message}\n`);
    process.exit(code);
  }
}
