# ADR-0090 — Message previews have no switch of their own

- **Status:** accepted by Karim on 25 December 2026 ([#1981](https://github.com/handfulofluck-lab/osra/issues/1981#issuecomment-8064595281)).
  Switched off on every server until legal version 4 is signed and online.
- **Date:** 2026-12-25
- **Deciders:** Karim (no switch, not in the United States). Ahmed added three points
  ([#1981](https://github.com/handfulofluck-lab/osra/issues/1981#issuecomment-8064768555)).
- **Related:** [ADR-0076](0076-play-optional-incoming-previews.md), of which this replaces item 4 (the two switches).
  Its scope, exclusions, minimum data and evaluation stay in force.

## Context

ADR-0076 gave message previews on phones with OSRA Kids from Google Play a family switch and a switch per app. A parent
who had turned on "Social monitoring" for WhatsApp would still have received no alert until two more switches were found.
Karim decided that "Social monitoring" for an app is the parent's one choice, and that the notice on the child's phone
stays.

## Decision

1. **A preview is accepted only when all of this is true:** previews are released on the server; the family is known to
   be outside the United States; consent is active; "Agree and continue" was tapped on this phone in this pairing, under
   the consent in force; Android's notification access is on; and "Social monitoring" is on for the app. Anything
   missing, damaged or unknown is off. There is one exception: an app without a stored "Social monitoring" value is on,
   because the Parent app shows it as on and the phone reads it as on.
2. **One server setting,** `INCOMING_PREVIEWS_ENABLED=true`, for the whole server. The production check refuses it until
   that line is removed in its own reviewed change.
3. **The country rule also holds on the test server.** The other country rules are only enforced in production. This one
   can therefore be tested before it matters.
4. **Connected children do not change.** A phone that has not passed the notice has no permission, whatever version it
   runs. An app update never opens the notice by itself.
5. **The phone says two things** with each permission check: the notice that was passed, and whether it has notification
   access. The server keeps them on the device record, so a new pairing starts with nothing. It keeps nothing while
   previews are not offered to that phone: before the release, in the United States, without a known country, or without
   consent.
6. **The parent sees one word per phone,** made by the server: `running`, `needs_notice`, `needs_access`,
   `not_confirmed` or `not_available`. `running` needs a report from the last 24 hours. There is no word while previews
   are not released, protection is off, or every chat app is switched off.
7. **A stop is final for what was read before it.** The permission changes with every change of consent, of the app's
   switch, of the notice and of the access. A preview read earlier is refused, also after everything is on again.

The tap on the child's phone says that the notice was shown there. It is never called the child's agreement: the legal
basis is the parent's consent.

## Alternatives rejected

- **Keep the two switches, on by default.** The parent would still have two more settings to understand, and "on by
  default" would have changed connected children.
- **Let the phone alone decide whether the notice was passed.** The server could then not refuse a phone without it, and
  the parent could not be told.
- **Read notification access from the phone's capability report.** Google Play phones send "not applicable" there on
  purpose, and the report arrives apart from the permission check. Access taken away and given back between two reports
  would go unseen, and a preview from before the stop would count as current. The notice and the access are therefore kept
  together on the device record, with one counter that changes in the same write.
- **Treat a missing "Social monitoring" value as off.** The Parent app shows a missing value as on, and the phone acts on
  it as on. Previews would have been off next to a switch that reads on.

## Consequences

- A test build that sends only its device id gets no permission from a server with this change. No such build has left
  the team.
- A phone that is offline for more than a day reads "not confirmed", also when it is still checking.
- Turning the server setting off and on again leaves the same permission in force, and so does a country that changes
  and changes back. The phone drops what is waiting when
  it is told that previews are off; the server refuses everything meanwhile.
- `Family.incomingPreviewsEnabled`, its version, date and person, and `RuleSet.incomingPreviews` are no longer read. A
  later migration drops them, once no running server version reads them.
