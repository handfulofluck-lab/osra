#!/usr/bin/env node
/**
 * Unit tests for `scripts/hardware/chat-direction-capture.mjs` (#1748).
 * Run with Node's built-in test runner (zero external dependencies):
 *
 *   node --test scripts/hardware/chat-direction-capture.test.mjs
 */
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import {
  assertNoRawTextLeaked,
  assertSafeTargetDevice,
  captureFromDevice,
  CaptureInputError,
  classifyBubbleSide,
  DeviceRefusedError,
  NON_WHATSAPP_APP_KEYS,
  NON_WHATSAPP_APPS,
  RedactionViolationError,
  redactUiTreeXml,
} from "./chat-direction-capture.mjs";

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = resolve(HERE, "..", "..");
const SCRIPT = join(HERE, "chat-direction-capture.mjs");

const SYNTHETIC_LTR_XML = `<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<hierarchy rotation="0">
  <node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="org.telegram.messenger" content-desc="" bounds="[0,0][1080,2400]">
    <node index="0" text="Contact Alpha" resource-id="org.telegram.messenger:id/chat_title" class="android.widget.TextView" package="org.telegram.messenger" content-desc="Contact Alpha profile" hint="" bounds="[160,110][640,180]" />
    <node index="1" text="Secret inbound line &amp; details" resource-id="org.telegram.messenger:id/msg_text" class="android.widget.TextView" package="org.telegram.messenger" content-desc="" bounds="[40,520][620,640]" />
    <node index="2" text="Secret outbound line 19:42" resource-id="org.telegram.messenger:id/msg_text" class="android.widget.TextView" package="org.telegram.messenger" content-desc="Sent" bounds="[460,700][1040,820]" />
    <node index="3" text="Sent me a private phrase" resource-id="org.telegram.messenger:id/msg_text" class="android.widget.TextView" package="org.telegram.messenger" content-desc="Sent me a private phrase" bounds="[40,880][760,960]" />
    <node index="4" text="مرحبا يا صديقي" resource-id="org.telegram.messenger:id/msg_text" class="android.widget.TextView" package="org.telegram.messenger" content-desc="رسالة خاصة" bounds="[460,1000][1040,1080]" />
    <node index="5" text="unsent compose draft" resource-id="org.telegram.messenger:id/input" class="android.widget.EditText" package="org.telegram.messenger" content-desc="" hint="Type a message to Contact Alpha" focused="true" bounds="[40,2200][920,2340]" />
  </node>
</hierarchy>`;

// Mutant: removing the Flip4 serial/model/device block or `--test-account-confirmed` requirement lets
// Karim's personal phone pass `assertSafeTargetDevice` and fails these assertions immediately.
test("hard-refuses Karim's personal Flip4 by serial/model/device and refuses missing --test-account-confirmed", () => {
  assert.throws(
    () => assertSafeTargetDevice({ serial: "REDMI123", testAccountConfirmed: false }),
    DeviceRefusedError,
  );
  assert.throws(
    () => assertSafeTargetDevice({ serial: "R5CW116Y6GF", testAccountConfirmed: true }),
    DeviceRefusedError,
  );
  assert.throws(
    () => assertSafeTargetDevice({ serial: "r5cw116y6gf", testAccountConfirmed: true }),
    DeviceRefusedError,
  );
  assert.throws(
    () => assertSafeTargetDevice({ serial: "REDMI123", model: "SM-F721B", testAccountConfirmed: true }),
    DeviceRefusedError,
  );
  assert.throws(
    () => assertSafeTargetDevice({ serial: "REDMI123", device: "b4q", testAccountConfirmed: true }),
    DeviceRefusedError,
  );
  assert.throws(
    () => assertSafeTargetDevice({ serial: "REDMI123", name: "Galaxy Z Flip4", testAccountConfirmed: true }),
    DeviceRefusedError,
  );
  // Redmi test device with explicit confirmation passes.
  assert.doesNotThrow(() =>
    assertSafeTargetDevice({
      serial: "REDMITEST01",
      model: "2201117TY",
      device: "spes",
      name: "spes_global",
      testAccountConfirmed: true,
    }),
  );

  // CLI exits with code 2 (DeviceRefusedError) before invoking adb.
  const cliRes = spawnSync(
    process.execPath,
    [
      SCRIPT,
      "--serial",
      "R5CW116Y6GF",
      "--app",
      "telegram",
      "--locale",
      "en",
      "--layout",
      "ltr",
      "--expect",
      "both",
      "--out",
      join(tmpdir(), "should-never-write.json"),
      "--test-account-confirmed",
    ],
    { encoding: "utf8" },
  );
  assert.equal(cliRes.status, 2);
  assert.match(cliRes.stderr, /DeviceRefusedError/);
});

