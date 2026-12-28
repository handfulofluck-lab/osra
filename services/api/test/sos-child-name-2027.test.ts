import { describe, expect, it, vi } from "vitest";
vi.mock("../src/db.js", () => ({ prisma: {} }));
const { sosChildName } = await import("../src/lib/sosChildName.js");

/** #2027: the names are the Arabic Bureau's and the lead's lists. */
describe("the child's name in an SOS message", () => {
  // Mutant: keep only the first word, or send the whole field.
  it.each([
    ["عبد الرحمن أحمد", "عبد الرحمن"],
    ["عبد الله", "عبد الله"],
    ["ابو بكر", "ابو بكر"],
    ["عَبْد الرحمن أحمد", "عَبْد الرحمن"],
    ["عبد رب النبي أحمد", "عبد رب النبي"],
    ["أبو عبد الله أحمد", "أبو عبد الله"],
    ["نور الدين", "نور الدين"],
    ["جار الله محمد", "جار الله"],
    ["عبد اللہ خان", "عبد اللہ"],
    ["نور الدین خان", "نور الدین"],
    ["عبده علي", "عبده"],
    ["Abdul Rahman Ali", "Abdul Rahman"],
    ["Abd. Rahman", "Abd. Rahman"],
    ["Abd al Rahman Ali", "Abd al Rahman"],
    ["Abdulrahman", "Abdulrahman"],
    ["Ghulam Hussain", "Ghulam Hussain"],
    ["Sara Al Ahmed", "Sara"],
    ["Sara Ahmed", "Sara"],
    ["Lina", "Lina"],
    ["  ABU   Bakr  Hassan", "ABU Bakr"],
    ["Abdul", "Abdul"],
    ["   ", null],
    [undefined, null],
  ])("%j is %j", (full, short) => {
    expect(sosChildName(full)).toBe(short);
  });

  // Mutant: add the next word for every family, or only for one of the two children.
  it.each([
    ["Muhammad Haziq", ["Muhammad Aiman"], "Muhammad Haziq"],
    ["Muhammad Aiman", ["Muhammad Haziq"], "Muhammad Aiman"],
    ["محمد علي", ["مُحمد حسن"], "محمد علي"],
    ["Muhammad Abdul Rahman Ali", ["muhammad Omar"], "Muhammad Abdul Rahman"],
    ["Muhammad Al Ahmed", ["Muhammad Omar"], "Muhammad Al Ahmed"],
    ["Muhammad", ["Muhammad Haziq"], "Muhammad"],
    ["Muhammad Haziq", ["Muhammad"], "Muhammad Haziq"],
    ["Sara Ahmed", ["Sara Ahmed"], "Sara Ahmed"],
    ["Sara Ahmed", ["Omar Ahmed", "  "], "Sara"],
    ["Sara Ahmed", [], "Sara"],
  ])("%j next to %j is %j", (full, others, short) => {
    expect(sosChildName(full, others)).toBe(short);
  });
});
