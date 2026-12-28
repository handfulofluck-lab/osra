- Facebook Lite (`com.facebook.lite`) is the fourteenth monitored app (#1470): it maps to its own `facebook_lite` key on both Android capture paths (notifications and open-chat screen text), and the parent app gains a "Facebook Lite" row that can be switched on or off independently. Lite uses the same notification layout as Facebook, so the shared parser reads it with no Lite-specific branch; the capture table below is the 14-row matrix the issue asks for.

| # | App | Package(s) | Notifications (received) | Open chat (incoming) | Open chat (sent) |
|---|-----|-----------|---------------------------|----------------------|------------------|
| 1 | WhatsApp | `com.whatsapp`, `com.whatsapp.w4b` | yes | yes (own path) | yes |
| 2 | Instagram | `com.instagram.android` | yes | yes | yes |
| 3 | TikTok | `com.zhiliaoapp.musically`, `com.ss.android.ugc.trill` | yes | yes | yes |
| 4 | Snapchat | `com.snapchat.android` | yes | yes | yes |
| 5 | X | `com.twitter.android`, `com.x.android` | yes | yes | yes |
| 6 | Discord | `com.discord` | yes | yes | yes |
| 7 | Roblox | `com.roblox.client` | yes | yes | yes |
| 8 | LINE | `jp.naver.line.android` | yes | yes | yes |
| 9 | YouTube | `com.google.android.youtube`, `com.google.android.apps.youtube.kids` | yes | yes | yes |
| 10 | Telegram | `org.telegram.messenger`, `org.telegram.plus` | yes | yes | yes |
| 11 | Reddit | `com.reddit.frontpage` | yes | yes | yes |
| 12 | Messenger | `com.facebook.orca` | yes | yes | yes |
| 13 | Facebook | `com.facebook.katana` | yes | yes | yes |
| 14 | Facebook Lite | `com.facebook.lite` | yes | yes | yes |

Rows 2–14 share the generic non-WhatsApp capture path (`SocialCaptureTest` iterates every key); row 1 has its own path. Unit tests: `MonitoredAppsTest` (14 keys, Lite maps to `facebook_lite`), `NotificationCapturePolicyTest` (a Lite notification becomes a `facebook_lite` capture, same layout as Facebook), `SocialCaptureTest` (the all-apps parity loop now includes Lite), and the parent catalog/widget tests (`setup_monitoring_test`, `social_screen_test`) count 14 rows. Hosted `child-android` and Parent-app CI are the run evidence; this host has no Android SDK or Flutter, so no local suite was run.