// Mutant: adding a 15th monitored app to `MonitoredApps.kt` or omitting one of the 13 non-WhatsApp
// apps from `NON_WHATSAPP_APPS` fails this parity check immediately.
test("NON_WHATSAPP_APP_KEYS matches MonitoredApps.APP_KEYS - whatsapp in apps/child-android", () => {
  const ktPath = join(
    REPO_ROOT,
    "apps",
    "child-android",
    "app",
    "src",
    "main",
    "java",
    "com",
    "familyshield",
    "agent",
    "social",
    "MonitoredApps.kt",
  );
  const src = readFileSync(ktPath, "utf8");
  const blockMatch = /val APP_KEYS:\s*Set<String>\s*=\s*setOf\(([\s\S]*?)\)/m.exec(src);
  assert.ok(blockMatch, "Could not locate MonitoredApps.APP_KEYS");
  const ktKeys = [...blockMatch[1].matchAll(/"([a-z0-9_]+)"/g)].map((m) => m[1]).filter((k) => k !== "whatsapp");
  assert.equal(ktKeys.length, 13);
  assert.deepEqual([...NON_WHATSAPP_APP_KEYS].sort(), [...ktKeys].sort());
  for (const key of NON_WHATSAPP_APP_KEYS) {
    assert.ok(NON_WHATSAPP_APPS[key].length >= 1, `${key} must map to at least one package`);
  }
});

// Mutant: skipping `content-desc` or `hint` scrubbing, omitting per-run salt, or matching chrome
// allowlist by `.includes("sent")` instead of exact whole-string match fails immediately.
test("strips all chat text, contact names, Arabic text, hints, and substring chrome traps with per-run salt", () => {
  const runA = redactUiTreeXml(SYNTHETIC_LTR_XML, { appKey: "telegram", locale: "en", layout: "ltr", expect: "both" });
  const runB = redactUiTreeXml(SYNTHETIC_LTR_XML, { appKey: "telegram", locale: "en", layout: "ltr", expect: "both" });

  const serializedA = JSON.stringify(runA);
  for (const secret of [
    "Contact Alpha",
    "Secret inbound line",
    "Secret outbound line",
    "Sent me a private phrase",
    "مرحبا يا صديقي",
    "رسالة خاصة",
    "unsent compose draft",
    "Type a message to Contact Alpha",
  ]) {
    assert.equal(serializedA.includes(secret), false, `Leaked raw string into output: ${secret}`);
  }

  // Exact chrome allowlist keeps "sent" only when the entire content-desc is "Sent", never on a sentence.
  const outbound = runA.candidateSummary.find((n) => n.id === 3);
  assert.equal(outbound.contentDescSummary.chromeToken, "sent");
  assert.equal(outbound.textSummary.hasTimestamp, true);
  assert.equal(outbound.textSummary.scriptClass, "latin");

  const trap = runA.candidateSummary.find((n) => n.id === 4);
  assert.equal(trap.textSummary.chromeToken, null);
  assert.equal(trap.contentDescSummary.chromeToken, null);

  const arabicNode = runA.candidateSummary.find((n) => n.id === 5);
  assert.equal(arabicNode.textSummary.scriptClass, "arabic");
  assert.equal(arabicNode.textSummary.len, [..."مرحبا يا صديقي"].length);

  // Per-run random salt produces distinct hashes across independent runs (anti-rainbow guard).
  const outboundA = runA.candidateSummary.find((n) => n.id === 3).textSummary.sha256_12;
  const outboundB = runB.candidateSummary.find((n) => n.id === 3).textSummary.sha256_12;
  assert.match(outboundA, /^[0-9a-f]{12}$/);
  assert.notEqual(outboundA, outboundB);

  // Fail-closed post-redaction guard catches any accidental raw `text` or `content-desc` key.
  assert.throws(() => assertNoRawTextLeaked({ nodes: [{ text: "leaked" }] }), RedactionViolationError);
  assert.throws(() => assertNoRawTextLeaked({ nodes: [{ "content-desc": "leaked" }] }), RedactionViolationError);
  assert.throws(() => assertNoRawTextLeaked({ nodes: [{ hint: "leaked" }] }), RedactionViolationError);
});

// Mutant: flipping LEFT/RIGHT or dropping the 15% asymmetry threshold from ConversationCapturePolicy.kt
// fails these geometry rows immediately.
test("bubbleSide geometry matches ConversationCapturePolicy.kt 20% anchor / 15% asymmetry thresholds", () => {
  const screen = { left: 0, top: 0, right: 1080, bottom: 2400, width: 1080, height: 2400 };
  // Left-anchored bubble (leftMargin=40 <= 216, rightMargin=460, diff=420 >= 162) -> LEFT.
  assert.equal(classifyBubbleSide({ left: 40, right: 620 }, screen), "LEFT");
  // Right-anchored bubble (rightMargin=40 <= 216, leftMargin=460, diff=420 >= 162) -> RIGHT.
  assert.equal(classifyBubbleSide({ left: 460, right: 1040 }, screen), "RIGHT");
  // Full-width / near-symmetric one-sided bubble (diff=0 < 162) -> AMBIGUOUS.
  assert.equal(classifyBubbleSide({ left: 40, right: 1040 }, screen), "AMBIGUOUS");
  // Centered banner (both margins > 20%) -> AMBIGUOUS.
  assert.equal(classifyBubbleSide({ left: 300, right: 780 }, screen), "AMBIGUOUS");
});

