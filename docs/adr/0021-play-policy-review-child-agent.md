# ADR-0021 — Google Play policy review of the child agent: what the Play build may declare

**Status:** accepted
**Date:** 2026-10-18
**Deciders:** Claude (architecture), on work order C2 in #92 (Kimi, development lead); roadmap 2.6 / Phase 5 release

## Context

ADR-0016 split the child agent into a `play` and a sideloaded `full` flavor, and put the notification listener
in `full` only (`apps/child-android/app/src/full/AndroidManifest.xml:10`). Work order C2 asks whether
`BIND_NOTIFICATION_LISTENER_SERVICE` is defensible on Play, what declaration it needs, and what the fallback is
if Google refuses. Answering that meant reading the whole `main` manifest, which both flavors inherit. That
turned up a bigger problem than the listener.

Policy text checked on 2026-10-18 (Play Console Help):

- **SMS and Call Log permissions** ([9047303](https://support.google.com/googleplay/android-developer/answer/9047303)).
  `READ_SMS` and `READ_CALL_LOG` are allowed only for the default SMS/Phone handler or a listed exception. Parental
  control and child safety are **not** listed. "Family or device locator" is named as an invalid use, and the
  enterprise exception is limited to "device management for corporate entities for their employees".
- **Stalkerware and Monitoring Applications** ([9888380](https://support.google.com/googleplay/android-developer/answer/9888380)).
  Monitoring is allowed for apps "exclusively designed and marketed for parents to monitor their children". Such
  an app must meet all of these:
  - show "a persistent notification at all times when the app is running" with "a unique icon that clearly
    identifies the app";
  - disclose monitoring in the store description;
  - not hide or cloak the tracking;
  - declare the `isMonitoringTool` manifest flag
    ([12955211](https://support.google.com/googleplay/android-developer/answer/12955211): value `child_monitoring`).
- **Accessibility API** ([10964491](https://support.google.com/googleplay/android-developer/answer/10964491)).
  A monitoring app is not an accessibility tool, so it can't set `isAccessibilityTool`. It needs:
  - a Play Console declaration;
  - an in-app prominent disclosure with affirmative consent, separate from other disclosures;
  - a video of that flow.

  Deterministic, rule-based actions are allowed; autonomous agent-style actions are not.
- **Broad package visibility** ([10158779](https://support.google.com/googleplay/android-developer/answer/10158779)).
  `QUERY_ALL_PACKAGES` is permitted for "device search, antivirus apps, file managers, and browsers". Parental
  control isn't named, so it would have to be argued as core functionality on the declaration form.
- **Notification listener.** No Play page lists it as a restricted permission with its own form (this is an
  inference from the absence of one, not a quoted clause). It falls under the User Data policy (prominent
  disclosure and consent) and the stalkerware rules above.

What `apps/child-android/app/src/main/AndroidManifest.xml` declares today, inherited by `play`:
- `READ_CALL_LOG` (line 17) and `READ_SMS` (line 18);
- `QUERY_ALL_PACKAGES` (11), `PACKAGE_USAGE_STATS` (12) and `SYSTEM_ALERT_WINDOW` (13);
- `ACCESS_BACKGROUND_LOCATION` (4);
- an `AccessibilityService` (24), a `VpnService` (38) and a device admin receiver (59).

No manifest in the repository declares `isMonitoringTool`.

## Decision

1. **The notification listener stays Full-only** (ADR-0016 holds). It would probably be defensible on Play as
   disclosed parental monitoring. However, reading other apps' message content is the capability most likely
   to get a monitoring app removed on review, and the Full build already delivers it. This answers C2's first
   question: defensible in principle, not worth the review risk now.
2. **`READ_CALL_LOG` and `READ_SMS` move to the `full` flavor**, together with `CommsLogger` and its harvest
   path. This works the same way as the listener: shared decision logic in `main`, with the Android binding
   and the permissions in `src/full/`. On Play these permissions have no qualifying exception, so declaring
   them gets the build rejected whatever the declaration says. This is the blocking finding of this review.
3. **`isMonitoringTool = child_monitoring`** is added to `src/main/AndroidManifest.xml` as
   `<meta-data android:name="isMonitoringTool" android:value="child_monitoring" />`, so both flavors carry
   it. The Full build carries it too, because Play Protect uses it on sideloaded installs as well.
4. **Persistent notification.** The agent's foreground service notification must be shown whenever any
   monitoring component runs, with OSRA's own icon. It must not be a silent or hidden channel. This becomes
   a test row (below), because the policy says "at all times when the app is running".
5. **`QUERY_ALL_PACKAGES` is replaced in `play`** by a `<queries>` element. `full` keeps the broad
   permission. The element declares three intents:
   - `MAIN` / `LAUNCHER`, for the user-visible apps that app limits and the app list need;
   - `com.android.phone.EmergencyDialer.DIAL` and `android.intent.action.DIAL`. These keep the #83
     emergency-dialer exemption measurable on Play: `AndroidPackageFacts.dialerRoleHolders()` resolves
     those handlers with `queryIntentActivities`, which returns nothing without package visibility (see
     the 2026-10-18 amendment).

   If a feature turns out to need other packages on Play, it goes on the declaration form with that feature
   named; the permission isn't declared by default.
6. **Accessibility** stays in both builds, with the Play Console declaration, an in-app disclosure screen
   (separate from the general privacy screen, affirmative tap, explains why) and the required video. Its
   actions stay deterministic and rule-based (block screen, back-out of a blocked app), which the policy
   permits.

## Fallback if Google refuses

- **A refusal of a single capability:** that capability moves to `full` the same way (decision logic shared,
  binding and permission in `src/full/`), and the Play listing stops naming it.
- **A refusal of the monitoring category as a whole:** OSRA ships `full` only, from its own signed download
  page. Play Protect will warn on install because of the `isMonitoringTool` flag, and onboarding has to say
  so. That is the cost of honesty under this policy.

## Consequences

- Good: the Play build declares nothing that has no route to approval, so the first submission isn't spent
  learning that.
- Cost: on Play, call and SMS logs are gone. Play onboarding must say so, in the same place and voice as the
  listener notice #95 added, and the parent app shows "available in the Full build" instead of an empty list.
  This belongs to the plan 2.6 part 3 onboarding row.
- Cost: #94 (`fix/91-commslogger-guard`) touches `CommsLogger`, which this ADR moves. #94 can land first,
  and the move follows as its own PR.
- Tests that must exist before the next Play build:
  - **Merged-manifest test (extends ADR-0016's).** It fails on `main` today. It asserts that:
    - the `play` merged manifest contains none of `READ_CALL_LOG`, `READ_SMS`, `QUERY_ALL_PACKAGES` or
      `BIND_NOTIFICATION_LISTENER_SERVICE`;
    - the `play` merged manifest's `<queries>` contains all three intents from decision 5;
    - **both** flavors contain `<meta-data android:name="isMonitoringTool" android:value="child_monitoring">`
      inside `<application>`, inherited from `src/main`.
  - **S1 on the Play build:** the emergency-dialer row from #83 runs on `assemblePlayDebug` as well as Full,
    because decision 5 is what keeps it passing there.
  - **Hardware row:** with the agent running, `adb shell dumpsys notification --noredact` lists OSRA's
    ongoing notification with its own small icon, and the notification is still there after the agent
    restarts.

## Not decided here

- The store listing text and the data safety form; they come with the Phase 5 release.
- `ACCESS_BACKGROUND_LOCATION` has its own Play location policy and declaration. It's in scope for the
  Phase 5 release review, not this ADR.

## Amendment 2026-10-18 (review by Kimi on #96)

- **B1 (blocking, accepted):** removing `QUERY_ALL_PACKAGES` would have blinded `dialerRoleHolders()` on Play.
  The role-holder API path and the OEM name table would probably still have covered S1, but the one control
  we deliberately over-exempt can't rest on "probably". Decision 5 now names the two dialer intents, and the
  manifest test and S1 on Play check them.
- **B2:** `isMonitoringTool` is a `<meta-data>` in `<application>` in `src/main`. That was already decision 3;
  the manifest test now asserts it in both flavors.
- **B3:** the onboarding notice for the lost call/SMS capture is now a stated cost, next to #95's listener
  notice.

## Amendment 2026-10-18 (the merged-manifest test landed)

The test listed under "Tests that must exist before the next Play build" now exists:
`apps/child-android/app/src/test/java/com/familyshield/agent/manifest/PlayMergedManifestTest.kt` and
`FullMergedManifestTest.kt`. It reads the manifest **AGP merged**
(`app/build/intermediates/merged_manifests/<flavor>Debug/**/AndroidManifest.xml`), not the source files,
because the source-text assertions #100/#106 relied on cannot see a permission a dependency's manifest
contributes — finding F2 in Claude's #101 review of #100 (`docs/QA/DISCUSSION-LOG.md` §3, #101).
No decision above changes: the reviewed permission set in `PlayManifestPolicy.kt` is decisions 1, 2 and
5 enforced as an allow list, alongside a deny list that names each forbidden permission and the decision
that forbids it.

## Addendum 2026-12-17 — optional incoming message previews on Play (amends decision 1; proposed)

**Status of this addendum:** proposed. It describes the only shape in which decision 1 may change, plus the
evaluation that must pass first. **Until Karim approves the result, decision 1 stands unchanged.** The Play
manifest and permission set stay as they are (`PlayManifestPolicy.kt`, `PlayMergedManifestTest.kt`), and no
listener is declared in `play`.

**Why now.** On 17 December Karim made OSRA Kids on Google Play the primary installation. Full stays an
optional advanced installation on the same family subscription ([#617](https://github.com/handfulofluck-lab/osra/issues/617#issuecomment-7803699291)).
He asked for an evaluation of optional checks on incoming social notifications for Play. Those checks need
explicit disclosure, consent, minimum data and Google review. They must reuse the existing code, with no
parallel capture pipeline.

**Scope, if approved.**
1. **Incoming message previews only**, from an explicit allow list of supported social apps already in
   `MonitoredApps`. Each entry is named on the disclosure and in the listing. Other notifications are not
   read. This covers banking codes, email, the system, a co-parent's apps, and any app not on the list.
2. **Out of scope:** native SMS, the phone call log and WhatsApp call events. Decision 2 is unchanged: SMS and
   call data stay in `full` only, and call events get their own review. Sent messages and screen capture keep
   their current rules.
3. **One pipeline.** Previews use the existing `NotificationCaptureService` → `NotificationCapturePolicy` →
   `SocialScanQueue` → `POST /v1/social/scan` path, through the shared-logic / flavor-binding pattern of
   ADR-0016. There is no second collector, model or queue.

**Controls.**
4. **Off by default.** Turning it on takes two separate switches:
   - a family-level Parent switch, "Check incoming message previews";
   - a per-app switch for each supported app.
   Both are needed. Existing children are unchanged; a missing key means off.
5. **Consent and disclosure.** Active parental consent is required (the same check as social monitoring). A
   prominent disclosure shows on the child's phone before Android's notification-access screen. It needs its
   own affirmative tap and says what is read, why, and what leaves the phone. When consent is withdrawn,
   either switch is turned off, or the notification access is revoked in Android settings, processing stops
   at once. Buffered lines are then dropped, as in ADR-0053's drop triggers.
6. **Persistent visibility.** The agent's persistent notification (decision 4) states that message previews
   are being checked whenever the feature is on.
7. **Minimum data.**
   - Text is redacted on the phone before any local storage or upload, with emails, phone numbers and digit
     runs in any script replaced by fixed tokens (`TextRedaction`), at the queue's admission point, so the
     stored row, the upload and every retry carry the same redacted text.
   - Benign lines are never stored (ADR-0006, ADR-0053).
   - The parent sees the alert, not a feed of previews.
   - A private security review of this admission point must be closed before any Play build carries the
     feature.

**Known loss of coverage (stated in the disclosure and the Parent help).** A preview carries only what the
sending app puts in the notification. Coverage is lost or partial when:
- the child turns off previews in the app;
- the chat is muted or archived, or the app's notifications are disabled;
- Android or the app shows only a summary such as "3 new messages";
- the message is media, a sticker, a voice note or a deleted message;
- Android withholds sensitive notification content from listeners (for example one-time codes);
- the phone is in a mode that suppresses notifications.

Sent messages are not seen through previews. This is a partial safety signal, not complete chat coverage, and
the Parent app must not imply otherwise.

**Evaluation before any decision.** This is synthetic only, with no handset work and no live submission in this step.
- **Cases:** paired English and Arabic synthetic previews, labelled in advance. They cover:
  - numbers, including Eastern Arabic digits;
  - email addresses;
  - dates;
  - requests for a code or contact ("send me the code", "what's your number");
  - ordinary conversation as the benign control.
- **Measures:** against the labels, record missed risks (by category and language) and false alarms. Record
  redaction correctness: no original number or email in the stored row or the request body.
- **On authorized signed builds, when scheduled:** latency from the notification being posted to the scan
  result, and battery impact over a fixed synthetic session compared with the feature off.
- **Stop rows:** consent off, the family switch off, the per-app switch off and Android access revoked must
  each stop processing, with no new row and no request.

**What approval needs.** The evaluation result goes to Karim through Codex. The listener can reach `play`
only after all of these:
- Karim approves the result;
- the Play data-safety form and the listing disclose the feature, and Karim approves the live form, as for
  ADR-0065;
- Google's review passes;
- the merged-manifest tests are updated in the same PR that declares it.

If Google refuses, the fallback above applies, and the feature stays in `full`.
