import { describe, expect, it } from "vitest";
import { recordedUsageDay, recordedUsageWindow } from "../src/lib/usageModel.js";

describe("ADR-0074 recordedUsageDay pure function (#1926)", () => {
  it("estimate only: a device without a total uses its attributed minutes", () => {
    expect(recordedUsageDay([{ app: "x", minutes: 40, deviceId: "A" }])).toEqual({
      minutes: 40,
      estimate: true,
      mixedIdentity: false,
    });
  });

  it("mixed identity only: unidentified total plus identified total sums and marks mixed identity", () => {
    expect(recordedUsageDay([
      { app: "*", minutes: 55, deviceId: "" },
      { app: "*", minutes: 20, deviceId: "A" },
    ])).toEqual({ minutes: 75, estimate: false, mixedIdentity: true });
  });

  it("both markers on one date: unidentified total plus identified app-only device", () => {
    expect(recordedUsageDay([
      { app: "*", minutes: 15, deviceId: "" },
      { app: "x", minutes: 40, deviceId: "A" },
    ])).toEqual({ minutes: 55, estimate: true, mixedIdentity: true });
  });

  it("neither marker: a total suppresses its own attributed apps", () => {
    expect(recordedUsageDay([
      { app: "*", minutes: 55, deviceId: "A" },
      { app: "x", minutes: 40, deviceId: "A" },
    ])).toEqual({ minutes: 55, estimate: false, mixedIdentity: false });
  });

  it("R1a: an event from another identified device counts as its own estimate", () => {
    expect(recordedUsageDay(
      [{ app: "x", minutes: 40, deviceId: "A" }],
      [{ app: "x", minutes: 30, deviceId: "B" }],
    )).toEqual({ minutes: 70, estimate: true, mixedIdentity: false });
  });

  it("same-device rollup and event reconcile by the larger, not the sum", () => {
    expect(recordedUsageDay(
      [{ app: "x", minutes: 40, deviceId: "A" }],
      [{ app: "x", minutes: 30, deviceId: "A" }],
    )).toEqual({ minutes: 40, estimate: true, mixedIdentity: false });
  });

  it("unidentified excess counts only when no bucket has a total", () => {
    expect(recordedUsageDay(
      [{ app: "x", minutes: 40, deviceId: "A" }],
      [{ app: "y", minutes: 30, deviceId: "" }],
    )).toEqual({ minutes: 70, estimate: true, mixedIdentity: false });
  });

  it("reversed identity: unidentified apps stay in the app list only when a total exists", () => {
    const detail = recordedUsageDay(
      [{ app: "*", minutes: 15, deviceId: "A" }, { app: "x", minutes: 40, deviceId: "" }],
    );
    expect(detail).toEqual({ minutes: 15, estimate: false, mixedIdentity: false });
  });

  it("window control: 40 + 75 gives 115 and average 57.5, inheriting both markers", () => {
    const estimateOnly = recordedUsageDay([{ app: "x", minutes: 40, deviceId: "A" }]);
    const mixedOnly = recordedUsageDay([
      { app: "*", minutes: 55, deviceId: "" },
      { app: "*", minutes: 20, deviceId: "A" },
    ]);
    expect(recordedUsageWindow([estimateOnly, mixedOnly])).toEqual({
      minutes: 115,
      average: 57.5,
      estimate: true,
      mixedIdentity: true,
    });
  });
});
