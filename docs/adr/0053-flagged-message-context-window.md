# ADR-0053: Bounded 3-Before / 3-After Conversation Context Around Flagged Messages

- **Status:** proposed
- **Date:** 2026-11-29
- **Context issue:** `#1305` Item 7; all-source staging extension `#1479` (Epic: Monday 30 Nov build; Claude rulings `#1305#issuecomment-7252357600` §4 & `#1305#issuecomment-7253318054`; Codex Item 6→7 contract `#1305#issuecomment-7254047937` & `b3ad5ab1`)

## Context

Single-line concern alerts often miss conversational context — a joke, a quoted lyric, or an escalating grooming exchange looks identical when only one line reaches the parent vault. At the same time, ADR-0006 commits OSRA to **never doing full-chat surveillance**: benign messages must never be stored, zero context may leave the child's phone for benign traffic, and legal clearance is still pending before enabling surrounding-line storage in production.

The original producer covered only verified open WhatsApp chats. The `#1479` staging/test-family scope requires the same bounded context for all 14 monitored apps, closed-chat notification captures and SMS, without treating uncertain source identity or direction as verified.

## Decision

1. **Staging-only dual gate, forbidden in production until legal clearance.**
   - API gate: requires BOTH an explicit verified staging deployment scope (`OSRA_DEPLOYMENT_SCOPE=staging`, matching `stagingQaModelEnabled`) AND `SOCIAL_MESSAGE_CONTEXT_ENABLED=true` (default OFF). Missing, unknown, or production deployment scope fails closed even if `SOCIAL_MESSAGE_CONTEXT_ENABLED=true`. `scripts/check-production-taskdef.mjs` classifies both `OSRA_DEPLOYMENT_SCOPE` and `SOCIAL_MESSAGE_CONTEXT_ENABLED` as `FORBIDDEN` (failing production task definitions even when set to `"false"`).
   - Android gate: `BuildConfig.SOCIAL_MESSAGE_CONTEXT_ENABLED` (default `false`; `release` hard-pins `false` unless `OSRA_API_BASE` points to staging; staging builds opt in via `OSRA_SOCIAL_MESSAGE_CONTEXT=true` / `-Posra.socialMessageContext=true`).
   - The `#1479` rollout is for designated staging test families under the existing child capture gates; it adds no new per-family API enforcement mechanism and no live-setting change.
   - When OFF (or outside verified staging scope), `POST /v1/social/scan` returns the exact existing response shape with no `contextReceipt`, and `POST /v1/social/context` refuses writes with `403 message_context_disabled`.

2. **Zero context leaves the phone until an opaque, device-bound concerning receipt arrives.**
   - `POST /v1/social/scan` carries **no** context lines and scores only the candidate `text`.
   - ONLY when `socialMessageContextEnabled()` is true AND social monitoring is enabled for the event's app in `RuleSet.socialMonitoring` AND the server accepts a **concerning** verdict (`flagged: true`) from an authenticated device does the server mint and return an opaque, HMAC-SHA256-signed, device-bound `contextReceipt` (`v1.<base64url({eid,cid,did,exp})>.<hexmac>`, valid for 10 minutes + 60 s flush grace).
   - Benign scans (`flagged: false`) NEVER receive a receipt, and `ok` alone is NEVER permission to upload context.

