import { describe, expect, it } from "vitest";
import { readEngineVerdict } from "../src/lib/aiEngine.js";
import { keepMostSerious } from "../src/lib/concernTypes.js";

describe("a topic limit drops the least serious topic", () => {
  // Mutant: `slice(0, max)`, which drops whatever came last.
  it("the sixth topic of an alert is self-harm, and stays", () => {
    const six = ["hate_speech", "cyberbullying", "violence", "sexual_content", "grooming", "self_harm"];
    expect(keepMostSerious(six, 5)).toEqual(["cyberbullying", "violence", "sexual_content", "grooming", "self_harm"]);
  });

  // Mutant: the same, on one message; or returning the topics by seriousness instead of as they came.
  it("the fourth topic of a message is self-harm, and stays, in the order they came", () => {
    const verdict = readEngineVerdict({
      flagged: true, severity: "warning",
      categories: { hate_speech: 0.9, violence: 0.8, cyberbullying: 0.7, self_harm: 0.6 },
    });
    expect(verdict?.concernTypes).toEqual(["violence", "cyberbullying", "self_harm"]);
  });

  // Mutant: rank an unknown topic first.
  it("an unknown topic goes before a known one, and nothing goes while there is room", () => {
    expect(keepMostSerious(["late_night", "hate_speech", "drugs", "violence"], 3)).toEqual(["late_night", "hate_speech", "violence"]);
    expect(keepMostSerious(["late_night", "late_night", "violence"], 3)).toEqual(["late_night", "violence"]);
  });
});
