// Uploads carry a reference to the family's settings period. The rule on its own; the routes are in consent-period-db.
import { afterEach, describe, expect, it, vi } from "vitest";
import { currentConsentPeriod, fromEndedPeriod } from "../src/lib/consentPeriod.js";
import { lastNewStart, openedByBirthday } from "../src/lib/marketGate.js";

const day = (n: number) => new Date(Date.UTC(2026, 11, n));
const NOW = day(20);
const rec = (id: string, granted: number, over: { expires?: number; revoked?: number; region?: string } = {}) => ({
  id, jurisdiction: over.region ?? "US", grantedAt: day(granted),
  expiresAt: over.expires ? day(over.expires) : null, revokedAt: over.revoked ? day(over.revoked) : null,
});
const at = (...records: ReturnType<typeof rec>[]) => currentConsentPeriod("child-1", records, null, NOW);

afterEach(() => vi.unstubAllEnvs());

describe("the current settings period", () => {
  it("keeps its reference and its start when consent is renewed, also through several renewals", () => {
    const first = at(rec("a", 1, { expires: 25 }));
    expect(first).toMatchObject({ startedAt: day(1), hasEarlier: false });
    // Mutant: the newest record alone gives every renewal a new reference.
    expect(at(rec("a", 1, { expires: 25 }), rec("b", 5))).toEqual(first);
    // Mutant: "ends after" instead of "ends at or after" breaks a renewal that starts where the old one ends.
    expect(at(rec("a", 1, { expires: 5 }), rec("b", 5, { expires: 9 }), rec("c", 8))).toEqual(first);
    // The order of the rows doesn't matter.
    expect(at(rec("c", 8), rec("a", 1, { expires: 5 }), rec("b", 5, { expires: 9 }))).toEqual(first);
  });

  it("starts again after a withdrawal, an expiry and a change of region", () => {
    const first = at(rec("a", 1))!;
    const cases = {
      withdrawal: at(rec("a", 1, { revoked: 5 }), rec("b", 6)),
      expiry: at(rec("a", 1, { expires: 5 }), rec("b", 6)),
      region: at(rec("a", 1), rec("b", 6, { region: "EU" })),
    };
    for (const [name, period] of Object.entries(cases)) {
      expect(period, name).toMatchObject({ startedAt: day(6), hasEarlier: true });
      expect(period!.reference, name).not.toBe(first.reference);
    }
  });

  it("never joins a withdrawn record, whatever the two times say", () => {
    // Mutant: comparing the withdrawal with the next record's start joins them when two servers' clocks differ.
    expect(at(rec("a", 1, { revoked: 7 }), rec("b", 6))).toMatchObject({ startedAt: day(6), hasEarlier: true });
    expect(at(rec("a", 1, { revoked: 6 }), rec("b", 6))).toMatchObject({ startedAt: day(6), hasEarlier: true });
  });

  it("starts again when the family moves away and back, also when the first consent never ran out", () => {
    const home = at(rec("a", 1))!;
    const away = at(rec("a", 1), rec("b", 6, { region: "EU" }))!;
    const back = at(rec("a", 1), rec("b", 6, { region: "EU" }), rec("c", 12))!;
    // Mutant: skipping the records of another region gives back the first reference.
    expect(back).toMatchObject({ startedAt: day(12), hasEarlier: true });
    expect(new Set([home.reference, away.reference, back.reference]).size).toBe(3);
    // A renewal after the return keeps the new period.
    expect(at(rec("a", 1), rec("b", 6, { region: "EU" }), rec("c", 12), rec("d", 15))).toEqual(back);
    // The consent of the other region ran out, and the first one is valid again without a new grant.
    const ranOut = at(rec("a", 1), rec("b", 6, { region: "EU", expires: 9 }))!;
    expect(ranOut).toMatchObject({ startedAt: day(9), hasEarlier: true });
    expect(ranOut.reference).not.toBe(home.reference);
  });

  it("gives records of the same moment one reference, in any order", () => {
    const first = at(rec("m", 1))!;
    // Mutant: a reference made from a record's ID changes with the order, or when the second one comes.
    for (const other of ["a", "z"]) {
      expect(at(rec("m", 1), rec(other, 1))).toEqual(first);
      expect(at(rec(other, 1), rec("m", 1))).toEqual(first);
    }
    const mixed = [rec("m", 1), rec("n", 6, { region: "EU" }), rec("o", 6)];
    expect(at(...mixed)).toEqual(at(...mixed.reverse()));
    // Two periods that carry the same start are still two.
    expect(at(rec("m", 1, { revoked: 1 }), rec("n", 1))!.reference).not.toBe(first.reference);
  });

  it("keeps the period when a shorter renewal ends before the first consent", () => {
    expect(at(rec("a", 1), rec("b", 5, { expires: 8 }))).toEqual(at(rec("a", 1)));
  });

  it("counts a consent whose server clock is ahead", () => {
    expect(at(rec("a", 21))).toMatchObject({ startedAt: day(21) });
    expect(at(rec("a", 1, { expires: 25 }), rec("b", 21))).toEqual(at(rec("a", 1)));
  });

  it("is null when no consent is valid now", () => {
    expect(at()).toBeNull();
    expect(at(rec("a", 1, { revoked: 5 }))).toBeNull();
    expect(at(rec("a", 1, { expires: 20 }))).toBeNull();
  });

  it("differs per child and per server secret, and shows no ID", () => {
    vi.stubEnv("VAULT_KEY", "one");
    const mine = at(rec("record-a", 1))!.reference;
    expect(mine).toMatch(/^[\w-]{43}$/);
    expect(currentConsentPeriod("child-2", [rec("record-a", 1)], null, NOW)!.reference).not.toBe(mine);
    vi.stubEnv("VAULT_KEY", "two");
    expect(at(rec("record-a", 1))!.reference).not.toBe(mine);
  });

  it("does not run in production without a secret", () => {
    vi.stubEnv("VAULT_KEY", "");
    vi.stubEnv("INTERNAL_HMAC_SECRET", "");
    vi.stubEnv("NODE_ENV", "production");
    expect(() => at(rec("a", 1))).toThrow("required in production");
  });
});

