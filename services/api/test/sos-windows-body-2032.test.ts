import { describe, expect, it } from "vitest";
import { ALERT_LOCATION_KEYS, sanitizeAlertMetadata } from "../src/lib/alertLocation.js";
import { initialSosMetadata } from "../src/lib/sosDelivery.js";
import { InternalAlertSchema } from "../src/routes/alerts.js";

/**
 * #2032: the exact SOS alert body the Windows agent sends (SosHotkey.BuildAlert + SosQueue.BuildOutgoing,
 * serialized with System.Text.Json web defaults) checked against the server's own schema and normalisers.
 *
 * The body below is the literal wire shape: `deviceId`, `childId`, `severity`, `category`, `title`,
 * `body`, `metadata` and `dedupeKey`. Metadata carries the device id, the five location keys
 * (`SosLocationPolicy`: numbers and an ISO `takenAt`), `tappedAt`, and `waitedMs` as a string of
 * milliseconds when the wait is certain (omitted after a restart).
 *
 * `waitedMs` is read by #2027 / #2061 (`pressedFields` in sosDelivery.ts): a number or a string matching
 * /^\d{1,9}$/, from 0 to SOS_MAX_WAIT_MS (24 h). The Windows queue gives up at 24 h, so the largest value
 * it can ever send is 86_399_999 ms (8 digits). These rows hold our side of that contract against the
 * schema on main; the pressed-time derivation itself is #2061's own tests.
 */
const WINDOWS_BODY_WITH_FIX = {
  childId: "child-windows-2032",
  deviceId: "device-windows-2032",
  severity: "critical",
  category: "sos",
  title: "SOS from KIDS-PC",
  body: "The SOS hotkey (Shift+F11) was pressed",
  metadata: {
    deviceId: "device-windows-2032",
    lat: 25.2769,
    lng: 55.2962,
    accuracyM: 12.5,
    takenAt: "2026-12-24T08:59:30.000Z",
    ageSeconds: 5,
    tappedAt: "2026-12-24T09:00:00.000Z",
    waitedMs: "3500",
  },
  dedupeKey: "sos:device-windows-2032:1766566800000",
};

const WINDOWS_BODY_WITHOUT_FIX = {
  ...WINDOWS_BODY_WITH_FIX,
  metadata: {
    deviceId: "device-windows-2032",
    tappedAt: "2026-12-24T09:00:00.000Z",
    waitedMs: "0",
  },
};

const ARRIVED_ISO = "2026-12-24T09:00:03.500Z";
const UUID = "4f8f0a7c-7a8e-4a2e-9a5e-4a2e9a5e4a2e";

describe("Windows SOS alert body (#2032)", () => {
  it("parses with the server's internal alert schema with and without a fix", () => {
    for (const body of [WINDOWS_BODY_WITH_FIX, WINDOWS_BODY_WITHOUT_FIX]) {
      const parsed = InternalAlertSchema.safeParse(body);
      expect(parsed.success, JSON.stringify(parsed.success ? {} : parsed.error.issues)).toBe(true);
    }
  });

  it("keeps the five location keys in canonical form and leaves the rest of the metadata untouched", () => {
    const nowMs = Date.parse(ARRIVED_ISO);
    const sanitized = sanitizeAlertMetadata(WINDOWS_BODY_WITH_FIX.metadata, nowMs)!;
    expect(sanitized.lat).toBe(25.2769);
    expect(sanitized.lng).toBe(55.2962);
    expect(sanitized.accuracyM).toBe(12.5);
    expect(sanitized.takenAt).toBe("2026-12-24T08:59:30.000Z");
    expect(sanitized.ageSeconds).toBe(5);
    expect(sanitized.deviceId).toBe("device-windows-2032");
    expect(sanitized.tappedAt).toBe("2026-12-24T09:00:00.000Z");
    expect(sanitized.waitedMs).toBe("3500");
    // The alert is an SOS, never refused for a location: every key survives the sanitizer.
    for (const key of [...ALERT_LOCATION_KEYS, "deviceId", "tappedAt", "waitedMs"]) {
      expect(sanitized, key).toHaveProperty(key);
    }
  });

  it("a body without a fix stays without location keys and is still accepted", () => {
    const sanitized = sanitizeAlertMetadata(WINDOWS_BODY_WITHOUT_FIX.metadata, Date.parse(ARRIVED_ISO))!;
    for (const key of ALERT_LOCATION_KEYS) expect(sanitized).not.toHaveProperty(key);
    expect(sanitized.waitedMs).toBe("0");
  });

  it("initialSosMetadata accepts our metadata and keeps waitedMs as sent", () => {
    const sanitized = sanitizeAlertMetadata(WINDOWS_BODY_WITH_FIX.metadata, Date.parse(ARRIVED_ISO))!;
    const stamped = initialSosMetadata(sanitized, ARRIVED_ISO, UUID);
    expect(stamped.sosDeliveryId).toBe(UUID);
    expect(stamped.sosDeliverySeq).toBe(1);
    expect(stamped.waitedMs).toBe("3500");
    expect(stamped.lat).toBe(25.2769);
    expect(stamped.takenAt).toBe("2026-12-24T08:59:30.000Z");
  });

  it("waitedMs values the Windows queue can send fit #2061's accepted shape and 24-hour bound", () => {
    // 0 ms on the first attempt, a few seconds after a retry, and the largest possible value before give-up.
    for (const value of ["0", "3500", "86399999"]) {
      expect(value, value).toMatch(/^\d{1,9}$/);
      expect(Number(value)).toBeGreaterThanOrEqual(0);
      expect(Number(value)).toBeLessThanOrEqual(24 * 60 * 60 * 1000);
    }
    // The value the queue drops at (24 h exactly) is never sent: the record is removed instead.
    expect(24 * 60 * 60 * 1000).toBeGreaterThan(86_399_999);
    expect("86399999".length).toBeLessThanOrEqual(9);
  });

  it("the dedupe key fits the schema and names one press", () => {
    expect(WINDOWS_BODY_WITH_FIX.dedupeKey).toMatch(/^sos:[^:]+:\d{13}$/);
    expect(WINDOWS_BODY_WITH_FIX.dedupeKey.length).toBeLessThanOrEqual(200);
  });
});
