# ADR-0076 — Optional incoming message previews on Play (evaluation before any change to ADR-0021 decision 1)

- **Status** — Proposed, 17 December 2026. Decision belongs to Karim, through Codex, after the evaluation below.
- **Relates to** [ADR-0021](0021-play-policy-review-child-agent.md) decision 1 (no notification listener in `play`). If accepted, this ADR supersedes decision 1 **for this one feature only**; every other part of ADR-0021 stays in force. ADR-0021 is not edited.
- **Also reads** [ADR-0016](0016-play-vs-full-flavors-and-notification-capture.md) (shared logic, flavor binding), [ADR-0053](0053-flagged-message-context-window.md) (redacted context and drop triggers), [ADR-0065](0065-android-search-in-both-editions.md) (a feature in both editions behind a Play disclosure and Karim's approval of the live form).

## Shipping default while this is evaluated

Nothing changes in any build. `play` declares no notification listener, and its manifest and permission set stay as they are (`PlayManifestPolicy.kt`, `PlayMergedManifestTest.kt`). `full` keeps its current behaviour. ADR-0021 decision 1 stands until Karim approves the result of the evaluation below.

## Context

On 17 December Karim made OSRA Kids on Google Play the primary installation. Full stays an optional advanced installation on the same family subscription ([#617](https://github.com/handfulofluck-lab/osra/issues/617#issuecomment-7803699291)). He asked for an evaluation of optional checks on incoming social notifications for Play. Those checks need explicit disclosure, consent, minimum data and Google review. They must reuse the existing code, with no parallel capture pipeline.

Today ADR-0021 decision 1 keeps the listener in `full` only, so a Play family gets no signal from incoming social messages at all.

## Decision (proposed)

If, and only if, the evaluation passes and Karim approves it, the notification listener may reach `play` in exactly this shape.

**Scope.**
1. **Incoming message previews only**, from an explicit allow list of supported social apps already in `MonitoredApps`. Each entry is named on the disclosure and in the listing. Other notifications are not read. This covers banking codes, email, the system, a co-parent's apps, and any app not on the list.
2. **Out of scope:** native SMS, the phone call log and WhatsApp call events. ADR-0021 decision 2 is unchanged: SMS and call data stay in `full` only, and call events get their own review. Sent messages and screen capture keep their current rules.
3. **One pipeline.** Previews use the existing `NotificationCaptureService` → `NotificationCapturePolicy` → `SocialScanQueue` → `POST /v1/social/scan` path, through the shared-logic / flavor-binding pattern of ADR-0016. There is no second collector, model or queue.

**Controls.**
4. **Off by default.** Turning it on takes two separate switches:
   - a family-level Parent switch, "Check incoming message previews";
   - a per-app switch for each supported app.
   Both are needed. Existing children are unchanged; a missing key means off.
5. **Consent and disclosure.** Active parental consent is required (the same check as social monitoring). A prominent disclosure shows on the child's phone before Android's notification-access screen. It needs its own affirmative tap and says what is read, why, and what leaves the phone. When consent is withdrawn, either switch is turned off, or the notification access is revoked in Android settings, processing stops at once. Buffered lines are then dropped, as in ADR-0053's drop triggers.
6. **Persistent visibility.** The agent's persistent notification (ADR-0021 decision 4) states that message previews are being checked whenever the feature is on.
7. **Minimum data.**
   - Text is redacted on the phone before any local storage or upload, with emails, phone numbers and digit runs in any script replaced by fixed tokens (`TextRedaction`), at the queue's admission point, so the stored row, the upload and every retry carry the same redacted text.
   - Benign lines are never stored (ADR-0006, ADR-0053).
   - The parent sees the alert, not a feed of previews.
   - A private security review of this admission point must be closed before any Play build carries the feature.

## Known loss of coverage

This is stated in the disclosure and the Parent help. A preview carries only what the sending app puts in the notification. Coverage is lost or partial when:
- the child turns off previews in the app;
- the chat is muted or archived, or the app's notifications are disabled;
- Android or the app shows only a summary such as "3 new messages";
- the message is media, a sticker, a voice note or a deleted message;
- Android withholds sensitive notification content from listeners (for example one-time codes);
- the phone is in a mode that suppresses notifications.

Sent messages are not seen through previews. This is a partial safety signal, not complete chat coverage, and the Parent app must not imply otherwise.

## Evaluation before any decision

This is synthetic only, with no handset work and no live submission in this step.
- **Cases:** paired English and Arabic synthetic previews, labelled in advance. They cover:
  - numbers, including Eastern Arabic digits;
  - email addresses;
  - dates;
  - requests for a code or contact ("send me the code", "what's your number");
  - ordinary conversation as the benign control.
- **Measures:** against the labels, record missed risks (by category and language) and false alarms. Record redaction correctness: no original number or email in the stored row or the request body. Report the known redaction limits separately from the context cases (today a date is tokenised as a phone number, and a numbers-only message keeps no meaning).
- **On authorized signed builds, when scheduled:** latency from the notification being posted to the scan result, and battery impact over a fixed synthetic session compared with the feature off.
- **Stop rows:** consent off, the family switch off, the per-app switch off and Android access revoked must each stop processing, with no new row and no request.

## What approval needs

The evaluation result goes to Karim through Codex. The listener can reach `play` only after all of these:
- Karim approves the result, and this ADR moves to accepted;
- the Play data-safety form and the listing disclose the feature, and Karim approves the live form, as for ADR-0065;
- Google's review passes;
- the merged-manifest tests are updated in the same PR that declares the listener in `play`.

If Google refuses, ADR-0021's "Fallback if Google refuses" applies, and the feature stays in `full`.

## Alternatives considered

- **Edit ADR-0021 in place.** Rejected: ADR-0021 is accepted, and AGENTS.md §8 says an accepted ADR is superseded, never edited.
- **Ship the listener in `play` with all notifications in scope.** Rejected: it would read banking codes, email and other people's apps, far beyond the stated purpose, and it is the shape Google's policy is most likely to refuse.
- **A separate Play-only preview collector.** Rejected: a second pipeline doubles the code to verify and can drift from the redaction and drop rules of the existing one.
- **Include SMS and call events.** Rejected: they fall under a different Play permission policy and stay in `full` (ADR-0021 decision 2).
- **Do nothing.** Still the default until the evaluation is done. The cost is that Play families, now the primary installation, get no incoming-message signal.

## Consequences

- If accepted, Play families can opt in to a partial signal from incoming messages without installing Full.
- Coverage is partial by design (see above), and the product must say so plainly.
- The Play listing, data-safety form and Google review gain a notification-access declaration, which may delay a Play release or be refused.
- Redaction removes detail the model could use: numbers, emails and dates become tokens, so some risks (for example a shared code) are recognised only by the surrounding words.
- One more consent and switch state to test in both editions, including every stop row.