3. **Bounded in-memory buffer with exact verified or source-pseudonymous scopes.**
   - `MessageContextBuffer` implements `StagedChatLineSink` (`onLine(StagedChatLine)` + `onScopeInvalidated(ConversationScope)`), strictly in memory (never written to Room/DataStore).
   - The existing verified WhatsApp capture keeps its `StagedConversationCapture` path. `SocialScanQueue.recordContextLine` is the common recorder for fresh closed-chat notification lines and the separately reviewed SMS candidates. Every recorder call enforces the context flag, source monitoring rule, staging/pairing/consent gate and nonblank identity.
   - `ConversationScope(pairingGeneration, appPackage, verifiedChatKey)` keys stay strictly on-device and are never sent to the server. The legacy `verifiedChatKey` field carries the verified key when available; otherwise it carries a process-local HMAC pseudonym over a domain separator, pairing generation, app package and stable source identity. Raw contact/source identifiers are never logged or uploaded.
   - A source with a verified key or documented stable notification/SMS identity receives only its own isolated context. An uncertain screen capture with only a contact display label is **not** buffered: labels are not conversation-unique. Its scan and alert continue with `contactUncertain=true`. A proven all-app visit identity is follow-up #1567, not part of this build.
   - Occurrence snapshots are keyed by `(ConversationScope, occurrenceId)`. If a receipt's occurrence ID matches more than one scope, it is ambiguous and returns no context rather than selecting a conversation.
   - SMS `PendingScanDao.insertOnce` preserves atomic marker-and-scan insertion while returning the new pending-scan row ID, so a flagged response resolves the same occurrence and receipt as other sources.
   - When `onConcerningReceipt(occurrenceId, receipt, nowElapsedMs)` fires, the buffer recovers at most **3 prior** redacted lines from that exact `ConversationScope`, sweeps any lines observed after that occurrence while the scan was in flight, and opens a pending post-context window that collects up to **3 subsequent** redacted lines from that exact `ConversationScope` OR closes after **10 minutes (`600_000 ms` on monotonic `observedAtElapsedMs`)**, whichever comes first.
   - Missing, ambiguous or expired receipts discard silently. The common recorder is best-effort: no exception may escape into the source's scan/alert path.
   - **Immediate drop triggers (Claude ruling #4):** `onScopeInvalidated(scope)`, rule-driven app opt-out (`retainOnlyPackages`), consent withdrawal through the queue's direct `ConsentState` listener, or pairing change / unpair (`AgentSettings.addPairingListener`) immediately drop all buffered context and open post-context windows.

4. **Receipt-verified upload, transactional authority recheck, encrypted storage, and counts-only Alert update.**
   - `POST /v1/social/context` (`{ deviceId, receipt, before?, after? }`) enforces: per-device HMAC v2 auth, dual staging gate (`OSRA_DEPLOYMENT_SCOPE=staging` + `SOCIAL_MESSAGE_CONTEXT_ENABLED=true`), timing-safe receipt HMAC verification, receipt expiry (`409`), and strict device & child binding (`403`).
   - Inside a single database transaction, `POST /v1/social/context` locks the `"Child"` row FIRST (`SELECT … FROM "Child" … FOR UPDATE OF c`) — the exact same per-child lock taken by `POST /v1/family/children/:id/consent/revoke` and `PUT|PATCH /v1/rules/:childId` — and then locks `"SocialEvent"` (`FOR UPDATE OF se`), eliminating deadlocks while strictly serializing context commits against consent withdrawals and per-app social-monitoring opt-outs.
   - Under that lock, the transaction re-checks active jurisdiction-matching parental consent (`checkActiveConsent(childId, familyRegion, tx)` -> `428`), verifies `RuleSet.socialMonitoring` still enables the event's app (`isSocialMonitoringAppEnabled` -> `403 social_monitoring_disabled`), verifies the 10-minute + 60 s post-context window (`409`), and only then merges up to 3 before + 3 after lines (each trimmed and capped at 240 chars, carrying `direction: "inbound" | "outbound" | "unknown"`) and encrypts via `encryptSnippet` into nullable `SocialEvent.contextCipher` (`0051_social_event_context`) — zero plaintext in Postgres, Redis, or logs. `unknown` means the source could not verify direction; neither the API nor Parent may infer it. If withdrawal or app opt-out wins the lock, the queued write becomes a complete no-op (zero `SocialEvent` or `Alert` writes).
   - The existing linked `Alert` is updated in place with **counts-only** metadata (`contextBeforeCount`, `contextAfterCount`, `contextUpdatedAt` — never message text) and a silent realtime `alert` refresh is published to the family channel (no extra push notification).
   - `GET /v1/social/events` decrypts `SocialEvent.contextCipher` into `contextBefore` and `contextAfter` for authorized parents (`social` permission), rendered inside the Social concerns vault (`ConcernsSection` and `SnippetVaultModal`). Unknown-direction lines use neutral, non-outbound presentation with no `Received` or `Sent` label and no new user-facing copy. `AlertDetailScreen` / `AlertDetailP15Body` keep OSRA's vault privacy boundary (no raw message text on alert detail).

5. **Retention and erasure.**
   - Storing encrypted `contextCipher` directly on `SocialEvent` automatically inherits `RETENTION_DAYS` purging (`services/api/src/lib/usageModel.ts`) and full child/family cascade erasure.

## Alternatives Considered

- **Sending `contextBefore` inline on `POST /v1/social/scan`:** Rejected; even if discarded server-side for benign messages, surrounding lines would still leave the device for every benign scan. Requiring a concerning `contextReceipt` first keeps benign conversations 100% on-device.
- **Joining uncertain sources into verified chats or guessing their direction:** Rejected; that could attribute another conversation's text or speaker to a child. Isolated source pseudonyms and explicit `unknown` preserve useful staging context without inventing identity.
- **Dropping scans without safe context identity:** Rejected; context is best-effort and must never suppress the existing alert path.
- **Separate `SocialEventContext` table:** Rejected; one nullable encrypted column on `SocialEvent` is strictly bounded (<= 6 lines, <= 1,440 chars plaintext), avoids an extra join on every `GET /v1/social/events`, and cannot drift from `SocialEvent` retention/erasure.

## Consequences

- **Good:** Zero context leaves the phone for benign chats; parents reviewing a concern in the Social vault see up to 3 before and 3 after lines from every admitted staging source, with known-direction cues and neutral unknown-direction lines updating live on the same alert; production stays 100% off and gated by `check-production-taskdef.mjs`.
- **Costs:** A process kill during an active 10-minute window drops remaining unsent after-lines (already-uploaded lines remain encrypted on `SocialEvent`). Source-pseudonymous scopes are process-local, so a process restart also prevents later lines joining the previous process's source scope. A source with no stable identity has no context, while its scan still proceeds. Enabling in production later requires a reviewed PR removing `SOCIAL_MESSAGE_CONTEXT_ENABLED` from `FORBIDDEN` after legal clearance.