describe("an item from an earlier period", () => {
  const first = at(rec("a", 1))!;
  const second = at(rec("a", 1, { revoked: 5 }), rec("b", 6))!;

  it("is recognised by its reference, which decides alone", () => {
    expect(fromEndedPeriod(second, { reference: second.reference, capturedAt: day(2) })).toBe(false);
    expect(fromEndedPeriod(second, { reference: first.reference, capturedAt: day(7) })).toBe(true);
    expect(fromEndedPeriod(second, { reference: "short" })).toBe(true);
  });

  it("is recognised by its time when it has no reference", () => {
    expect(fromEndedPeriod(second, { capturedAt: day(2) })).toBe(true);
    expect(fromEndedPeriod(second, { capturedAt: new Date(day(6).getTime() - 1) })).toBe(true);
    expect(fromEndedPeriod(second, { capturedAt: day(6) })).toBe(false);
    expect(fromEndedPeriod(second, { capturedAt: day(7).toISOString() })).toBe(false);
  });

  it("is accepted with neither, and in a child's first period whatever the phone's clock says", () => {
    expect(fromEndedPeriod(second, {})).toBe(false);
    // Mutant: judging the time in a first period throws away everything from a phone whose clock is slow.
    expect(fromEndedPeriod(first, { capturedAt: new Date(0) })).toBe(false);
  });

  it("is refused when no period is open", () => {
    expect(fromEndedPeriod(null, {})).toBe(true);
  });
});

