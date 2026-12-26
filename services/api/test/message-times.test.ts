import { describe, expect, it } from "vitest";
import { messageTimes } from "../src/lib/messageReplay.js";

/** ADR-0096: the parent sees when a message was written, and when it was read if that is all the phone knows. */
describe("messageTimes", () => {
  const now = Date.UTC(2026, 11, 26, 12);
  const minute = 60_000;
  const day = 24 * 60 * minute;

  it("an older phone that says nothing gives no time", () => {
    expect(messageTimes(null, null, now)).toEqual({});
    expect(messageTimes(undefined, undefined, now)).toEqual({});
  });

  it("keeps the time of reading for a message that waited", () => {
    expect(messageTimes(null, 30 * minute, now)).toEqual({ capturedAt: new Date(now - 30 * minute) });
    expect(messageTimes(null, 0, now)).toEqual({ capturedAt: new Date(now) });
  });

  it("keeps both when the app gave its own time", () => {
    expect(messageTimes(now - 40 * minute, 30 * minute, now))
      .toEqual({ capturedAt: new Date(now - 30 * minute), writtenAt: new Date(now - 40 * minute) });
  });

  // Mutants: no limit on this side; compared with now instead of the reading.
  it.each([
    ["equal to the reading", -30 * minute, true],
    ["1 ms after the reading", -30 * minute + 1, false],
    ["7 days before the reading", -30 * minute - 7 * day, true],
    ["older than that", -30 * minute - 7 * day - 1, false],
  ])("believes a time %s: %s", (_name, offset, believed) => {
    expect(messageTimes(now + offset, 30 * minute, now).writtenAt).toEqual(believed ? new Date(now + offset) : undefined);
  });
});
