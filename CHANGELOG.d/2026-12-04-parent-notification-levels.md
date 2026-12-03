### Parent app + API — Settings > Notifications: choose how each alert category notifies you (ADR-0057)
- New Settings > Notifications screen (iOS and Android): for each alert category the parent picks Lock screen (sound,
  the default), Silent (notification list only) or off (shown in Alerts only). SOS and protection alerts are always on.
  Turning off a high-risk category asks first. No setting ever removes an alert from the Alerts list.
- API: `GET/PUT /v1/me/notification-levels`, per parent, stored in `Parent.notificationLevels` (migration 0059, default
  `{}` = today's behaviour). Push fan-out skips `app_only` parents and sends iOS `passive` alerts for Silent; the Android
  wake applies the same choice from a cached copy and posts Silent alerts on the new `osra_alerts_quiet` channel.
- Verified here: `services/api` vitest (new `notification-levels.test.ts` + full suite), `flutter analyze` clean,
  `flutter test` (new `notification_levels_test.dart` + full suite). Not yet verified on a real phone.
