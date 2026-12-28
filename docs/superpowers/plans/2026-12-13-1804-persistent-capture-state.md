# OSRA #1804 Persistent Capture State Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Prevent visible-chat redraws from re-alerting after process restart without permanently suppressing later genuine messages.

**Architecture:** Restore the existing occurrence-sequence/overlap tracker before capture and persist only keyed-HMAC identities and bounded history. WhatsApp and non-WhatsApp screen captures share that tracker; only SMS and timestamped notification identities use the durable `insertOnce` ledger. Every storage or key failure starts empty and accepts a duplicate rather than dropping a message.

**Tech Stack:** Kotlin, Android Keystore HMAC-SHA256, Java IO, JUnit 4, existing Room scan queue.

**Spec:** Claude's route-1 ruling on PR #1804, comments `7662094468` and `7662094654`, 2026-12-13.

## Global Constraints

- Never persist plaintext message, contact, or raw window identity; persisted text and identity signatures are keyed HMAC-SHA256.
- Keep at most 200 occurrence-history entries per conversation, 5,000 history entries globally, and 32 conversations; expire entries after 7 days and prune at write time.
- Restore synchronously during `SocialCapture` construction, before the first accessibility capture. Only explicitly named conversations restore; anonymous-window records deliberately re-admit because window IDs and process-local generations are not durable visit identities.
- Durable `insertOnce` markers are limited to SMS and positive-timestamp notification IDs. Screen and `:fallback:` notification IDs use ordinary queue inserts.
- Corrupt state, unavailable storage, and lost keys start empty; no failure may suppress a capture.
- Consent pause, re-pair, app opt-out, and rule retention clear or prune both memory and persisted state.
- No handset, AWS, deployment, secret, store, or production action.

## Review Focus

- Same text appended later in one chat must receive a new occurrence ID; test in Task 2.
- Same text from another contact or the next day must alert; test in Task 2.
- Non-WhatsApp redraw after restart must not duplicate, while an appended repeat must alert; test in Task 3.
- Fallback notification position/text identity must never become permanent; test in Task 4.
- Truncated/corrupt files and key replacement must fail open without leaking plaintext; tests in Tasks 1 and 2.

---

### Task 1: Keyed capture identity and bounded private storage

**Files:**
- Create: `apps/child-android/app/src/main/java/com/familyshield/agent/social/CaptureHmac.kt`
- Create: `apps/child-android/app/src/main/java/com/familyshield/agent/social/ConversationCaptureState.kt`
- Create: `apps/child-android/app/src/main/java/com/familyshield/agent/social/ConversationCaptureFileStore.kt`
- Test: `apps/child-android/app/src/test/java/com/familyshield/agent/social/PersistentCaptureStateTest.kt`

**Interfaces:**
- Produces: `CaptureHmac.sign(value: String): String`, using an Android-Keystore-backed HMAC key and hex output.
- Produces: `CaptureConversationState(key, signatures, nextOccurrenceId, touchedAtMs, lastVisible, history, tailItemCount)`.
- Produces: `ConversationCaptureStateStore.load(): List<CaptureConversationState>`, `save(states)`, and `clear()`.
- Produces: `ConversationCaptureRetention.prune(states, nowMs)` enforcing 7 days, 200/conversation, 5,000 global history entries, and 32 conversations.

- [ ] **Step 1: Write failing storage and HMAC tests.** Cover deterministic keyed signatures, domain separation, no plaintext in saved bytes, round trip, truncated/corrupt input rejection, clear, and all retention bounds.
- [ ] **Step 2: Run the focused test and verify RED.** Run `./gradlew.bat :app:testFullDebugUnitTest --tests 'com.familyshield.agent.social.PersistentCaptureStateTest'`; expected failure is missing classes/functions.
- [ ] **Step 3: Implement the minimal store and HMAC adapter.** Use a versioned binary format in an app-private file, synchronized access, a temporary-file rename, and no new dependency. The Android adapter obtains/creates an `HmacSHA256` key in `AndroidKeyStore`; tests inject a pure JVM signer. File/key exceptions propagate only to the tracker boundary, which Task 2 makes fail-open.
- [ ] **Step 4: Run the focused test and verify GREEN.** Expected: all storage, privacy, and retention cases pass.

### Task 2: Restore the existing tracker and fail open

**Files:**
- Modify: `apps/child-android/app/src/main/java/com/familyshield/agent/social/ConversationCapturePolicy.kt`
- Test: `apps/child-android/app/src/test/java/com/familyshield/agent/social/PersistentCaptureStateTest.kt`

**Interfaces:**
- Extends `SeenTracker` with optional `store: ConversationCaptureStateStore?` and `signature: ((String) -> String)?`; a persistent tracker requires the keyed signature.
- `Seen` snapshots map to `CaptureConversationState`; history and visible tails contain keyed signatures, never raw text.

