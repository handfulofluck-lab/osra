# ADR-0062: Pair chat captures only with message identity evidence

- Status: proposed
- Date: 2026-12-12
- Scope: #1721, Android child capture and Social API
- Related: [ADR-0053](0053-flagged-message-context-window.md), [ADR-0054](0054-whatsapp-uncertain-chat-identity.md)

## Context

A notification and an open-chat view can each observe one message. Parent should see one flagged event when both sources identify that message. Each independent capture must remain eligible for classification when its identity is uncertain. Conversation continuity during a header transition is handled separately from cross-source pairing.

## Proposed decision

1. **Require direct identity evidence.** A capture adapter may pair two observations when the two sources share a stable message identifier or expose an explicit association with that individual message. The adapter must demonstrate the evidence on each supported app and direction. Shared text, a timestamp, a display name or a window ID alone cannot establish message identity. Sources with no supported evidence keep their existing scan behavior.
2. **Send opaque values.** Each eligible scan carries a random capture ID that survives retries. When the adapter corroborates a match, it assigns a separate random pair ID and names the two capture IDs in their respective source slots. This can refer to an observation already sent or queued but still in the pairing window. The IDs contain no underlying app identifiers, contact names or message content. Use a device-maintained opaque namespace for each app instance, including cloned apps. It stays stable through queue retries and resets with pairing. Existing scan fields remain governed by their current consent and retention rules.
3. **Resolve once on the server.** Accept a pairing claim only from the authenticated device. Scope the claim to the same child, device pairing, monitored app and app instance. Confirm the declared source and occurrence for each slot, and enforce the existing `CROSS_SOURCE_DEDUPE_WINDOW_MS` boundary. Keep a short-lived index of eligible capture IDs so a pair claim can arrive before or after the other scan. Persist the association with the chosen flagged event in one transaction so reordered delivery, simultaneous requests and retries cannot consume an observation twice. An uncorroborated, conflicting or expired claim preserves the incoming capture as independent. Requests from older clients use the same independent path. Pairing metadata expires within the pairing window and cannot be reused after unpairing.
4. **Keep the best confirmed attribution.** If exactly paired captures are both flagged, keep one event. A certain contact remains the displayed contact whichever observation arrived first. Attach verified context through the existing [ADR-0053](0053-flagged-message-context-window.md) rules. If the second accepted capture improves attribution, update the existing alert and linked event together and publish a silent refresh. The existing first-alert delivery, severity handling, consent gates and alert limits still apply.

## Alternatives considered

- Matching normalized content, contact or time can combine separate messages. It cannot authorize an attribution update.
- A persistent transcript identifier would require keeping a long-lived source identifier. Pair IDs only need to link two observations within the existing window.
- Delaying the first alert until the other source arrives increases time to notify and creates a wait for messages that have only one observation.

## Consequences

The adapter review found no shared message identifier in the current notification and accessibility adapters. All current chat apps keep independent scans and can still show both captures. Implement the wire fields and server storage when the first adapter demonstrates the required evidence. Review that adapter's evidence, queue behavior, pruning and alert updates before enabling pairing for it.

## Verification

- For every app enabled for pairing, test both source arrival orders, each supported direction and confirmed contact/context on the one resulting event. Exercise both orders against real PostgreSQL, including concurrent delivery and retries.
- Confirm partial rollout behavior with older clients and preservation of distinct lines with identical wording. Cover unavailable evidence, expired or already-consumed claims, app copies, different devices, re-pair and consent withdrawal.
- Verify existing alert delivery limits and the silent enrichment of an existing alert. Use synthetic fixtures and keep message contents and raw identifiers out of the receipt.
