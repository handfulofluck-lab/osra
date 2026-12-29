import { readdirSync, readFileSync } from "node:fs";
import { join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import ts from "typescript";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { raiseAlert, raiseAlertOnce } from "../src/lib/alerts.js";
import { prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("../src/lib/push/notify.js", () => ({ notifyParentsOfAlert: vi.fn(async () => undefined) }));

const srcRoot = fileURLToPath(new URL("../src", import.meta.url));

function sourceFiles(directory: string): string[] {
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const path = join(directory, entry.name);
    if (entry.isDirectory()) return sourceFiles(path);
    return entry.isFile() && entry.name.endsWith(".ts") ? [path] : [];
  });
}

describe("alert body keys (#711)", () => {
  beforeEach(() => resetPrismaMock());

  it("requires the direct alert producers, including geofence, to supply a bodyKey", () => {
    const missing: string[] = [];
    const producers: string[] = [];
    for (const path of sourceFiles(srcRoot)) {
      const source = ts.createSourceFile(path, readFileSync(path, "utf8"), ts.ScriptTarget.ES2022, true);
      const name = relative(srcRoot, path).replaceAll("\\", "/");
      const visit = (node: ts.Node): void => {
        if (ts.isCallExpression(node) && ts.isIdentifier(node.expression) &&
            (node.expression.text === "raiseAlert" ||
             (name === "routes/location.ts" && node.expression.text === "storeAlertOnce"))) {
          producers.push(name);
          const input = node.arguments[0];
          const keyed = input && ts.isObjectLiteralExpression(input) && input.properties.some((property) =>
            (ts.isPropertyAssignment(property) || ts.isShorthandPropertyAssignment(property))
            && ts.isIdentifier(property.name) && property.name.text === "bodyKey",
          );
          if (!keyed) missing.push(name);
        }
        ts.forEachChild(node, visit);
      };
      visit(source);
    }
    // #1561: the flagged-search producer moved to storeAlertOnce (inside its grouping lock); its bodyKey is
    // asserted in search-alert-words-1517.test.ts. The silence alert moved there too (one transaction with the
    // device's status); its bodyKey is required by the type KeyedRaiseAlertInput and asserted in device-silence.test.ts.
    // Mutant: remove bodyKey from the geofence call or stop recognizing its transactional writer.
    expect(producers).toHaveLength(3);
    expect(producers).toContain("routes/location.ts");
    expect(missing).toEqual([]);
  });

  it("keeps literal and alert-derived visible text out of every parent push builder (#410/#1148)", () => {
    const path = join(srcRoot, "lib/push/notify.ts");
    const source = ts.createSourceFile(path, readFileSync(path, "utf8"), ts.ScriptTarget.ES2022, true);
    const offending: string[] = [];
    const visit = (node: ts.Node): void => {
      if (ts.isPropertyAssignment(node)) {
        const name = ts.isIdentifier(node.name) || ts.isStringLiteral(node.name) ? node.name.text : "";
        if (name === "title" || name === "body") {
          const line = source.getLineAndCharacterOfPosition(node.getStart(source)).line + 1;
          offending.push(`lib/push/notify.ts:${line} ${name}`);
        }
      }
      ts.forEachChild(node, visit);
    };
    visit(source);
    // Mutant: add `title: alert.title`, `body: alert.body`, or a literal string to any PushMessage return.
    // Bundle-owned locKeys remain allowed; provider transport serialization is tested separately.
    expect(offending).toEqual([]);
  });

  it("round-trips bodyKey and bodyParams through the row's JSON metadata with the English fallback", async () => {
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-1", ...data }));
    const alert = await raiseAlert({
      childId: "child-1",
      familyId: "fam-1",
      severity: "warning",
      category: "ai_concern",
      title: "Search query concern on Google",
      body: "A concerning search was conducted on Google",
      bodyKey: "alertBodySearchFlagged",
      params: { engine: "Google" },
      metadata: { source: "test" },
    } as Parameters<typeof raiseAlert>[0]);

    expect(alert.body).toBe("A concerning search was conducted on Google");
    expect(alert.metadata).toEqual({
      source: "test",
      bodyKey: "alertBodySearchFlagged",
      bodyParams: { engine: "Google" },
    });
  });

  it("raises the alert with the English body when a required parameter is missing (#718 review)", async () => {
    // A missing param costs the KEY, not the alert. Throwing here dropped a child-safety alert entirely on a
    // path where the source field can legitimately be empty, which is the regression this row now pins.
    await raiseAlert({
      childId: "child-1",
      familyId: "fam-1",
      severity: "critical",
      category: "tamper",
      title: "Device stopped reporting",
      body: "Pixel 7a has not reported for 45 minutes.",
      bodyKey: "alertBodyDeviceSilent",
      params: { model: "Pixel 7a" },
    });
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const data = prismaMock.alert.create.mock.calls[0][0].data as { metadata?: { bodyKey?: string }; body: string };
    expect(data.metadata?.bodyKey).toBeUndefined();
    expect(data.body).toBe("Pixel 7a has not reported for 45 minutes.");
  });

  it("raises the alert with the English body when the bodyKey is unknown (f4)", async () => {
    // A key this build does not know must cost the key, not the alert: an unrecognised string is a deploy or
    // a typo, never a reason to drop a child-safety alert. Claude's fault f4 survived until this row existed.
    await raiseAlert({
      childId: "child-1",
      familyId: "fam-1",
      severity: "warning",
      category: "tamper",
      title: "Flagged",
      body: "Something happened.",
      bodyKey: "alertBodyNotARealKey",
      params: { anything: "x" },
    } as Parameters<typeof raiseAlert>[0]);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const data = prismaMock.alert.create.mock.calls[0][0].data as { metadata?: { bodyKey?: string }; body: string };
    expect(data.metadata?.bodyKey).toBeUndefined();
    expect(data.body).toBe("Something happened.");
  });

  it("raises a flagged video that carries no channel, with no bodyKey (#718 review)", async () => {    // YouTubeWatchSchema defaults `channel` to "", so this is a real payload, not a hostile one. `channel` is
    // no longer a required param for exactly this case.
    await raiseAlert({
      childId: "child-1",
      familyId: "fam-1",
      severity: "warning",
      category: "web_threat",
      title: "Flagged video",
      body: "A flagged video was watched.",
      bodyKey: "alertBodyYouTubeFlagged",
      params: { channel: "" },
    });
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const data = prismaMock.alert.create.mock.calls[0][0].data as { metadata?: { bodyKey?: string } };
    expect(data.metadata?.bodyKey).toBe("alertBodyYouTubeFlagged");
  });

  it("treats an empty required parameter as missing, and raises the English body (Fable n7)", async () => {
    // `value === ""` is the fail-safe Ahmed's verdict rests on: an empty field is a real payload (a device
    // with no model string), and it must cost the KEY, not the alert. Fable's n7 removed the "" test and
    // every row stayed green, so only the *absent* param was pinned.
    await raiseAlert({
      childId: "child-1",
      familyId: "fam-1",
      severity: "critical",
      category: "tamper",
      title: "Device stopped reporting",
      body: "A device has not reported for 45 minutes.",
      bodyKey: "alertBodyDeviceSilent",
      params: { model: "", minutes: 45 },
    });
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const data = prismaMock.alert.create.mock.calls[0][0].data as {
      metadata?: { bodyKey?: string; bodyParams?: unknown };
      body: string;
    };
    expect(data.metadata?.bodyKey).toBeUndefined();
    expect(data.metadata?.bodyParams).toBeUndefined();
    expect(data.body).toBe("A device has not reported for 45 minutes.");
  });

  it("strips the reserved fields on the empty-param path too (Fable n15)", async () => {
    // The empty-param branch is its own return statement: removing the strip there kept every row green.
    await raiseAlert({
      childId: "child-1",
      familyId: "fam-1",
      severity: "critical",
      category: "tamper",
      title: "Device stopped reporting",
      body: "A device has not reported for 45 minutes.",
      bodyKey: "alertBodyDeviceSilent",
      params: { model: "", minutes: 45 },
      metadata: { source: "test", bodyKey: "alertBodySearchFlagged", bodyParams: { engine: "forged" } },
    } as Parameters<typeof raiseAlert>[0]);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const data = prismaMock.alert.create.mock.calls[0][0].data as { metadata?: Record<string, unknown> };
    expect(data.metadata).toEqual({ source: "test" });
  });

  it("strips a caller's own bodyKey and bodyParams from metadata, validated or not (Fable n9)", async () => {
    // `bodyKey`/`bodyParams` are reserved. A caller that puts its own in `metadata` would otherwise keep
    // them on the paths where the validated pair is dropped — and the app would render an untrusted key
    // as if it had been checked.
    await raiseAlert({
      childId: "child-1",
      familyId: "fam-1",
      severity: "warning",
      category: "tamper",
      title: "Flagged",
      body: "Something happened.",
      bodyKey: "alertBodyNotARealKey",
      params: { anything: "x" },
      metadata: { source: "test", bodyKey: "alertBodySearchFlagged", bodyParams: { engine: "forged" } },
    } as Parameters<typeof raiseAlert>[0]);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const dropped = prismaMock.alert.create.mock.calls[0][0].data as { metadata?: Record<string, unknown> };
    expect(dropped.metadata).toEqual({ source: "test" });

    resetPrismaMock();
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-2", ...data }));
    await raiseAlert({
      childId: "child-1",
      familyId: "fam-1",
      severity: "warning",
      category: "ai_concern",
      title: "Search query concern on Google",
      body: "A concerning search was conducted on Google",
      bodyKey: "alertBodySearchFlagged",
      params: { engine: "Google" },
      metadata: { source: "test", bodyKey: "alertBodyGrooming", bodyParams: { app: "forged" } },
    } as Parameters<typeof raiseAlert>[0]);
    const kept = prismaMock.alert.create.mock.calls[0][0].data as { metadata?: Record<string, unknown> };
    expect(kept.metadata).toEqual({
      source: "test",
      bodyKey: "alertBodySearchFlagged",
      bodyParams: { engine: "Google" },
    });
  });

  it("round-trips alertBodyDeviceRestarted via raiseAlertOnce including gapMinutes=0 and family zone (#889)", async () => {
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-3", ...data }));
    const { alert } = await raiseAlertOnce({
      childId: "child-1",
      familyId: "fam-1",
      deviceId: "dev-1",
      severity: "info",
      category: "device_restarted",
      title: "Device restarted",
      body: "Galaxy Z Flip4 restarted at 14:32 and was back in less than a minute.",
      bodyKey: "alertBodyDeviceRestarted",
      params: {
        model: "Galaxy Z Flip4",
        bootedAt: "2026-11-19T10:32:00.000Z",
        gapMinutes: 0,
        timeZone: "Asia/Dubai",
        utcOffsetMinutes: 240,
      },
      metadata: { type: "device_restarted" },
      dedupeKey: "boot|2026-11-19T10:32:00.000Z|5",
    });

    expect(alert.metadata).toEqual({
      type: "device_restarted",
      bodyKey: "alertBodyDeviceRestarted",
      bodyParams: {
        model: "Galaxy Z Flip4",
        bootedAt: "2026-11-19T10:32:00.000Z",
        gapMinutes: 0,
        timeZone: "Asia/Dubai",
        utcOffsetMinutes: 240,
      },
    });
  });

  it("strips alertBodyDeviceRestarted when model is empty so Arabic never interpolates 'A phone' (#889)", async () => {
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-4", ...data }));
    const { alert } = await raiseAlertOnce({
      childId: "child-1",
      familyId: "fam-1",
      deviceId: "dev-1",
      severity: "warning",
      category: "device_restarted",
      title: "Device restarted",
      body: "A phone restarted at 14:32 and was back after 40 minutes.",
      bodyKey: "alertBodyDeviceRestarted",
      params: {
        model: "",
        bootedAt: "2026-11-19T10:32:00.000Z",
        gapMinutes: 40,
        timeZone: "Asia/Dubai",
        utcOffsetMinutes: 240,
      },
      metadata: { type: "device_restarted" },
      dedupeKey: "boot|2026-11-19T10:32:00.000Z|6",
    });

    expect(alert.metadata).toEqual({ type: "device_restarted" });
  });
});


