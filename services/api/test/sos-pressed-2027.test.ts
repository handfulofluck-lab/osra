import { beforeEach, describe, expect, it, vi } from "vitest";
import { prismaMock, resetPrismaMock } from "./helpers.js";

/**
 * #2027: an SOS can wait offline for hours. The parent sees when the child pressed, and that it arrived late, but an
 * SOS never looks older than we know it is.
 *
 * Mutants: take `tappedAt` instead of `waitedMs`; accept more than 24 hours; let a phone set the server's own fields.
 */
vi.mock("../src/db.js", () => ({ prisma: prismaMock }));

import { setEmailSender, type EmailMessage } from "../src/lib/email/index.js";
import { sosAlertEmail } from "../src/lib/email/templates.js";
import { dispatchSosOutOfBandChannels, initialSosMetadata, readSosPressed } from "../src/lib/sosDelivery.js";

const ARRIVED = "2026-12-23T18:00:00.000Z";
const HOUR = 3_600_000;
const stamp = (metadata: Record<string, unknown>) => readSosPressed(initialSosMetadata(metadata, ARRIVED));
const NOT_KNOWN = { at: null, late: false };

describe("when an SOS was pressed (#2027)", () => {
  beforeEach(() => resetPrismaMock());

  it("is the arrival minus the time it waited, late from 2 minutes on", () => {
    expect(stamp({ waitedMs: String(8 * HOUR) })).toEqual({ at: "2026-12-23T10:00:00.000Z", late: true });
    expect(stamp({ waitedMs: 119_000 })).toEqual({ at: "2026-12-23T17:58:01.000Z", late: false });
    expect(stamp({ waitedMs: 120_000 })).toEqual({ at: "2026-12-23T17:58:00.000Z", late: true });
    expect(stamp({ waitedMs: 24 * HOUR }).late).toBe(true);
  });

  it("falls back to the arrival without a usable value", () => {
    for (const waitedMs of [undefined, null, "", "x", "-1", "1e9", -1, 24 * HOUR + 1, Infinity, NaN, {}, true]) {
      expect(stamp({ waitedMs })).toEqual(NOT_KNOWN);
    }
  });

  it("does not trust the phone's time of day: a clock 3 hours wrong never makes a fresh SOS late", () => {
    for (const tappedAt of ["2026-12-23T15:00:00Z", "2026-12-23T21:00:00Z"]) {
      expect(stamp({ tappedAt })).toEqual(NOT_KNOWN);
      expect(stamp({ tappedAt, waitedMs: "60000" })).toEqual({ at: "2026-12-23T17:59:00.000Z", late: false });
    }
  });

  it("a phone cannot set the server's own fields", () => {
    expect(stamp({ sosPressedAt: "2026-12-23T03:00:00.000Z", sosArrivedLate: true })).toEqual(NOT_KNOWN);
  });

  it("the email says when it was pressed, and only for a late one that it arrived late", async () => {
    const sent: EmailMessage[] = [];
    setEmailSender({
      name: "capture",
      send: async (message: EmailMessage) => {
        sent.push(message);
        return { ok: true as const, id: "1" };
      },
    });
    prismaMock.parent.findMany.mockResolvedValue([
      { id: "p1", email: "parent@example.invalid", role: "owner", permissions: [], language: "en" },
    ]);
    prismaMock.family.findUnique.mockResolvedValue({ timezone: "UTC" });
    prismaMock.child.findMany.mockResolvedValue([]);
    const send = (metadata: Record<string, unknown>) =>
      dispatchSosOutOfBandChannels(
        "fam-1",
        {
          id: "sos-1",
          childId: "child-1",
          category: "sos",
          createdAt: new Date(ARRIVED),
          metadata: initialSosMetadata(metadata, ARRIVED),
        } as never,
        "Lina",
      );
    try {
      await send({ waitedMs: String(8 * HOUR) });
      await send({ waitedMs: "1500" });
      await send({});
      const place = { lat: "25.11", lng: "55.2", ageSeconds: "300" };
      await send({ ...place });
      await send({ ...place, waitedMs: "1500" });
    } finally {
      setEmailSender(null);
    }
    expect(sent).toHaveLength(5);
    expect(sent[0].text).toContain("10:00");
    expect(sent[0].text).not.toContain("18:00");
    expect(sent[0].text).toContain("It arrived late.");
    expect(sent[1].text).toContain("17:59");
    expect(sent[1].text).not.toContain("It arrived late.");
    expect(sent[1].text).toContain("pressed the SOS button");
    // The phone was restarted while the SOS waited: only the arrival is known. Mutant: drop `pressTimeUnknown`.
    expect(sent[2].text).toContain("OSRA received an SOS alert from \u2068Lina\u2069 at");
    expect(sent[2].text).toContain("18:00");
    expect(sent[2].text).not.toMatch(/pressed|late/i);
    // An undated place then has no age either. Mutant: count its age back from the arrival (17:55).
    expect(sent[3].text).toContain("The time of this position is not known.");
    expect(sent[3].text).not.toContain("17:5");
    expect(sent[4].text).toContain("17:54");
  });

  it("says received, never pressed, in all seven languages when only the arrival is known", () => {
    const received = {
      en: "OSRA received an SOS alert from",
      ar: "وصل إلى تطبيق أسرة تنبيه استغاثة",
      fr: "a été reçue par OSRA le",
      id: "OSRA menerima peringatan SOS dari",
      ms: "OSRA menerima amaran SOS daripada",
      tr: "SOS uyarısı OSRA’ya",
      ur: "SOS الرٹ",
    } as const;
    const pressed = /pressed|تم الضغط|appuyé|menekan|bastı|دبایا/;
    for (const [locale, sentence] of Object.entries(received)) {
      for (const childName of ["Lina", ""]) {
        const opts = { childName, triggeredAtIso: ARRIVED, link: "https://app.osratech.com" };
        const { text } = sosAlertEmail("p@example.invalid", { ...opts, pressTimeUnknown: true }, locale as keyof typeof received);
        expect(text).toContain(sentence);
        expect(text).not.toMatch(pressed);
        expect(sosAlertEmail("p@example.invalid", opts, locale as keyof typeof received).text).toMatch(pressed);
      }
    }
  });

  it("has the sentence in all seven languages", () => {
    const opts = { childName: "Lina", triggeredAtIso: ARRIVED, arrivedLate: true, link: "https://app.osratech.com" };
    const late = {
      en: "It arrived late.",
      ar: "وصل التنبيه متأخرًا.",
      fr: "L’alerte est arrivée en retard.",
      id: "Peringatan tiba terlambat.",
      ms: "Amaran tiba lewat.",
      tr: "Uyarı geç ulaştı.",
      ur: "الرٹ دیر سے پہنچا۔",
    } as const;
    for (const [locale, sentence] of Object.entries(late)) {
      expect(sosAlertEmail("p@example.invalid", opts, locale as keyof typeof late).text).toContain(sentence);
      expect(sosAlertEmail("p@example.invalid", { ...opts, arrivedLate: false }, locale as keyof typeof late).text).not.toContain(sentence);
    }
  });
});
