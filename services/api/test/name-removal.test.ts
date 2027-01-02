import { describe, expect, it } from "vitest";
import { removeNames } from "../src/lib/nameRemoval.js";

// Every name and every sentence here is made up.
describe("names we know leave a message before it is kept (#1305)", () => {
  it.each([
    ["English, any capitals, and after an apostrophe", "ask SARA, sara's phone is off", ["Sara Miller"], "ask [NAME], [NAME]'s phone is off"],
    ["a full name goes as one", "Sara  Miller said so", ["Sara Miller"], "[NAME] said so"],
    ["short parts go with the full name only", "Bo Al is here, al is not", ["Bo Al"], "[NAME] is here, al is not"],
    ["a name of two letters", "where is Bo", ["Bo"], "where is [NAME]"],
    ["a stretched name", "Saraaaaa come, Leeeee too", ["Sara", "Lee"], "[NAME] come, [NAME] too"],
    ["a name with numbers and emoji around it", "sara2010🌸 wrote", ["🌸 Sara 🌸"], "[NAME]2010🌸 wrote"],
    ["French, with and without accents", "Helene et Hélène, l'Hélène", ["Hélène"], "[NAME] et [NAME], l'[NAME]"],
    ["Turkish, dotted and dotless i", "İREM'e sor, irem gelmedi, ırmak da", ["İrem", "Irmak"], "[NAME]'e sor, [NAME] gelmedi, [NAME] da"],
    ["Arabic", "سارة لا تأتي", ["سارة"], "[NAME] لا تأتي"],
    ["Arabic spelling variants and vowel marks", "ساره، سَارَةُ، احمد", ["سارة", "أحمد"], "[NAME]، [NAME]، [NAME]"],
    ["Arabic prefixes", "قل لسارة وأحمد، ياسارة، وبالحسن", ["سارة", "أحمد", "الحسن"], "قل [NAME] [NAME]، [NAME]، [NAME]"],
    ["Arabic, the article left out or contracted", "حسن هنا، للحسن", ["الحسن"], "[NAME] هنا، [NAME]"],
    ["Urdu letters", "عائشہ کہاں ہے، کاشف", ["عائشہ", "كاشف"], "[NAME] کہاں ہے، [NAME]"],
    ["Indonesian and Malay", "Dewi mana? dewi, Nurul pun", ["Dewi Lestari", "Nurul"], "[NAME] mana? [NAME], [NAME] pun"],
    ["sender and group in one title", "Omar left Class Seven", ["Class Seven: Omar"], "[NAME] left [NAME] [NAME]"],
    ["hidden signs inside a name", "Sa\u200dra here", ["Sara"], "[NAME] here"],
  ])("%s", (_what, text, names, expected) => {
    expect(removeNames(text, names)).toBe(expected);
  });

  it("leaves every other word alone", () => {
    const text = "Sarah and Sarajevo are no match, ولد سارق, 12:30 [PHONE]";
    expect(removeNames(text, ["Sara", "سار", "", null, undefined, "🌸", "+971"])).toBe(text);
  });
});
