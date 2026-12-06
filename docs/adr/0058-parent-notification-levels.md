# ADR-0058: Parent notification levels per alert category

- Status: proposed (draft PR, for the Monday 7 Dec 2026 test)
- Date: 2026-12-04 (UAE)
- Requested by: Karim (3 Dec 2026, 00:57 UAE): "in the settings menu in the parent app on iOS and Android there must be a
  notification section ... the parent can choose which category can trigger what level of notifications ... and toggle
  each one on/off easily."

## Context

Every alert today notifies every eligible parent with sound on the lock screen (minus the family-wide
`DigestPrefs.pushEnabled` mute and the `device_restarted` info rule). The parent app is one Flutter codebase for iOS and
Android, but the two platforms present notifications differently (#410):

- **iOS**: the server sends a visible APNs alert (localization keys, no content). The phone shows it without the app.
- **Android**: the server sends a data-only wake (`{w:"1"}`, one constant collapse key); the app fetches `/v1/alerts`
  and posts the notification itself.

## Decision

1. Three levels per category, **per parent** (each parent's own phone):
   `alert` (lock screen + sound, the default), `quiet` ("Silent": no sound, no banner, notification list only),
   `app_only` ("off": no notification). **No level hides an alert from the Alerts list or the badge.**
2. Stored as `Parent.notificationLevels` (JSONB, default `{}`; migration 0061). A missing key is `alert`, so nothing
   changes for any parent until they choose. Unreadable values read as `alert`.
3. **SOS and tamper are locked to `alert`** in the server (`levelFor`), the API (400 on a write) and the app (no
   switch, "Always on, for your child's safety"). The existing SOS / critical-tamper prefs bypass in `notify.ts` also
   bypasses levels.
4. Enforcement is on **both** sides because of the platform split:
   - server: `app_only` sends no push to that parent (`skipped=prefs` when nobody is left); `quiet` sends the iOS alert
     with `interruption-level: passive` and no `sound` key;
   - app: the Android background wake reads this parent's levels from `GET /v1/me/notification-levels` on every
     wake; a failed read means every category is `alert` (fail loud, never silent). `app_only` deliveries are not
     posted but are remembered, so they never pop up later. An alert made while its category was `app_only` keeps
     that decision through the catch-up even after the parent turns the category back on (Codex review): the
     server stamps `Parent.notificationLevelsOnSince[category]` when a write moves a category off `app_only`, the
     GET returns it as `onSince`, and the wake never posts an alert of that category created before that time.
     `quiet` posts on a new low-importance channel
     `osra_alerts_quiet` (iOS local fallback: passive). A shared-preferences copy (`notify.levels`) only feeds the
     Settings row's "All on / Custom" and is removed at sign-out.
   A per-message Android marker was rejected: one collapsed wake carries alerts of several categories.
5. API: `GET /v1/me/notification-levels` (every category, its level, the locked list, the allowed levels) and
   `PUT /v1/me/notification-levels` (partial map; unknown or locked categories → 400; read-modify-write in one
   transaction).
6. UI: Settings > Account > "Alert notifications" (next to Digest preferences). Rows grouped Safety / Activity
   with the approved `alertCategory*` names. Switch = on/off; when on, a two-segment choice Sound / Silent.
   Turning off **or silencing** self-harm, grooming, bullying, concerning content, unknown contact, social safety
   or gaming chat asks first (Cancel focused). The screen says when nothing will arrive: the phone's own
   notification switch (shared #1173 banner), the family-wide push mute, or a guardian without `alerts`.
7. Fable design review (4 Dec 2026): approve with changes; items 1-6 applied in this PR (live levels in the wake,
   confirm on Silent, notices, Sound/Silent labels, Serializable PUT + per-row revert, 320 px / 200 % test).

## Falsifiable claims (for the verifier)

- C1: a parent with `{}` gets exactly today's payloads (no `interruption-level`, `sound: "default"`).
- C2: `{geofence:"app_only"}` → no provider call for that parent's tokens; the other parent still gets one.
- C3: `{sos:"app_only"}` (hand-written row) → SOS still pushed, not passive.
- C4: `PUT {levels:{sos:"quiet"}}` / unknown category / unknown level / `{}` → 400, no write.
- C5: Android wake with `app_only` from the server → no local notification, key remembered; `quiet` → posted on
  `osra_alerts_quiet`; levels read fails → posted loudly.
- C6: alert A (geofence) created while geofence is `app_only`; parent switches geofence to Sound; an unrelated alert
  B wakes Android → only B (and any geofence alert created after the switch) is posted; A stays in Alerts and is
  remembered, so no later wake posts it either.

## Costs and limits

- One extra request per Android wake (`GET /v1/me/notification-levels`). If it fails the wake notifies loudly.
- The Settings row's "All on / Custom" comes from this phone's copy, so it can lag a change made on another phone.
- Android cannot change a channel's importance after creation, hence the second channel; a parent may also change that
  channel in system settings, which overrides us (OS rule).
- Seven languages: English + Arabic ship in the ARB; tr/id/ms/fr/ur strings are in the Language Bureaus' catalogues
  until the ADR-0042 registry turns those locales on.
