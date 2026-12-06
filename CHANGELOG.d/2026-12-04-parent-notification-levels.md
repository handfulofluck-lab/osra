### Parent app + API — Settings > Notifications: choose how each alert category notifies you (ADR-0058)
- New Settings > Notifications screen (iOS and Android): for each alert category the parent picks Sound (lock screen,
  the default), Silent (notification list only) or off (shown in Alerts only). SOS and protection alerts are always on.
  Turning off or silencing a high-risk category asks first; the screen says when the phone, the family mute or a guardian role means nothing will arrive. No setting ever removes an alert from the Alerts list.
- API: `GET/PUT /v1/me/notification-levels`, per parent, stored in `Parent.notificationLevels` (migration 0061, default
  `{}` = today's behaviour). Push fan-out skips `app_only` parents and sends iOS `passive` alerts for Silent; the Android
  wake reads the same choice from the server on every wake (a failed read notifies loudly) and posts Silent alerts on the new `osra_alerts_quiet` channel.
- Verified here: `services/api` vitest (new `notification-levels.test.ts` + full suite), `flutter analyze` clean,
  `flutter test` (new `notification_levels_test.dart` + full suite). Not yet verified on a real phone.
- Catch-up fix (Codex review): an alert made while its category was "In the app only" is never posted by a later Android wake after the category is turned back on (`Parent.notificationLevelsOnSince`, returned as `onSince`).
