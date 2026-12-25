import { describe, expect, it } from "vitest";
import { PREVIEW_MAX_CHARS, cutPreview } from "../src/lib/previewCut.js";

const FAMILY = "👨‍👩‍👧‍👦"; // one character on the screen, 11 UTF-16 units
const fill = (n: number) => "x".repeat(n);

describe("cutPreview", () => {
  it("returns a text that fits as it is, a broken one included", () => {
    for (const text of ["", "hi", fill(240), `${fill(237)}[ph`, "\ud83d"]) expect(cutPreview(text)).toBe(text);
  });

  it("keeps the 240 limit and plain text filled up to it", () => {
    expect(PREVIEW_MAX_CHARS).toBe(240);
    expect(cutPreview(fill(600))).toBe(fill(240));
  });

  // Mutant: a plain slice splits every one of these.
  it.each([
    ["emoji", "😀"],
    ["joined emoji", FAMILY],
    ["flag", "🇦🇪"],
    ["skin tone", "👍🏽"],
    ["Arabic letter with its marks", "بَّ"],
    ["Latin letter with a separate accent", "e\u0301"],
  ])("never splits a character: %s", (_name, char) => {
    for (let before = 241 - char.length; before < 240; before++) {
      expect(cutPreview(`${fill(before)}${char}tail`)).toBe(fill(before));
    }
    expect(cutPreview(`${fill(240 - char.length)}${char}tail`)).toBe(`${fill(240 - char.length)}${char}`);
  });

  it.each(["[num]", "[phone]", "[email]"])("never splits %s", (mark) => {
    for (let before = 241 - mark.length; before < 240; before++) {
      expect(cutPreview(`${fill(before)}${mark} tail`)).toBe(fill(before));
    }
    expect(cutPreview(`${fill(240 - mark.length)}${mark} tail`)).toBe(`${fill(240 - mark.length)}${mark}`);
    // The closing bracket and an accent after it are one character, so the whole mark goes.
    // Mutant: checking marks alone leaves "[num" behind.
    expect(cutPreview(`${fill(240 - mark.length)}${mark}\u0301 tail`)).toBe(fill(240 - mark.length));
  });

  it("other brackets are ordinary text", () => {
    expect(cutPreview(`${fill(237)}[abc] tail`)).toBe(`${fill(237)}[ab`);
  });

  it("is empty when the first character alone is too long", () => {
    expect(cutPreview(`a${"\u0301".repeat(300)}`)).toBe("");
  });
});
