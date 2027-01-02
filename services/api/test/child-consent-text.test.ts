import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { CHILD_CONSENT_TEXTS, childConsentTextFields } from "../src/lib/childConsentText.js";
import { familyRoutes } from "../src/routes/family.js";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const LOCALES = ["en", "ar", "fr", "id", "ms", "tr", "ur"];
const NONE = { textVersion: null, textLocale: null, textHash: null };
const arb = (locale: string): Record<string, string> =>
  JSON.parse(readFileSync(new URL(`../../../apps/parent-app/lib/l10n/app_${locale}.arb`, import.meta.url), "utf8"));
const hashOf = (...words: string[]) => createHash("sha256").update(words.join("\n"), "utf8").digest("hex");

describe("the text a parent was shown when giving consent for a child", () => {
  // Mutant: change one letter of a text here or in the app.
  it.each([
    ["child-add-v1", ["consentNotice", "p04GuardianConfirm"]],
    ["child-add-box-v1", ["p04GuardianConfirm"]],
    ["child-again-v1", ["consentRegrantNotice", "p04GuardianConfirm"]],
  ] as const)("%s has the words of the Parent app in every language", (version, keys) => {
    expect(Object.keys(CHILD_CONSENT_TEXTS[version]).sort()).toEqual([...LOCALES].sort());
    for (const locale of LOCALES) {
      const words = arb(locale);
      expect(childConsentTextFields({ version, locale }), locale).toEqual({
        textVersion: version,
        textLocale: locale,
        textHash: hashOf(...keys.map((key) => words[key])),
      });
    }
  });

  // Mutants: store the version the app named although the server doesn't know it; look the names up without hasOwn.
  it.each([
    undefined,
    { version: "child-add-v0", locale: "en" },
    { version: "child-add-v1", locale: "de" },
    { version: "toString", locale: "length" },
    { version: "child-add-v1", locale: "constructor" },
  ])("nothing is made up for %j", (shown) => expect(childConsentTextFields(shown)).toEqual(NONE));

  describe("the routes", () => {
    let app: Awaited<ReturnType<typeof buildApp>>;
    beforeEach(async () => {
      resetPrismaMock();
      prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [] });
      prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", region: "EU", timezone: "Asia/Dubai" });
      prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", birthDate: new Date("2014-05-01") });
      prismaMock.consentRecord.create.mockResolvedValue({ id: "consent-1" });
      prismaMock.device.findMany.mockResolvedValue([]);
      app = await buildApp(familyRoutes, "/v1/family");
    });
    const give = async (extra: object) => {
      const res = await app.inject({
        method: "POST",
        url: "/v1/family/children/child-1/consent",
        headers: authHeader(app),
        payload: { method: "checkbox_attestation", jurisdiction: "EU", ...extra },
      });
      return { status: res.statusCode, data: prismaMock.consentRecord.create.mock.calls[0]?.[0].data };
    };

    it("keeps version, language and the server's own hash", async () => {
      const { status, data } = await give({ shownText: { version: "child-again-v1", locale: "ar", textHash: "f".repeat(64) } });
      const words = arb("ar");
      expect(status).toBe(201);
      expect(data).toMatchObject({
        textVersion: "child-again-v1",
        textLocale: "ar",
        textHash: hashOf(words.consentRegrantNotice, words.p04GuardianConfirm),
      });
    });

    it("adding a child keeps them too", async () => {
      prismaMock.child.create.mockResolvedValue({ id: "child-2", displayName: "Maya", birthDate: new Date("2014-05-01") });
      const res = await app.inject({
        method: "POST",
        url: "/v1/family/children",
        headers: authHeader(app),
        payload: {
          displayName: "Maya",
          birthDate: "2014-05-01",
          consent: { method: "checkbox_attestation", jurisdiction: "EU", shownText: { version: "child-add-v1", locale: "fr" } },
        },
      });
      const words = arb("fr");
      expect(res.statusCode).toBe(201);
      expect(prismaMock.consentRecord.create.mock.calls[0][0]).toMatchObject({
        data: { textVersion: "child-add-v1", textLocale: "fr", textHash: hashOf(words.consentNotice, words.p04GuardianConfirm) },
      });
    });

    it("an older app that names no text can still give consent", async () => {
      const { status, data } = await give({});
      expect(status).toBe(201);
      expect(data).toMatchObject(NONE);
    });
  });
});
