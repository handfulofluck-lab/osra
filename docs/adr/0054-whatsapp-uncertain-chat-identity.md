# ADR-0054: WhatsApp visit identity and uncertain-message scanning

- Status: accepted
- Date: 2026-11-29
- Scope: #1305 item 6 / PR #1328; Android child, API and parent app

## Context

Open-chat accessibility capture can observe a header and message rows while WhatsApp is changing chat. A display name alone is not a chat identifier: two contacts can share one, names can change, and an unsaved number is not a saved identity. Mixing lines from two visits into one alert's 3-before/3-after context is not acceptable. Karim's final rule is equally explicit: **an uncertain identity must never suppress a concerning message**.

The existing production scan path must stay behaviorally unchanged apart from carrying the uncertainty flag. Expanded context remains staging-only and production-off pending legal clearance. The item 7 consumer is `SocialScanQueue.stagedContextSink` after #1325.

## Decision

### One snapshot, one continuous visit

A certain snapshot requires all of the following, otherwise it is uncertain:

- exactly one nonblank `conversation_contact_name`, with the same value when re-read after the tree walk;
- header and every captured message row on one non-null `windowId`;
- the per-package `TYPE_WINDOW_STATE_CHANGED` generation is unchanged across the walk;
- no search/selection mode and no captured row without measured direction;
- the title does not look like an unsaved phone number.

The existing scorer still queues uncertain rows with `contactUncertain = true`, a best-effort title and no `verifiedChatKey`. They are never joined into verified context. Search/selection and missing-header snapshots therefore still scan rather than disappear.

### Opaque visit key

Each pairing generation owns 32 random bytes in memory only. The key is:

`base64url(HMAC-SHA256(k, package || NUL || NFC(trim(title)) || NUL || visitEpoch))`, truncated to 22 characters.

The visit epoch advances when the title or window generation changes. A new visit gets a new key without invalidating an old pending alert; the producer's existing 32-scope bound remains. Re-pair changes the random key and invalidates buffered scopes. No random key, raw title, node identity or visit epoch is logged, persisted or sent.

The alert contact name comes from the same snapshot as the key. No geometry, localized content description or display-name-only key is used.

### Durable uncertainty and separate alert windows

Android stores the flag on `pending_scans` through registered Room migration 4→5, so offline retries retain it. The API accepts an optional boolean defaulting to `false`, stores `SocialEvent.contactUncertain` through additive migration `0052_contact_uncertain` (after #1325's `0051`), returns it from `/v1/social/events`, and includes it in alert metadata when true.

The social contact/window key appends an uncertainty discriminator only when the flag is true. Existing certain/legacy keys remain byte-identical. Uncertain and certain events therefore never share a same-contact alert window.

### Parent explanation

The alert card, alert detail and social event row show the Bureau-approved outlined exclamation icon beside the best-effort name, with a 48×48 semantic target and ellipsis-safe directional rows. It opens a scrollable bottom sheet with a drag handle and one closing action. The English and Arabic title/body/button are exactly the lines approved on #1328 in comments 7258795573 and 7258804596. No raw ID or phone number is used as a fallback.

The binder to the item 7 sink is added with its test after #1325 merges, not assumed present merely because the interface exists.

## Alternatives rejected

- **Display name as the key:** collides across contacts, renames and chat switches.
- **Geometry or localized labels as direction:** changes with RTL, layout and language. Direction uses only the measured `status`/`date` ancestry.
- **Drop uncertain captures:** loses a concerning message, explicitly rejected by Karim.
- **One persistent chat UUID across visits:** risks joining discontinuous context and retains identity longer than the in-memory buffer needs it.
- **Invalidate every old scope on a new visit:** would erase a pending alert's remaining post-context; the epoch separates them instead.
- **Share the certain alert window with uncertain rows:** silently merges unrelated evidence; the discriminator prevents it.

## Consequences

- Context is continuous-visit only. Leaving a chat or changing window/title ends what later lines can attach to that visit; notifications remain a separate inbound source.
- Process death loses the random key and buffer; no persisted identity survives to be joined accidentally.
- A child using search or selection still gets the message scanned, with the parent uncertainty explanation rather than verified context.
- A Room upgrade and an API migration are required. They are additive and preserve old rows; old clients/default false retain their existing window keys.
- No production context is enabled by this decision. Production remains off until legal clearance.

## Verification contract

Named tests cover duplicate/changing headers, window and state races, search/selection, unsaved numbers, visit/pairing separation, fixed-length non-title-bearing keys, production-off, uncertain durable queue/wire propagation, API round-trip and window-key isolation, plus parent marker visibility, sheet opening and EN/AR light/dark frames at 390 px and 320 px/200%. The Flip4 safe-chat row reports counts only, including a forced-uncertain search case; no message or contact content is retained.
