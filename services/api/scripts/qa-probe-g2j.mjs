/**
 * G2j: after the pairing race exactly one device is listed, and it is the one that got the token.
 *
 * The server writes `pairedAt` after it has answered the phone's first report (`middleware/pairedAt.ts`, onResponse), so
 * the first list can still be empty. Only a good, empty answer is asked again, and no search read starts later than
 * `waitMs` after the first, also when a timer wakes late. The first answer that lists anything decides: a failed
 * request, a second device or another device ends the row at once, and a later good answer can't take that back.
 * A right answer is read once more, to see that "one device" stays one device. That confirmation is not part of the
 * search, so it may start after the deadline.
 *
 * `listed` returns `{ status, devices }`. Returns `{ ok, first, last }`, the lists for the diagnostic line.
 */
export async function onlyTheWinnerIsListed(listed, winnerId, options = {}) {
  const { waitMs = 5_000, everyMs = 200, now = Date.now, sleep = (ms) => new Promise((r) => setTimeout(r, ms)) } = options;
  const isWinner = (list) => list.status === 200 && list.devices.length === 1 && !!winnerId && list.devices[0].id === winnerId;
  const deadline = now() + waitMs;
  const first = await listed();
  let last = first;
  while (last.status === 200 && last.devices.length === 0 && now() + everyMs <= deadline) {
    await sleep(everyMs);
    if (now() > deadline) break;
    last = await listed();
  }
  if (!isWinner(last)) return { ok: false, first, last };
  await sleep(everyMs);
  last = await listed();
  return { ok: isWinner(last), first, last };
}
