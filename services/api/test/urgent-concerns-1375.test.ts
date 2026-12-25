import { describe, expect, it } from "vitest";
import { keepMostSerious } from "../src/lib/concernTypes.js";

// The parent app names the same four in `alert_safety_notes_1375_test.dart` and shows the emergency line when an
// alert carries one of them. Change both together.
const URGENT = ["self_harm", "grooming", "grooming_risk", "violence"];

describe("#1375 urgent concerns in a shortened list", () => {
  const full = ["cyberbullying", "drugs", "profanity", "sexual_content", "hate_speech"];

  // Mutant: `slice(0, max)` on the list as it came, and every row fails.
  it.each(URGENT)("keeps %s when it comes after a full list", (urgent) => {
    expect(keepMostSerious([...full, urgent], 5)).toContain(urgent);
    expect(keepMostSerious([...full, urgent], 3)).toContain(urgent);
  });

  // Mutant: rank violence below cyberbullying, and the row with violence at three fails.
  it.each(URGENT)("a list with %s stays urgent, whatever serious topics come before it", (urgent) => {
    const before = ["sexual_content", "explicit_content", "cyberbullying", "hate_speech"];
    for (const max of [3, 5]) {
      expect(keepMostSerious([...before, "drugs", urgent], max).some((type) => URGENT.includes(type))).toBe(true);
    }
  });
});