describe("a pause while consent stays valid", () => {
  const records = [rec("a", 1), rec("b", 6)];
  const after = (newStart: Date | null) => currentConsentPeriod("child-1", records, newStart, NOW)!;

  it("starts a new period at its end, and again after a second one", () => {
    const before = after(null);
    const first = after(day(8));
    const second = after(day(12));
    expect(first).toMatchObject({ startedAt: day(8), hasEarlier: true });
    expect(second).toMatchObject({ startedAt: day(12), hasEarlier: true });
    expect(new Set([before.reference, first.reference, second.reference]).size).toBe(3);
    expect(fromEndedPeriod(second, { reference: first.reference, capturedAt: day(13) })).toBe(true);
  });

  it("keeps the references that phones got before pauses counted", () => {
    // Taken from the version before (#2140), with the fixed key of a development server.
    for (const name of ["VAULT_KEY", "INTERNAL_HMAC_SECRET"]) vi.stubEnv(name, "");
    const unbroken = "EjW7pQqvPUDHmTlJL0GdmM9YCZhJgeFfIADAR0sKVNs";
    expect(after(null).reference).toBe(unbroken);
    expect(after(new Date(Date.UTC(2020, 0, 1))).reference).toBe(unbroken);
    const withdrawn = [rec("a", 1, { revoked: 5 }), rec("b", 6)];
    expect(currentConsentPeriod("child-1", withdrawn, null, NOW)!.reference).toBe("YHr7yZck0VZGhLO9spWonSYLhoRBorwDFg5UeIktaDk");
    // A real pause still ends them.
    expect(after(day(8)).reference).not.toBe(unbroken);
  });

  it("changes nothing when it ended before this consent began", () => {
    // Mutant: counting it anyway gives a family whose child turned 13 long ago a new reference with every change.
    expect(after(new Date(day(1).getTime() - 1))).toEqual(after(null));
    expect(after(day(1))).toEqual(after(null));
  });
});

describe("a 13th birthday that opens a child", () => {
  const PROD = { NODE_ENV: "production" } as NodeJS.ProcessEnv;
  const born = new Date(Date.UTC(2013, 11, 10));
  const family = (timezone: string, region = "US") => ({ region, timezone, timezoneSource: "parent" });

  it("counts from the start of the day in the family's zone, the same at every call", () => {
    for (const [zone, utc] of [["America/New_York", "2026-12-10T05:00:00.000Z"], ["Pacific/Honolulu", "2026-12-10T10:00:00.000Z"], ["Pacific/Guam", "2026-12-09T14:00:00.000Z"]] as const) {
      expect(openedByBirthday(born, family(zone), day(11), PROD)?.toISOString(), zone).toBe(utc);
      expect(openedByBirthday(born, family(zone), new Date(utc), PROD)?.toISOString(), zone).toBe(utc);
      expect(openedByBirthday(born, family(zone), day(400), PROD)?.toISOString(), zone).toBe(utc);
      expect(openedByBirthday(born, family(zone), new Date(Date.parse(utc) - 1), PROD), zone).toBeNull();
    }
    const unset = { region: "US", timezone: "UTC", timezoneSource: "default" };
    expect(openedByBirthday(born, unset, day(12), PROD)?.toISOString()).toBe("2026-12-10T12:00:00.000Z");
    const leapDay = new Date(Date.UTC(2012, 1, 29));
    expect(openedByBirthday(leapDay, family("America/New_York"), day(1), PROD)?.toISOString()).toBe("2025-03-01T05:00:00.000Z");
  });

  it("is no start for a child outside that rule, without a date, or where the rules don't apply", () => {
    expect(openedByBirthday(born, family("Europe/Paris", "EU"), day(11), PROD)).toBeNull();
    expect(openedByBirthday(null, family("America/New_York"), day(11), PROD)).toBeNull();
    expect(openedByBirthday(born, family("America/New_York"), day(11), {} as NodeJS.ProcessEnv)).toBeNull();
  });

  it("gives way to a later stored start, and wins over an earlier one", () => {
    vi.stubEnv("NODE_ENV", "production");
    vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "");
    const child = (protectionRestartedAt: Date | null) => ({ birthDate: born, protectionRestartedAt, family: family("America/New_York") });
    expect(lastNewStart(child(null), day(20))?.toISOString()).toBe("2026-12-10T05:00:00.000Z");
    expect(lastNewStart(child(day(9)), day(20))?.toISOString()).toBe("2026-12-10T05:00:00.000Z");
    expect(lastNewStart(child(day(15)), day(20))).toEqual(day(15));
    expect(lastNewStart({ ...child(day(15)), family: null }, day(20))).toEqual(day(15));
  });
});