// Mutant: removing the `finally` `rm -f` cleanup or failing to block Flip4 props from adb fails here.
test("captureFromDevice always removes remote /data/local/tmp dump in finally and never writes raw host XML", () => {
  const commands = [];
  const fakeAdb = (args) => {
    commands.push(args.join(" "));
    if (args.includes("ro.product.model")) return "2201117TY\n";
    if (args.includes("ro.product.device")) return "spes\n";
    if (args.includes("ro.product.name")) return "spes_global\n";
    if (args.includes("ro.build.version.sdk")) return "33\n";
    if (args.includes("dumpsys")) return "versionName=11.4.2\n";
    if (args.includes("uiautomator")) return "UI hierchary dumped to: /data/local/tmp/...\n";
    if (args.includes("exec-out")) return SYNTHETIC_LTR_XML;
    if (args.includes("rm")) return "";
    return "";
  };

  const out = captureFromDevice(
    {
      serial: "REDMITEST01",
      appKey: "telegram",
      locale: "en",
      layout: "ltr",
      expect: "both",
      testAccountConfirmed: true,
    },
    fakeAdb,
  );
  assert.equal(out.meta.appVersionName, "org.telegram.messenger@11.4.2");
  assert.equal(out.meta.androidApiLevel, "33");
  assert.ok(commands.some((c) => c.includes("shell rm -f /data/local/tmp/osra_1748_")));
  assert.equal(commands.some((c) => c.includes(" pull ")), false, "Must stream via exec-out, never adb pull");

  // Error path: exec-out throws, yet `rm -f` STILL executes in `finally`.
  const failCommands = [];
  const failingAdb = (args) => {
    failCommands.push(args.join(" "));
    if (args.includes("ro.product.model")) return "2201117TY\n";
    if (args.includes("ro.product.device")) return "spes\n";
    if (args.includes("ro.product.name")) return "spes_global\n";
    if (args.includes("exec-out")) throw new Error("usb hiccup");
    return "";
  };
  assert.throws(
    () =>
      captureFromDevice(
        {
          serial: "REDMITEST01",
          appKey: "telegram",
          locale: "en",
          layout: "ltr",
          expect: "both",
          testAccountConfirmed: true,
        },
        failingAdb,
      ),
    /usb hiccup/,
  );
  assert.ok(failCommands.some((c) => c.includes("shell rm -f /data/local/tmp/osra_1748_")));

  // Rejects unsupported app key (including whatsapp, which already has #1747).
  assert.throws(
    () =>
      captureFromDevice(
        {
          serial: "REDMITEST01",
          appKey: "whatsapp",
          locale: "en",
          layout: "ltr",
          expect: "both",
          testAccountConfirmed: true,
        },
        fakeAdb,
      ),
    CaptureInputError,
  );

  // Offline fixture CLI writes only the single redacted JSON file into the output directory.
  const tmpDir = mkdtempSync(join(tmpdir(), "osra-1748-test-"));
  try {
    const outFile = join(tmpDir, "telegram-en-ltr.json");
    const fixtureFile = join(tmpDir, "input.xml");
    // Use Node child CLI via writeFileSync from test helper only in temp dir.
    const res = spawnSync(
      process.execPath,
      [
        "-e",
        `import { writeFileSync } from "node:fs"; writeFileSync(${JSON.stringify(fixtureFile)}, ${JSON.stringify(SYNTHETIC_LTR_XML)}, "utf8");`,
      ],
      { encoding: "utf8" },
    );
    assert.equal(res.status, 0);
    const cli = spawnSync(
      process.execPath,
      [
        SCRIPT,
        "--input-fixture-xml",
        fixtureFile,
        "--app",
        "telegram",
        "--locale",
        "en",
        "--layout",
        "ltr",
        "--expect",
        "both",
        "--out",
        outFile,
      ],
      { encoding: "utf8" },
    );
    assert.equal(cli.status, 0, cli.stderr);
    const files = readdirSync(tmpDir).sort();
    assert.deepEqual(files, ["input.xml", "telegram-en-ltr.json"]);
    const written = readFileSync(outFile, "utf8");
    assert.equal(written.includes("Secret inbound line"), false);
    assert.equal(written.includes("Contact Alpha"), false);
  } finally {
    rmSync(tmpDir, { recursive: true, force: true });
  }
});
