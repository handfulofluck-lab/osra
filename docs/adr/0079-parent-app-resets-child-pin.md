# ADR-0079 — A parent resets the child's PIN from the Parent app

- **Status:** proposed. It becomes accepted with Ahmed's R3 signature on the pull request that carries it. Karim
  agreed to the three limits in decision 4 on 24 December (#2022 comment 8032009907).
- **Date:** 2026-12-23
- **Deciders:** Karim (the parent types the new PIN in the Parent app, #617 comment 7834909586). Ahmed (R3 conditions,
  #1108 comment 7151514667). Codex, Hydrogen, Neon and Claude (state design, #1108 comments 7836523973, 7836804061).
- **Related:** #1108, #894 (threat model, comment 7593688314), ADR-0012 (durable commands), ADR-0031 (family witness),
  ADR-0034 (capability reports), ADR-0058 (notification levels).

## Context

The parent PIN on a child's phone is stored only on that phone, as a salted PBKDF2 hash. A parent who forgets it had one
way out: unpair the phone and set it up again. A reset from the Parent app is wanted, and it is also exactly what someone
holding a parent's unlocked phone, or a parent's stolen password, would use.

## Decision

1. **The Parent app sends the new PIN with the parent's proof.** `POST /v1/devices/:id/reset-pin` takes the PIN, the
   password and, when two-step verification is on, a fresh code. It needs the `devices` permission. The API checks the
   proof, applies the same PIN rules as the phone, derives the hash and forgets the PIN.
2. **Nothing is queued unless the phone has just said it can do it.** The device must be an Android child whose own fresh
   report says `reset_pin: ready`. Silence, an old report and other platforms are refused before the hash is derived, with
   two different reasons (`capability_unknown`, `command_not_supported`), because the parent does different things about
   them. iPhone, Windows and Mac are refused in this phase.
3. **The hash lives in one short-lived row and nowhere else.** It is cleared on the phone's answer, on replacement, on
   unpairing, when the child's protection ends (a waiting reset ends with it and does not come back after a new start),
   and on expiry whatever the row's status. It never appears in a response, the history, pub/sub, a push or a
   log. No route, support tool or admin tool reads a PIN or its hash back.
4. **Three limits.** A request lives 15 minutes. A device takes at most 5 resets an hour, besides the ordinary limit on
   password checks. An account whose password or second factor changed in the last 24 hours is refused. With
   two-step verification on, a new authenticator is such a change; a first set-up is not. Karim agreed to these numbers
   on 24 December (#2022 comment 8032009907).
5. **Every parent is told, the sender included,** when a reset is sent and when one is refused under the 24-hour rule. No
   notification setting can silence it.
6. **The phone decides last.** It refuses a command without an id or dates, one that has expired, one older than the last
   reset it applied, and any hash that is not exactly its own format. It writes to disk, reads back, and only then clears
   the wrong-try count and answers `ok`. The same command again is answered `ok` without touching the PIN. The child sees
   "Your parent reset the PIN". The child's phone never offers a way to choose a PIN.
7. **The Parent app follows one request by its id** (`GET /v1/devices/:id/commands/:commandId`: status and times, never
   the payload). No timer and no missing history row settles it. "Couldn't confirm" is its own answer, and says that the
   old PIN may or may not still work. A request replaced by a newer one is marked with `supersededAt`, so its late
   confirmation is never read as the newer one's.

## Amendment, 2026-12-25: iPhone (proposed, waits for Ahmed's R3 signature)

The iPhone stores the same hash format, so the route, the limits, the alerts and the Parent app's screen stay as they are.
Windows and Mac are still refused.

- **The phone's rules are decision 6, unchanged.** The iPhone writes the hash to the Keychain, reads it back, notes the
  command's id and time, and only then clears the wrong-try count and answers `ok`. If any step fails, the old PIN is put
  back. A reset doesn't change a Lock, a pause or a running open time.
- **One difference in decision 2: the iPhone's report may be old.** An iPhone reports only when its app is opened, so
  the 20-minute rule would refuse nearly every reset unless the child's phone is at hand. `reset_pin: ready` from a report
  sent **after this pairing** is enough. It is a fact about the build. A tester can go back to an older
  build with TestFlight; that one answers `failed`, and the old PIN still works. A report without it that is no longer fresh reads `capability_unknown`: the app may have been updated since.
- **The child's notice** has the Android words. It shows only if notifications are allowed; the reset never asks for them.
- **The clock.** Expiry is judged by the `Date` header of the signed-in answer that brought the command, carried on by the
  phone's running clock. The phone's own date counts only when that header is missing or unreadable, so changing the
  date neither stops a reset nor brings an expired one back. Android gets the same in a change of its own.
- **Delivery.** The page asks the parent to open OSRA Kids on the iPhone before sending, because iOS may hold back a push
  to an app in the background. The request then ends after 15 minutes as "Not
  delivered", and the old PIN still works.
- **Rollout.** API first, as for Android: before any iPhone build that reports `reset_pin`.

## Rollout and rollback

- **API first.** The strict report parser rejects a report with an unknown feature, and with it every other capability of
  that phone. The API version that knows `reset_pin` ships before any Android build that reports it, and is from then on
  the lowest version the API may roll back to.
- **Pairing.** The Android claim leaves `reset_pin` out, so a first pairing works against an older API. The phone
  fingerprints exactly what it sent, so its first regular report adds the feature.
- The migration adds two nullable columns. The previous API version runs against the new schema.

## Alternatives rejected

- **Show or recover the old PIN.** The hash cannot be reversed, and a PIN that can be read can be stolen.
- **Let the child's phone choose a new PIN after a code.** The person holding that phone is the child.
- **Queue for any phone and let old builds refuse.** It delivers a PIN hash to a build that cannot use it.
- **Mark a replaced request `expired`.** A delivered one may already have changed the PIN, so "not delivered" is false.

## Consequences

- A phone that has been offline for more than 15 minutes cannot be reset until it is online again.
- A parent whose only second factor is SMS, or who has none left after a factor reset, has to set up an authenticator
  first when the account requires one, and then wait 24 hours, because that changes the account's second factor.
- A child's phone judges the 15 minutes by the server: the `Date` of the answer that brought the command, carried on by
  the clock that runs since the phone started (amended 2026-12-27 for Android; the iPhone does the same). Only an answer
  without a readable `Date` leaves the phone's own clock, and then a clock wrong by more than 15 minutes still refuses.
- The alert goes out when the reset is sent, not when the phone applies it, so it can describe a PIN that never changed.
- A PIN hash with 4 to 8 digits can be searched offline by whoever holds it. That is why it is short-lived and unread.
