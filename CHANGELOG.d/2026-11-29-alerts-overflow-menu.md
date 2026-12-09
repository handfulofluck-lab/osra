### Parent app — the Alerts ⋮ menu: mark all as read, dismiss all (epic #1305 work item 9)
- Both Alerts layouts (`AlertsP14Screen`, and the legacy `AlertsScreen` the P-07 shell renders) now carry
  a ⋮ overflow menu in the AppBar with **Mark all as read** (`done_all`) and **Dismiss all** (`clear_all`).
  On P-14 it is on the Alerts segment only; the Requests segment has no ⋮. With a child chip selected the
  labels name that child ("Mark all as read for {name}").
- **Mark all as read** greys out when nothing on screen is unread; **Dismiss all** greys out when the
  visible list is empty. Neither asks for confirmation. Each ends in a 6 s snackbar — "{n} alerts marked
  as read" / "{n} alerts dismissed" — with the app's existing `undo` label.
- **Dismiss all never hides an open SOS**: an SOS that is not acknowledged is skipped by the action, and
  the feed filter restores it even if a mark says otherwise.
- Both actions are the parent's own reading state, kept on the device
  (`shared_preferences` key `alerts_bulk_state_v1`, versioned by `attemptCount` like the #936 bell) and
  applied to the bell badge. The server has no read/unread or dismiss field — `Alert.acknowledged` is the
  only state, `POST /v1/alerts/:id/ack` is one-way, and acking in bulk would also resolve the incident the
  alert reports — so nothing is sent to the API and Undo is exact. Copy is in English and Arabic (ICU
  plurals with `{count}`); the Arabic strings are the Arabic Language Bureau's, transcribed unchanged.
