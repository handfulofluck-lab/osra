import { describe, expect, it } from "vitest";
import { capConcerns, URGENT_CONCERNS } from "../src/lib/urgentConcerns.js";

describe("#1375 urgent concerns in a shortened list", () => {
  const full = ["cyberbullying", "drugs", "profanity", "sexual_content", "hate_speech"];

  // The parent app names the same four in `alert_safety_notes_1375_test.dart`. Change both together.
  it("names the four concerns that can mean immediate danger", () => {
    expect([...URGENT_CONCERNS].sort()).toEqual(["grooming", "grooming_risk", "self_harm", "violence"]);
  });

  // Mutant: cut the list before sorting and every row fails.
  it.each([...URGENT_CONCERNS])("keeps %s when it comes after a full list", (urgent) => {
    expect(capConcerns([...full, urgent], 5)).toEqual([urgent, ...full.slice(0, 4)]);
  });

  it("keeps two urgent concerns, in the order they came", () => {
    expect(capConcerns([...full, "violence", "self_harm"], 5)).toEqual(["violence", "self_harm", ...full.slice(0, 3)]);
  });

  it("leaves a list without an urgent concern as it was, without repeats", () => {
    expect(capConcerns([...full, "gambling", "drugs"], 5)).toEqual(full);
    expect(capConcerns(["drugs", "drugs", "profanity"], 5)).toEqual(["drugs", "profanity"]);
  });
});
