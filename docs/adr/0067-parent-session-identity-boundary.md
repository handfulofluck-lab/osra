# ADR-0067 — Parent session state ends at the identity boundary

- **Status** — accepted by Claude on 15 December 2026 in private `osra-security#110` (comment `7714018814`), with implementation verification still pending. This ADR records the design without live-account evidence or distribution clearance.
- **Related** — [ADR-0004](0004-parent-session-hygiene.md), [ADR-0022](0022-websocket-ticket-only.md), [ADR-0025](0025-session-revocation-counter.md).

## Context

The Parent keeps provider state, navigation state, credentials and notification state outside any one server response. Signing out or changing the authenticated server, parent or family must end every part of the old presentation session before another identity can render. Replacing only the authentication object does not do that: provider caches, route state and asynchronous storage completions have independent lifetimes.

The design must also preserve same-account behavior. Token rotation, a repeated bootstrap, timezone enrichment and an ordinary loading or error transition are not identity changes. Onboarding and pairing progress must survive same-account sign-out and process restart, while a different account must never inherit it.

## Decision

1. **One replaceable root.** `SessionScope` owns the root `ProviderScope`; it has no ancestor provider scope. Its key is the session generation. An identity boundary replaces and disposes the complete old container, including provider listeners and WebSocket state. The router is created and disposed inside that container, so its stack and route extras have the same lifetime.
2. **Identity and neutral bootstrap.** Identity is the effective server URL, parent id, family id and session generation. Sign-out, terminal session refusal, account/family change and server change advance the generation. Same-account token adoption, bootstrap, timezone enrichment and loading/error changes do not. The fresh container starts in neutral bootstrap; no previous family, location, alert or notification state is available to its first frame.
3. **Serialized credential fence.** One `SessionTokenStore` lives above the replaceable containers. Access and refresh tokens are committed as one generation-tagged JSON pair; legacy `jwt`/`refresh` fields are mirrors, never a second source to combine. Reads reject a pair from another generation and a clear writes a tagged null pair before removing mirrors. A successor pair written before identity discovery is atomically rebound to the next generation after cleanup; only then does the root advance to that same generation. Every read, pair write, clear and refresh completion is serialized and checked against the initiating generation. Refresh completion and refusal also compare the refresh token captured at request start. A superseded completion is a no-op: it cannot write, clear, start or join a refresh, or retry the original request. Request generation is captured at initial request initiation, not first read in the 401 handler.
4. **WebSocket boundary.** WebSocket setup reads its access token through the same store and checks generation before reconnect, ticket use and channel creation. Disposal and generation checks both stop old listeners.
5. **Out-of-container state.** Session cleanup clears account-owned alert presentation state and pending notification navigation, and fences asynchronous tap/wake completion. Device-global appearance, locale and one-time permission preferences stay. Onboarding, pairing and routine-safety state is preserved for direct same-account sign-in and cleared before a confirmed different identity renders; safety debt is never cleared merely to make a session render. An unmarked legacy install with account-owned state takes the safe-direction cleanup path; harmless `welcome`/`sign_in` progress and `pairing_pending: false` do not trigger it.
6. **Background work and taps.** Background notification wakes validate persisted session identity before fetching and immediately before presentation. A superseded presentation is dismissed and does not write shown-history state. Local notification payloads carry the presentation epoch, and FCM alert IDs are checked against the current account's alert snapshot before navigation. Process-global handlers remain single registrations with generation-fenced completion rather than being registered again per container.

### Persistence inventory

- **Keep (device/app scoped):** `server_url` (the new value survives its own boundary), `theme_mode`, `app_locale`, `push_permission_prompted_v1`, `social_new_apps_banner_dismissed_v1`, and the monotonic session generation. The FCM installation token is not deleted per account; existing server-side unregistration still applies.
- **Preserve for direct same-account continuation:** the four onboarding/pairing keys, `setup_routine_card:<childId>`, `setup_routine_owed:<childId>`, and unauthenticated MFA-reset resume state. Same-account token adoption and bootstrap do not clear them.
- **Clear before a different server/parent/family renders:** onboarding/pairing and per-child setup-routine keys, `alerts_bulk_state_v1`, `alerts_seen_state_v1`, `notify.levels`, legacy and current notification-presentation history, and the MFA-reset request id/email. This is a safe-direction reset, not per-account backup: returning to A after using B fetches A’s server data fresh and does not restore A’s old local wizard state.
- **Serialize delayed writes:** alert-seen, bulk-alert, onboarding, routine-card/owed, notification-level and MFA-reset writes use the root store’s generation-checked queue. Providers capture their owning generation at construction; API session adoption, MFA verification and password change retain the initiating generation. A late call cannot sample and adopt a successor's generation. Confirmed-identity cleanup uses the same queue, so an old write already inside storage finishes before cleanup rather than after it. Identity discovery and marker writes re-check the initiating generation so a stale bootstrap cannot clean or overwrite its successor.
- **Fail closed on durable-store failure:** every preference removal and the identity-marker write must return success. Cleanup then reloads the durable store and verifies no account key remains; marker writing reloads and verifies the new identity. MFA resume and notification history also verify absence after clearing. A `false` acknowledgment, surviving key or reloaded mismatch aborts activation and leaves B unauthenticated. Cache-only removal is never accepted as proof. Where `SharedPreferencesAsync` has no platform, notification history uses a legacy-`SharedPreferences` adapter with the same strict verification rather than skipping cleanup.
- **One resume record:** MFA reset stores one JSON `{requestId,email}` record and reads only that record. The split request/email fields are mirrors for diagnostics and are never combined into a resume suggestion. An incomplete, malformed or unknown record produces no resume suggestion; losing that convenience is acceptable.

## Alternatives rejected

- **Invalidate selected providers on auth changes.** The list is incomplete by construction and permits an old cached first frame. It also leaves route extras and out-of-container work alive.
- **Nest a keyed `ProviderScope` under the existing root.** Unoverridden providers resolve from the parent container, so the old state survives.
- **Fence only secure-storage writes.** A late refusal can also clear a newer pair, and a late 401 can start refresh before any write is attempted. Requests and retries need the same generation fence.
- **Clear every preference on every sign-out.** This breaks same-account onboarding and routine-safety guarantees and resets device-global preferences that contain no account data.
- **Restart process-global push handlers for each container.** Re-registration duplicates handlers. Keep the handlers and fence their asynchronous completions instead.

## Consequences

- A root replacement resets all in-memory providers, including those that are not account-specific; the fresh container reloads what it needs.
- The session store is a shared concurrency boundary and must remain serialized. Moving any credential operation back to direct secure storage bypasses the decision.
- Persisted state needs an explicit keep/key/clear decision whenever a new Parent cache is introduced.
- The design does not claim server-side family isolation from client tests. Server authorization remains a separate invariant and gate.

## Verification

Required verification uses synthetic Parent controls for immediate and delayed old responses, A→B and A→B→A, first-frame and settled rendering, retained router state, process recreation, same-account continuity, and delayed 401/refresh success/refusal with zero old retries. Storage controls also cover same-session token adoption while an older refresh is pending, a generation change during the retry token read, a gated stale identity decision, late MFA/password-change adoption, strict removal/read-back failures and routine writes queued across cleanup. Push and persistence controls cover delayed tap/wake completion, current-account FCM alert validation, account-owned cache cleanup, device-global preference retention and onboarding/routine safety preservation. Completion requires all of these rows, not only the controls already landed in a draft checkpoint.

No physical device, live account, deployment or distribution result is implied by the unit/widget evidence.
