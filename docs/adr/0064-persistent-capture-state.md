# ADR-0064: Persistent keyed state for visible-chat occurrence continuity

Status: accepted (Claude's route-1 ruling on #1804, comments 7662094468 and 7662094654, 2026-12-13)

## Context

A process restart used to reset visible-chat overlap tracking. Reopening the same conversation could therefore scan old bubbles again and raise duplicate alerts. Sending screen-derived IDs to the permanent scan marker ledger prevents that duplicate only by creating a worse failure: those IDs contain text and position rather than a unique real-message identity, so the same words from another contact, in another conversation, or on a later day can be suppressed permanently. Notification fallback IDs have the same position/text limitation.

The design must suppress a redraw without suppressing a genuine later occurrence. Where those goals cannot be distinguished because state is corrupt or a key is unavailable, the safe product failure is a duplicate scan, never a missed concerning message.

## Decision

1. Restore the existing conversation occurrence/overlap tracker synchronously before the first accessibility capture. WhatsApp and non-WhatsApp visible capture share one tracker and one store. Restore only explicitly named conversations: Android window IDs and process-local generations are not durable visit identities, so anonymous-window records deliberately re-admit after restart.
2. Persist only keyed HMAC-SHA256 identities for message text, predecessor/successor signatures, contact identity, and anonymous-window identity. The key is held in Android Keystore under `osra-visible-capture-v1`; plaintext messages, contact names, and raw window identities are never written to this store.
3. Keep at most 200 occurrence-history entries per conversation, 5,000 history entries globally, and 32 conversations. Expire state after seven days and prune at write time, oldest first. Preserve occurrence sequence and overlap history so an appended identical message receives a fresh occurrence ID.
4. Serialize durable admission and state commitment per app. Admit each occurrence to the durable queue first and commit its seen state only after every admission succeeds and the scrape-time invalidation generation still matches. Check that validity before every admission and again inside the queue mutex so Pause, opt-out, or re-pair stops an active batch as well as its commitment. A refusal, pause, opt-out, re-pair, or process death before commitment therefore re-admits on a later natural scrape, with no inner retry loop (Claude ruling 7665406215 and Ahmed/Claude review 7668280883/7668290286). Reorder, trailing-suffix, and neighbour-pair heuristics are limited to the current visit; restored state and paths without positional evidence fail open rather than dropping possible scrolls.
5. Use permanent `insertOnce` queue markers only for nonblank SMS IDs and timestamped notification IDs. Screen IDs and notification `:fallback:` IDs use ordinary durable queue inserts; in-memory dedupe and the restored bounded tracker own their redraw suppression.
6. Corrupt, truncated, unreadable, or unwritable state and signing/key failures fail open. Recovery starts with empty or in-memory state and may accept a duplicate; it must not suppress a capture. Consent pause, re-pair, app opt-out, and rule retention persist tombstones/epochs before clearing memory, and restore ignores records older than the newest tombstone. If tombstone and fallback deletion both fail, an in-process untrusted state re-admits and emits a content-free health signal.

## Reasoning

Occurrence continuity is state, not a permanent property of message text. Restoring sequence and overlap evidence distinguishes an unchanged viewport from a later appended repeat without assigning a lifetime meaning to words such as "ok". Keyed hashes avoid a dictionary of known child messages and contact identities in an app-private file. Bounding both per-conversation and global history prevents social capture volume from becoming unbounded local retention.

Restricting permanent markers to real unique IDs preserves the existing atomic SMS admission and timestamped-notification redelivery behavior without turning a heuristic screen identity into a permanent suppression decision.

## Alternatives considered

- **Contact plus current-time bucket:** rejected. A narrow bucket re-alerts a redraw after restart; a wide bucket drops a genuine same-text message later in the bucket. No single width satisfies both required cases.
- **Permanent markers for every nonblank occurrence ID:** rejected. Screen and fallback IDs are position/text heuristics, not unique real-message identities, and the scan-marker stage has no suitable permanent social-volume retention contract.
- **Process-local tracking only:** rejected because it recreates the reported duplicate after every process restart.
- **Unkeyed SHA-256 persistence:** rejected because short message and contact values are guessable from their hashes.

## Consequences

- Old viewports can be admitted again when their state expires, is pruned, is corrupted, or cannot be decrypted by the current key. This duplicate-alert bias is deliberate.
- The 32-conversation and 5,000-entry global caps discard oldest continuity under pressure; a redraw of discarded state may scan again.
- A local HMAC key is not a server reconciliation mechanism and does not make a screen occurrence globally unique. Permanent queue suppression remains limited to SMS and timestamped notification IDs.
- If both tombstone creation and fallback blanking fail, re-admission is guaranteed only in the running process. Pause and app opt-out have no separate durable generation here, so a restart after that double write failure can still restore stale records; this is a remaining recovery limit, not a claim of fresh-process safety. Re-pair has its own pairing generation but does not close the pause/opt-out case.
- File writes occur on capture-state changes and add local I/O to the accessibility path. The bounded binary format and write-time pruning bound that work.
- JVM tests use injected HMAC and file fakes. They do not prove Android Keystore behavior, accessibility behavior on a real application, process death, or handset performance; those require a separately scheduled device row.

## Evidence

- #1804 Tasks 1 and 2 add keyed signing, versioned private-file storage, corrupt/truncated-input rejection, seven-day expiry, 200/5,000/32 retention bounds, restart restore, and fail-open tracker tests.
- Task 3 covers WhatsApp and non-WhatsApp restart redraws, appended identical messages, candidate reordering, unstable visits, pairing after construction, pause, opt-out, and re-pair invalidation. The admission suite covers refused admission, a fresh tracker between admission and commitment with the queue row retained, ordered concurrent occurrences, scoped tombstones, and both invalidation failure branches. Task 4 covers permanent-marker routing for SMS, timestamped notifications, screens, fallback IDs, and zero timestamps.
- Full and Play JVM suites, independent cross-family verification, and Ahmed's key-handling review are required before merge. No handset, AWS, deployment, or OTA evidence is claimed by this ADR.
