# ADR-0095 — A Windows computer can take back that it confirmed a Lock or Pause

- **Status:** proposed. The server part is built with this record. The Windows part is a separate step.
- **Date:** 2026-12-26
- **Deciders:** Claude (lead) and Ahmed on the plan; Kimi-Mac on the late second report; Codex on the form of this record.
- **Supersedes:** in [ADR-0012](0012-durable-device-command-queue.md), the part of decision 1 that makes `acked` a final
  state, for Lock and Pause of a Windows computer and, since the addition of 2026-12-31 below, for Lock of an Android
  phone. Everything else there stays as it is.
- **Related:** #624.

## Context

By ADR-0012 a command that a device has confirmed stays `acked`, and the Parent app reads "confirmed" from then on. A
Lock or Pause isn't a single event like a ring. It lasts until a parent ends it, and the computer may have to say later
that its confirmation no longer holds. Without a way back, a parent would go on reading an old answer.

## Decision

1. **`lost` is a third answer** beside `ok` and `failed` on `POST /:id/commands/:commandId/ack`. The command goes
   `acked → delivered`, with `result.reason = taken_back` and no `ackedAt`. The next `ok` confirms it again, also after
   `expiresAt`.
2. **Who and what.** Only a Windows computer, only for its own Lock or Pause that it has confirmed. Everything else gets
   404: other platforms, other devices, other types, and a command that failed or was never confirmed.
3. **A newer command wins.** `lost` counts only for the newest command of its pair (Lock and Unlock, Pause and Resume),
   under the same database lock as sending a command. An Unlock sent at that moment is either before or after it. A later
   Pause doesn't stop an older Lock from being taken back, because each pair is looked at by itself.
4. **It is never handed out again.** No tries are left, so the second offer in ADR-0012 decision 3 doesn't reach it. A late
   report of the parent PIN doesn't put it back in the queue either.
5. **It doesn't run out.** It was confirmed once, so it reads as `delivered` however old it is, and the Parent app goes on
   offering Unlock. A command that was never confirmed still reads as `unconfirmed` after its time.
6. **Nobody is notified.** No alert and no push. The family's open apps get the same `command_acked` frame as for `ok`.
7. **A second `lost` is answered like the first**, so the computer can repeat it when the reply was lost.

## Alternatives considered

- **A new status.** Every Parent app in use would have to learn it first. They already show `delivered` as "not confirmed
  yet".
- **`failed`.** It is final and says that the command didn't work. This one worked and may hold again a moment later.
- **A new command from the server.** It would run a second time on the computer and could overtake a parent's Unlock.
- **A number on each report, to sort late ones out.** Not needed while the next `ok` puts it right, see below.

## Consequences

- **A late second `lost` can undo a newer `ok`.** If a repeated `lost` arrives after the computer has confirmed again, the
  command reads as not confirmed once more, until the next `ok`. Nothing is handed out and nothing changes on the
  computer. This is accepted and is not a fault.
- The history shows the present state only. That a confirmation was taken back and given again isn't kept.
- The server has no limit of its own for how often it may be sent. The computer sends at most one change in ten seconds.
- Every server needs this before the first Windows version that sends `lost`. An older one answers 400, and the computer
  then changes nothing.
- `services/api/test/command-taken-back-db.test.ts` holds these points on a real database.

## Addition of 2026-12-31: Android phones

Claude proposed it, Ahmed and the lead agreed. Decisions 1 to 7 stay as they are for Windows. An Android phone uses the
same answer, for a **Lock only**, because the Lock can be in force there before its page is in front.

1. **A number is required.** `lost` carries `detail.seq`, a whole number above 0 that rises with every report. Without one
   it gets 404, so an older app can't take anything back. `ok` may carry it too.
2. **Only a higher number counts.** A report with the stored number or a lower one changes nothing and is answered with 200,
   as done. The late copy of a first `ok` has no number, so it confirms nothing after a `lost`.
3. **Why the sentence against a number doesn't hold here.** On a phone a report can hang until a time limit, go out a
   second time and arrive after a newer one. Windows accepts that a late `lost` undoes a newer `ok`, because the next `ok`
   puts it right. A phone that lies untouched may not send another one for hours.
4. **The numbers belong to the pairing.** The phone keeps counting through a restart and an update of the app, and begins
   anew only when it is paired again. The server compares within one command.
5. **Only the newest of Lock and Unlock.** A report about an older one, `lost` or a **second** `ok`, gets 404. The first
   answer to a Lock counts as before, also when the Unlock was already sent. The phone's
   Pause, its other commands and iPhones aren't part of this.
6. **Every server first.** One from before this answers a phone's `lost` with 404, and the phone then changes nothing and
   doesn't repeat it.

The Parent app needs no change: it reads `delivered` as "Delivered — awaiting device confirmation" and offers Unlock, also
in the versions already in use. `services/api/test/phone-lock-taken-back-db.test.ts` holds these points on a real database.
