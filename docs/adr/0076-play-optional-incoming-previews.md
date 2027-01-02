# ADR-0076 — Optional incoming message previews on Play (evaluation before any change to ADR-0021 decision 1)

- **Status** — Proposed, 17 December 2026. Decision belongs to Karim, through Codex, after the evaluation below. Item 4 (the two switches) is replaced by [ADR-0090](0090-message-previews-without-their-own-switch.md), 25 December 2026.
- **Relates to** [ADR-0021](0021-play-policy-review-child-agent.md) decision 1 (no notification listener in `play`). If accepted, this ADR supersedes decision 1 **for this one feature only**; every other part of ADR-0021 stays in force. ADR-0021 is not edited.
- **Also reads** [ADR-0016](0016-play-vs-full-flavors-and-notification-capture.md) (shared logic, flavor binding), [ADR-0053](0053-flagged-message-context-window.md) (redacted context and drop triggers), [ADR-0065](0065-android-search-in-both-editions.md) (a feature in both editions behind a Play disclosure and Karim's approval of the live form).

## Shipping default while this is evaluated

Nothing changes in any build. `play` declares no notification listener, and its manifest and permission set stay as they are (`PlayManifestPolicy.kt`, `PlayMergedManifestTest.kt`). `full` keeps its current behaviour. ADR-0021 decision 1 stands until Karim approves the result of the evaluation below.

## Context

On 17 December Karim made OSRA Kids on Google Play the primary installation. Full stays an optional advanced installation on the same family subscription ([#617](https://github.com/handfulofluck-lab/osra/issues/617#issuecomment-7803699291)). Karim asked for an evaluation of optional checks on incoming social notifications for Play. Those checks need explicit disclosure, consent, minimum data and Google review. They must reuse the existing code, with no parallel capture pipeline.

Today ADR-0021 decision 1 keeps the listener in `full` only, so a Play family gets no signal from incoming social messages at all.

## Decision (proposed)

If, and only if, the evaluation passes and Karim approves it, the notification listener may reach `play` in exactly this shape.

**Scope.**
1. **Incoming message previews only, from an allow list.** Android may deliver notifications from apps outside the family's selection. What it makes available also varies: work-profile restrictions apply, and Android 15 hides one-time-code content from most listeners. OSRA applies its own filters to the notifications Android makes available. It processes only incoming message previews from the supported social apps in `MonitoredApps` that the parent has switched on (item 4). Each app is named on the disclosure on the phone. The listing gives examples and says that the notice names them all, and WhatsApp and WhatsApp Business share one key and one switch. Every other notification is dropped on arrival, before any redaction, storage, buffering or upload. **Excluded**, among others:
   - banking, payment and one-time-code notifications, including a verification-code notification posted by an allow-listed app itself;
   - email apps;
   - system and operating-system notifications;
   - apps not on the allow list, and allow-listed apps the parent has not switched on;
   - notifications from another user, a work profile, or a co-parent's apps on a shared device. Where the child's profile or account cannot be told apart from another person's on the same phone, previews stay off unless a test shows the other person's notifications are excluded.

   Detecting a request for a code inside a chat message ("send me the code") is a risk the model looks for in the message text. Processing an actual verification-code notification is not done at all.
2. **Out of scope:** native SMS, the phone call log and WhatsApp call events. ADR-0021 decision 2 is unchanged: SMS and call data stay in `full` only, and call events get their own review. Sent messages and screen capture keep their current rules.
3. **One pipeline.** Previews use the existing `NotificationCaptureService` → `NotificationCapturePolicy` → `SocialScanQueue` → `POST /v1/social/scan` path, through the shared-logic / flavor-binding pattern of ADR-0016. There is no second collector, model or queue.

**Controls.**
4. **Off by default, with switches of its own.** Turning it on takes two separate switches:
   - a family-level Parent switch, "Check incoming message previews";
   - a per-app preview switch for each supported app.
   Both are needed. The preview switches are new keys, distinct from the existing `socialMonitoring[appKey]` switches. Those control screen capture and default to on when absent. A missing, unsynced or unknown preview key means off, so existing children stay off. Turning previews off never turns off screen monitoring. A save from an older Parent build that does not know the preview keys keeps their stored values. The phone checks both switches inside the queue's lock at admission, and the server rejects a preview upload when either switch is off for that child and app.
5. **Consent and disclosure.** Active parental consent is required (the same check as social monitoring). A prominent disclosure shows on the child's phone before Android's notification-access screen. It needs its own affirmative tap and says what is read, why, and what leaves the phone. When consent is withdrawn, either switch is turned off, or the notification access is revoked in Android settings, processing stops at once and the phone is cleared as in item 8 (which extends ADR-0053's drop triggers).
6. **Persistent visibility.** The agent's persistent notification (ADR-0021 decision 4) states that message previews are being checked whenever the feature is on.
7. **Minimum data on the phone, before classification.**
   - Preview text passes through `TextRedaction` at the queue's admission point, before it is stored on the phone or uploaded, so the stored row, the upload and every retry carry the same text. Redaction covers only the formats listed under "Evaluation"; anything else may pass through unmasked, and the evaluation reports it.
   - A queued preview is temporary. It stays in the existing on-device queue only until the server answers for it, and is deleted on that answer. Otherwise it is purged at the queue's existing limits (48 hours or 8 attempts, `ScanQueuePolicy`).
   - No surrounding messages (changed 25 December 2026). The phone neither collects nor sends the messages before and after a flagged preview, and the server refuses them on every deployment. ADR-0053 applies to the other sources only.
8. **Clearing when it stops.** Withdrawn consent, either switch turned off, Android notification access revoked, or the phone unpaired or paired to another child each clear the phone's preview state at once:
   - every unanswered **preview** row (notification source) is deleted, including rows queued before the stop, and its retries are cancelled. Turning off one app's switch clears that app's preview rows only;
   - the listener's in-memory burst state (`BurstTracker`) is dropped;
   - no new preview request leaves the phone, and rows from before a stop are never sent after consent is granted again.
   A request already in flight when the stop happens is not retried; its row is deleted whatever the answer. The server decides that request by its own consent and switch checks (item 4). Screen-capture rows follow their existing rules; this ADR does not change them.
   After a re-pair, the new family starts with previews off and needs its own disclosure tap, even if Android's notification-access grant survived the re-pair.
9. **On the server.** Benign previews are not retained (ADR-0006, ADR-0053); only flagged results are kept, as for the other social sources. The parent sees the alert, not a feed of previews.
10. **Security review.** A private security review of the admission point must be closed before any Play build carries the feature.

## Known loss of coverage

This is stated in the disclosure and the Parent help. A preview carries only what the sending app puts in the notification. Coverage is lost or partial when:
- the child turns off previews in the app;
- the chat is muted or archived, or the app's notifications are disabled;
- Android or the app shows only a summary such as "3 new messages";
- the message is media, a sticker, a voice note or a deleted message;
- Android withholds sensitive notification content from listeners (for example one-time codes);
- the phone is in a mode that suppresses notifications.

- the notification's lock-screen or private version hides the text. Today's listener code reads the notification extras and does not check the notification's visibility or public version, so hidden-preview handling is unverified and must count as no content.

Sent messages are not seen through previews. This is a partial safety signal, not complete chat coverage, and the Parent app must not imply otherwise.

## Evaluation before any decision

This is synthetic only: no handset work, no live submission, and no change to the current Play artifact.

**Formats that must be masked** (what `TextRedaction` targets):
- email addresses of the form `local@domain.tld` with ASCII letters, digits and `._%+-`;
- phone-like runs: an optional `+`, then at least 8 characters of digits, spaces, dots, dashes and brackets, starting and ending with a digit;
- any run of 4 or more digits;
- each of the above in Western and Eastern Arabic digits (Eastern Arabic digits are masked only once the redaction fix under private security review lands; before that the evaluation records them as unmasked).

**Formats to report as unsupported** (not promised to be masked): numbers of 1 to 3 digits; numbers written in words; spaced or split short codes under 8 characters; emails written as "name at domain dot com" or with non-ASCII characters; usernames, handles and links; postal addresses. Report **date over-masking** on its own line (today a date such as `2026-12-17` becomes `[phone]`), and numbers-only messages, which keep no meaning after masking.

**Cases.** Paired English and Arabic synthetic previews, labelled in advance:
- numbers, including Eastern Arabic digits;
- email addresses;
- dates;
- requests for a code or contact ("send me the code", "what's your number");
- ordinary conversation as the benign control.

**Measures.**
- **Model outcomes, paired:** for each input, record the model's result on the original text (baseline) and on the redacted text (formatted). Report missed risks (by category and language) and false alarms for both, and the cases where the two differ. Report inconclusive cases (the model's result is uncertain, or the label is disputed) separately, not as passes.
- **Full-body check:** the stored row's text, every retry and the request body contain none of the original masked values.
- **Metadata check, kept separate:** what the other upload fields carry, including `contact` (which can hold a name or a number), `app`, `direction` and any context lines, and whether a protected value appears in them.
- **On authorized signed builds, when scheduled:** latency from the notification being posted to the scan result, and battery impact over a fixed synthetic session compared with the feature off.
- **Stop cases:** consent off, the family switch off, the per-app switch off and Android access revoked must each stop processing, with no new row and no request. Also: a preview queued before the stop is deleted and never sent; a switch turned off while a request is in flight leaves no retry and no row.
- **Exclusion cases:** a synthetic verification-code notification from an allow-listed app, and synthetic notifications from an excluded category, produce no processing at all. These are separate from the chat-text cases that ask for a code.

**Proposed tests for the implementation PR** (design cases, not evidence; no handset result exists yet). [Antigravity's case list](https://github.com/handfulofluck-lab/osra/issues/1793#issuecomment-7804533139) is the starting set:
- **Opt-out:** missing or unsynced keys fail closed; either switch off stops that scope; an older Parent save keeps the preview keys; excluded categories and WhatsApp call events produce nothing; the disclosure comes before Android's access screen, and the persistent notification is accurate.
- **Queued work at a stop:** rows queued before revocation are deleted, not paused; they never replay after a new grant; a stop during a multi-request flush sends no further request and schedules no retry; a notification that arrives while a switch flips is not admitted.
- **Account switches:** a re-pair to another child or family drains the old preview queue and markers; the old family's consent pause and cached switches do not govern the new one; the surviving Android grant does not start capture; the Parent app never carries one child's preview switches to another, including after a sign-out and sign-in to another guardian or family.
- **Coverage limits:** hidden or private previews count as no content; WhatsApp Business follows the WhatsApp switch.

Today's evidence for notification capture is JVM tests only. The roadmap still lists the listener's real-phone acceptance as unmeasured.

## What approval needs

Each step below needs its own approval; one does not imply the next.
- **Prepare a review artifact.** Karim approves the evaluation result, and this ADR moves to accepted. Only then may a build carrying the listener in `play` be prepared for internal review or for Google's review. The merged-manifest tests are updated in the same PR that declares the listener.
- **Distribute it.** Distribution beyond internal review needs, in addition: the Play data-safety form and the listing disclose the feature, Karim approves the live form (as for ADR-0065), Google's review passes, and Karim gives an explicit yes to release. The disclosure work includes the data-safety app count, the listing's current statement that OSRA does not read notifications, a prominent-disclosure screen in Child onboarding, and the Child and Parent strings in all seven languages.

Until then the current Play artifact is unchanged. If Google refuses, ADR-0021's "Fallback if Google refuses" applies, and the feature stays in `full`.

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
- Redaction removes detail the model could use: numbers, emails and dates outside a month back to two years ahead become tokens, so some risks (for example a shared code) are recognised only by the surrounding words. Redaction is also incomplete: the unsupported formats above can still reach the server.
- Deleting queued previews on every stop can lose a risky preview that was waiting for a network connection; that is the accepted cost of honouring the stop at once.
- One more consent and switch state to test in both editions, including every stop row.