- [ ] **Step 1: Add fail-first restart tests.** Prove redraw-after-restart emits zero; appended identical text emits one with a new sequence; another contact and next-day repeats emit; corrupt store and replacement key start empty and emit; clear/retain/forget operations persist.
- [ ] **Step 2: Run the new tests against the current tracker and verify RED.** Expected: restored tracker has no prior state and emits the old viewport again.
- [ ] **Step 3: Implement restore and persistence.** Change default retention to 7 days, cap history at 200, convert current messages to keyed signatures before sublist/overlap comparisons, key-HMAC both named-contact and anonymous-window identity parts, preserve raw text only in returned captures, restore in `init`, and persist after write/clear/retain operations. Catch store/signature failures at the boundary and continue with empty or in-memory state.
- [ ] **Step 4: Run `PersistentCaptureStateTest` and existing `ConversationCapturePolicyTest`.** Expected: all pass, including existing overlap, scroll-back, adapter-growth, and window-bridge behavior.

### Task 3: Wire both screen-capture families before the first event

**Files:**
- Modify: `apps/child-android/app/src/main/java/com/familyshield/agent/social/GenericWindowContinuity.kt`
- Modify: `apps/child-android/app/src/main/java/com/familyshield/agent/social/SocialCapture.kt`
- Test: `apps/child-android/app/src/test/java/com/familyshield/agent/social/SocialCaptureTest.kt`

**Interfaces:**
- `GenericWindowContinuity.newCaptures(..., messages: List<String>, ...): List<ConversationCapturePolicy.Capture>` delegates to the shared `SeenTracker` rather than keeping a second nonpersistent occurrence model.
- `SocialCapture` constructs one store, one Keystore-backed signer, and one shared tracker before any event processing.

- [ ] **Step 1: Add fail-first WhatsApp and non-WhatsApp restart integration cases.** A restored old viewport queues zero rows; an appended identical message queues one with a fresh occurrence ID; pause/re-pair/opt-out remove persisted state.
- [ ] **Step 2: Run the named integration tests and verify RED.** Expected: current process-local trackers re-admit old rows after reconstruction.
- [ ] **Step 3: Wire the shared tracker.** Replace the non-WhatsApp unkeyed SHA/ordinal occurrence construction with the tracker's keyed sequence IDs and preserve redaction, direction, candidate admission, and active-window rules.
- [ ] **Step 4: Run `SocialCaptureTest` and `GenericWindowContinuity1721Test`.** Expected: all pass after expectations are updated only where restart-safe occurrence IDs intentionally replace old snapshot-local IDs.

### Task 4: Restrict permanent queue markers to unique message IDs

**Files:**
- Modify: `apps/child-android/app/src/main/java/com/familyshield/agent/social/ScanQueuePolicy.kt`
- Modify: `apps/child-android/app/src/main/java/com/familyshield/agent/social/SocialScanQueue.kt`
- Test: `apps/child-android/app/src/test/java/com/familyshield/agent/SocialScanQueueFlushTest.kt`
- Test: `apps/child-android/app/src/test/java/com/familyshield/agent/NotificationCapturePolicyTest.kt`

**Interfaces:**
- Produces: `ScanQueuePolicy.hasDurableOccurrenceIdentity(source: String, occurrenceId: String?): Boolean`.
- SMS nonblank IDs qualify; notifications require a positive timestamp and reject fallback IDs; every other source returns false.

- [ ] **Step 1: Add fail-first routing controls.** SMS and timestamped notification IDs call `insertOnce`; screen, fallback, and zero-timestamp notification IDs call ordinary `insert`. Update the old direct-chat restart assumption to assert no permanent screen marker while Task 2 owns redraw suppression.
- [ ] **Step 2: Run the queue and notification tests and verify RED.** Expected: the current queue routes every nonblank ID to `insertOnce`.
- [ ] **Step 3: Implement the policy check and use it at the existing DAO branch.** Keep in-memory dedupe, atomic SMS admission, context receipt binding, and watermark pruning unchanged.
- [ ] **Step 4: Run both suites and verify GREEN.** Include same-time notification duplicates and fallback same-text-later controls.

### Task 5: Documentation and complete gates

**Files:**
- Create: `docs/adr/0064-persistent-capture-state.md`
- Create: `CHANGELOG.d/2026-12-13-persistent-capture-state-1800.md`
- Modify: `docs/adr/README.md`
- Modify: `docs/TESTING.md`

- [ ] **Step 1: Record the accepted route-1 ADR.** Include the rejected time-bucket design, HMAC/privacy choice, 200/5,000/7-day/32 bounds, fail-open behavior, non-WhatsApp coverage, and the permanent-marker restriction.
- [ ] **Step 2: Document the new focused suite and evidence limits.** JVM tests cannot prove real Android Keystore or handset behavior; name the later device row rather than claiming it.
- [ ] **Step 3: Run focused Full and Play suites, then complete Full and Play unit tests.** Use JDK 17 and `ANDROID_HOME`; no red or timed-out process may be reported as passing.
- [ ] **Step 4: Run conflict, secret, workflow, and diff hygiene checks.** Confirm a clean worktree, no plaintext fixtures in persisted bytes, and only intentional roadmap/changelog changes.
- [ ] **Step 5: Update PR #1804 with restatement, raw gates, falsifiable claims, and evidence boundaries.** Mark ready only after the branch is pushed and hosted checks are green; Codex verifies and Ahmed reviews key handling.