describe("alert localization defaults (#1148)", () => {
  beforeEach(() => {
    resetPrismaMock();
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-localized", ...data }));
  });

  it.each([
    ["web_threat", {}, "alertBodyWebThreat"],
    ["app_blocked", {}, "alertBodyAppBlocked"],
    ["screen_time_exceeded", {}, "alertBodyScreenTimeExceeded"],
    ["geofence", {}, "alertBodyGeofenceGeneric"],
    ["sos", {}, "alertBodySos"],
    ["ai_concern", {}, "alertBodyAiConcern"],
    ["cyberbullying", {}, "alertBodyCyberbullying"],
    ["self_harm", {}, "alertBodySelfHarm"],
    ["grooming", {}, "alertBodyGrooming"],
    ["tamper", {}, "alertBodyTamper"],
    ["tamper", { type: "replaced" }, "alertBodyAgentUpdated"],
    ["tamper", { type: "location_disabled" }, "alertBodyLocationDisabled"],
    ["tamper", { type: "location_restored" }, "alertBodyLocationRestored"],
    ["tamper", { type: "accessibility_restored" }, "alertBodyAccessibilityRestored"],
    ["tamper", { type: "battery_exemption_lost" }, "alertBodyBatteryExemptionLost"],
    ["tamper", { type: "notifications_off" }, "alertBodyNotificationsOff"],
    // #2167: these four come from a phone or a computer in English only. Mutant: without their keys the parent reads
    // the general "OSRA's protection needs attention" sentence.
    ["tamper", { type: "miui_launch_blocked" }, "alertBodyPhoneBlockedScreen"],
    ["tamper", { type: "tray_pipe_create_failed" }, "alertBodyComputerPartNotStarted"],
    ["tamper", { type: "tray_offline_fallback" }, "alertBodyComputerLocked"],
    ["tamper", { type: "restriction_store_write_failed" }, "alertBodyRestrictionNotSaved"],
    ["tamper", { type: "parent_pin_count_reset" }, "alertBodyPinPaused"],
    ["vpn_detected", {}, "alertBodyVpnDetected"],
    ["install_request", {}, "alertBodyInstallNoName"],
    ["app_first_used", {}, "alertBodyAppFirstUsedNoName"],
    ["unknown_contact", {}, "alertBodyUnknownContact"],
    ["ring", {}, "alertBodyRingGeneric"],
    ["future_category", {}, "alertBodyGeneric"],
  ])("adds a Parent-owned bodyKey for an unkeyed %s alert", async (category, metadata, bodyKey) => {
    await raiseAlertOnce({
      childId: "child-1", familyId: "fam-1", severity: "warning", category,
      title: "English compatibility title", body: "English compatibility body", metadata,
    });
    const data = prismaMock.alert.create.mock.calls[0][0].data as { metadata?: Record<string, unknown>; body: string };
    expect(data.metadata?.bodyKey).toBe(bodyKey);
    expect(data.metadata?.bodyParams).toEqual({});
    expect(data.body).toBe("English compatibility body");
  });

  it("derives device-replacement params only from server metadata", async () => {
    await raiseAlertOnce({
      childId: "child-1", familyId: "fam-1", severity: "warning", category: "tamper",
      title: "A device was connected again", body: "English compatibility body",
      metadata: { type: "device_replaced", replacedModel: "Old phone", newModel: "New phone" },
    });
    const data = prismaMock.alert.create.mock.calls[0][0].data as { metadata?: Record<string, unknown> };
    expect(data.metadata).toMatchObject({
      bodyKey: "alertBodyDeviceReplaced",
      bodyParams: { replacedModel: "Old phone", newModel: "New phone" },
    });
  });
});


describe("ring alert body keys", () => {
  beforeEach(() => resetPrismaMock());

  it("accepts valid dismissal params and keeps the English fallback without a count", async () => {
    const input = {
      childId: "child-1", familyId: "fam-1", severity: "warning" as const, category: "ring",
      title: "Phone ring", body: "The ring alert was dismissed on the phone. It is ringing again.",
      bodyKey: "alertBodyRingChildDismissed",
    };
    await raiseAlert({ ...input, params: { ringId: "ring-1", dismissalCount: 2 } });
    const valid = prismaMock.alert.create.mock.calls[0][0].data as { metadata?: Record<string, unknown> };
    expect(valid.metadata?.bodyKey).toBe("alertBodyRingChildDismissed");
    expect(valid.metadata?.bodyParams).toEqual({ ringId: "ring-1", dismissalCount: 2 });

    await raiseAlert({ ...input, params: { ringId: "ring-1" } });
    const missing = prismaMock.alert.create.mock.calls[1][0].data as { metadata?: Record<string, unknown>; body: string };
    expect(missing.metadata?.bodyKey).toBeUndefined();
    expect(missing.body).toBe("The ring alert was dismissed on the phone. It is ringing again.");
  });
});
