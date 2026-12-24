import { describe, expect, it } from "vitest";
// @ts-expect-error plain script without types
import { onlyTheWinnerIsListed } from "../scripts/qa-probe-g2j.mjs";

type List = { status: number; devices: { id: string }[] };
const ok = (...ids: string[]): List => ({ status: 200, devices: ids.map((id) => ({ id })) });
const failed: List = { status: 500, devices: [] };

/** Gives the lists in order (the last one stays) on a clock that only `sleep` and `readMs` move. */
async function run(lists: List[], readMs = 0, winner: string | undefined = "winner", lateMs = (_time: number) => 0) {
  let time = 0;
  let reads = 0;
  const result = await onlyTheWinnerIsListed(
    async () => {
      time += readMs;
      return lists[Math.min(reads++, lists.length - 1)];
    },
    winner,
    { now: () => time, sleep: async (ms: number) => void (time += ms + lateMs(time)) },
  );
  return { ok: result.ok, reads, time };
}
const empty = (n: number) => Array.from({ length: n }, () => ok());

describe("G2j: only the winner of the pairing race is listed", () => {
  it.each([
    ["the winner at once, and again", [ok("winner")], 2],
    ["empty, then the winner", [ok(), ok("winner")], 3],
    ["the winner at the last read inside 5 s", [...empty(25), ok("winner")], 27],
  ])("passes: %s", async (_name, lists, reads) => {
    expect(await run(lists as List[])).toMatchObject({ ok: true, reads });
  });

  // Mutants: let a later answer replace the first one with a device in it, or read once more after the deadline.
  it.each([
    ["the winner and another, then the winner alone", [ok("winner", "other"), ok("winner")], 1],
    ["another device, then the winner", [ok("other"), ok("winner")], 1],
    ["empty, then two devices, then the winner", [ok(), ok("winner", "other"), ok("winner")], 2],
    ["empty for 5 s, the winner after it", [...empty(26), ok("winner")], 26],
    ["always empty", [ok()], 26],
    ["the winner, then a second device", [ok("winner"), ok("winner", "other")], 2],
    ["the winner, then another device", [ok("winner"), ok("other")], 2],
    ["the winner, then gone", [ok("winner"), ok()], 2],
    ["a failed first request", [failed, ok("winner")], 1],
    ["empty, then a failed request", [ok(), failed, ok("winner")], 2],
    ["the winner, then a failed request", [ok("winner"), failed], 2],
  ])("fails: %s", async (_name, lists, reads) => {
    expect(await run(lists as List[])).toMatchObject({ ok: false, reads });
  });

  it("fails when nobody won, even if a device without an id is listed", async () => {
    expect((await run([{ status: 200, devices: [{} as { id: string }] }], 0, undefined)).ok).toBe(false);
  });

  it("starts no new read after 5 s when each answer is slow", async () => {
    const { ok: passed, reads, time } = await run([ok()], 1_500);
    expect(passed).toBe(false);
    expect(reads).toBe(3);
    expect(time).toBeLessThanOrEqual(5_000 + 1_500);
  });

  // Mutant: look at the clock only before the sleep.
  it("starts no search read when the timer wakes after 5 s (last reads would be 4800, 5201, 5401)", async () => {
    const late = (time: number) => (time === 4_800 ? 201 : 0);
    expect(await run([...empty(25), ok("winner")], 0, "winner", late)).toEqual({ ok: false, reads: 25, time: 5_201 });
  });

  it("may confirm after 5 s a winner that was found in time", async () => {
    const late = (time: number) => (time === 5_000 ? 201 : 0);
    expect(await run([...empty(25), ok("winner")], 0, "winner", late)).toEqual({ ok: true, reads: 27, time: 5_401 });
  });
});
