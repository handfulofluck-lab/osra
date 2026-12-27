# Google Play Data safety answers

**What this is for.** These are the answers for Google Play's **Data safety** form, for both Play apps:

- the **child agent**, `play` flavour (`apps/child-android`). The sideloaded `full` build is not on Play and is
  not covered here;
- the **parent app** (`apps/parent-app`).

Each answer points at the code that makes it true, so a reviewer can check it. It is not legal text. Karim's
decisions, and the work they still need, are listed at the end (§6).

**Checked against:** `origin/main` at `3326e704bd` (2026-12-26), the commit of Parent build 3370. Every `file:line` pointer below was renewed on that commit, so open them there: on a later `main` the lines move. If another build goes to Google, they are renewed on that one. It started as §2 of the 29 October Play submission draft.

**Updated 2026-12-26**: the parent's vote on a flagged message has a row (§4), removing one child in the app is described (§2.1), the way to Delete account is the one of the store build, and §5 has the decision that the name in a message alert goes after 90 days, with the message text, and so do the channel and title in an alert about a flagged video. **Updated 2026-12-24** with Karim's Play decisions 5 to 17, `#1882` (new-child `in_app_search` default), Parent phone / client-identity / Maps SDK disclosures, Kids helpline-alert Web browsing & ML Kit / Firebase disclosures, and current `https://osratech.com/delete-account` wording. §6 lists every decision and what remains open.

---

## 1. How to read the answers

Google treats a transfer to a service provider that processes data on our behalf (AWS hosting, Google FCM
delivery, the email sender: AWS SES once #562 C lands, decision 11) as **not "sharing"**. Every "Shared = No" below relies on that rule.

"Encrypted in transit" rests on the release network-security configs. Both are HTTPS-only:

- child: `apps/child-android/app/src/main/res/xml/network_security_config.xml:5`;
- parent: `apps/parent-app/android/app/src/main/res/xml/network_security_config.xml:5`.

The debug builds override these files for LAN testing. The debug builds are never uploaded.

## 2. Form-level answers, both apps

| Question | Answer |
|---|---|
| Collects or shares required data types? | Yes |
| All user data encrypted in transit? | Yes (configs above) |
| Way to request deletion? | **Yes: in the app and on the web.** Details in §2.1. |
| Independent security review? | No |
| Is delivering the child's data to the parent's account "sharing"? | **No** (Karim, decision 8). The parent is the account holder who set it up, and it is the app's core function. |

### 2.1 How a user deletes their account and data

Only the parent app creates accounts. The child agent has no account of its own: a child's data belongs to
the parent's family and is deleted with it.

| Path | What the user does | Evidence |
|---|---|---|
| **In the parent app** | **Settings** (the tab at the bottom), then **Account**, then **Delete account**, the last row. The parent types their own email, then their password, and their authenticator code if MFA is on. **Privacy and data** has a Delete button to the same page. | The store build sets `OSRA_UX_FINAL`: row `apps/parent-app/lib/features/settings/settings_screen.dart:427-434`; Privacy and data `apps/parent-app/lib/features/settings/privacy_screen.dart:455`; route `apps/parent-app/lib/app.dart:177`; the call `apps/parent-app/lib/features/settings/delete_account_screen.dart:81-87` |
| **On the web (the URL for the Play Console)** | **`https://osratech.com/delete-account`** (decision 5). Today this page does not forward to the API page and has no one-time link: it asks the user to email `support@osratech.com` and promises deletion within 30 days (English only for now). | Live page at `https://osratech.com/delete-account`. (The API self-service flow at `/v1/account/delete` — `services/api/src/routes/account.ts:238,246,263,281`, mounted at `services/api/src/server.ts:208` — is not wired behind this URL yet.) |

What each deletion removes:

- **The owner** deletes the whole family: every child's data, every linked phone, every other parent and
  guardian, and the family (`DELETE /v1/family`, `services/api/src/routes/family.ts:595-609`;
  `services/api/src/lib/accountDeletion.ts:182`).
- **A co-parent or guardian** deletes only their own account. The family and the children stay
  (`DELETE /v1/me`, `services/api/src/routes/me.ts:331-344`; `services/api/src/lib/accountDeletion.ts:219`).
- Each child goes through the same erasure the server already had: every child-scoped table, and each phone's
  token is revoked (`services/api/src/lib/usageModel.ts:1368-1398,1415`).
- **Kept:** the ids of signed-out tokens until those tokens would have expired, at most 8 days
  (`services/api/src/lib/accountDeletion.ts:121-124`), and database backups until they rotate out.

**One child's data, without deleting the account:** the owner opens the child's page, then **Remove (name) from OSRA** at the
bottom, and types their password (`apps/parent-app/lib/features/children/child_detail_screen.dart:602-619`;
`apps/parent-app/lib/features/children/remove_child_screen.dart:89-96`; `DELETE /v1/family/children/:id`,
`services/api/src/routes/family.ts:376-421`). The form's optional question about deleting some data wants a web
link, and `osratech.com/delete-account` does not describe this way yet, so leave that question unanswered.

## 3. Child agent (Play flavour)

| Data type | Collected | Shared | Purpose | Optional? | Evidence |
|---|---|---|---|---|---|
| **Precise location** | Yes | No | App functionality (locate, geofence alerts) | Required. Onboarding marks it required (`apps/child-android/app/src/main/java/com/familyshield/agent/setup/OnboardingPolicy.kt:77-84`). | `apps/child-android/app/src/main/AndroidManifest.xml:33-34` (fine and background); `apps/child-android/app/src/main/java/com/familyshield/agent/network/dto/PayloadDtos.kt:6-11` (lat, lng, accuracy, time); upload `apps/child-android/app/src/main/java/com/familyshield/agent/services/LocationService.kt:458`; high-accuracy locate `:352`. Kept 30 days (§5). |
| **Approximate location** | Yes | No | App functionality | Required | Routine fixes use `PRIORITY_BALANCED_POWER_ACCURACY` (`apps/child-android/app/src/main/java/com/familyshield/agent/services/LocationService.kt:67,419`) |
| **Personal info** (name, email, phone, address, IDs, other) | No for the device user | — | — | — | The child's name and date of birth are entered in the parent app, not by the agent (`services/api/src/routes/family.ts:50-57`). Third-party names and numbers are under Contacts below. |
| **Messages: Other in-app messages** | Yes | No | App functionality (safety alerts) | Optional: the parent can switch it off per app (`apps/child-android/app/src/main/java/com/familyshield/agent/social/SocialCapture.kt:239`, `apps/child-android/app/src/main/java/com/familyshield/agent/network/dto/RulesDtos.kt:27`). The parent chooses the apps during setup, all ticked by default (decision 14; the setup step is #562 D). Today the key's absence means on. | Capture of visible text in 14 mapped apps including Facebook and Facebook Lite (`apps/child-android/app/src/main/java/com/familyshield/agent/social/MonitoredApps.kt:15-38`; `apps/child-android/app/src/main/java/com/familyshield/agent/social/SocialCapture.kt:144,348-358,389-397`, at most 4000 characters per event `:615`). Masked on the phone (`apps/child-android/app/src/main/java/com/familyshield/agent/social/TextRedaction.kt:19-23`). Sent in batches (`apps/child-android/app/src/main/java/com/familyshield/agent/social/SocialScanQueue.kt:443-463`; `apps/child-android/app/src/main/java/com/familyshield/agent/network/dto/SocialDtos.kt:13-21,33`). The server keeps only a flagged excerpt of at most 240 characters, encrypted (`services/api/src/lib/previewCut.ts:2`, `services/api/src/routes/social.ts:502-516`), deleted after 90 days (§5). |
| **Messages: SMS/MMS** | **No** (Play) | — | — | — | Forbidden in the Play artefact (`apps/child-android/app/src/test/java/com/familyshield/agent/manifest/PlayManifestPolicy.kt:47-48,60-61`); `CAPTURE_CALL_SMS=false` (`apps/child-android/app/build.gradle.kts:305`); no-op capture (`apps/child-android/app/src/play/java/com/familyshield/agent/di/CommsBindingModule.kt:20`). WhatsApp call rows come only from the Full build's notification listener (`apps/child-android/app/src/full/java/com/familyshield/agent/services/NotificationCaptureService.kt:63`). |
| **Messages: Emails** | No | — | — | — | No email access in the manifest (`apps/child-android/app/src/main/AndroidManifest.xml:32-51`) |
| **Photos and videos** | No | — | — | — | The camera is used only for the QR preview. Nothing is stored or sent (`apps/child-android/app/src/main/AndroidManifest.xml:50`; `apps/child-android/app/src/test/java/com/familyshield/agent/manifest/PlayManifestPolicy.kt:37`). |
| **Audio** | No | — | — | — | No `RECORD_AUDIO` (allow list `apps/child-android/app/src/test/java/com/familyshield/agent/manifest/PlayManifestPolicy.kt:25-43`) |
| **Files and docs** | No | — | — | — | No storage permission (same allow list) |
| **Calendar** | No | — | — | — | Same |
| **Contacts** | Yes | No | App functionality (safety alerts, unknown-contact alert) | Optional, with message capture | A chat partner's displayed name or number goes with each scan (`apps/child-android/app/src/main/java/com/familyshield/agent/network/dto/SocialDtos.kt:19`; `apps/child-android/app/src/main/java/com/familyshield/agent/social/SocialCapture.kt:348-358,389-397`). When the parent has set a contact allow list (`apps/child-android/app/src/main/java/com/familyshield/agent/network/dto/RulesDtos.kt:28-32`), a numeric contact not on it raises an alert carrying its digits (`apps/child-android/app/src/main/java/com/familyshield/agent/social/SocialScanQueue.kt:683-703`). No `READ_CONTACTS`. The name or number in an alert is deleted after 90 days, together with the message text (decision of 26 Dec 2026; state of the live server in §5). |
| **App activity: App interactions** | Yes | No | App functionality (limits, reports) | Required: setup can't finish without it. Usage access is required (`apps/child-android/app/src/main/java/com/familyshield/agent/setup/OnboardingPolicy.kt:45`). Sent only after Agree on the app information screen (`apps/child-android/app/src/main/java/com/familyshield/agent/setup/AppInfoSharing.kt:36`). | Per-app minutes, total, unlocks (`apps/child-android/app/src/main/java/com/familyshield/agent/network/dto/PayloadDtos.kt:40-48`; upload `apps/child-android/app/src/main/java/com/familyshield/agent/telemetry/UsageReporter.kt:314-319`, held back without Agree at `:255-261`). The foreground app every 60 s or less while the screen is on (`apps/child-android/app/src/main/java/com/familyshield/agent/telemetry/LiveActivity.kt:12-20`; `apps/child-android/app/src/main/java/com/familyshield/agent/telemetry/UsageReporter.kt:453-457`). |
| **App activity: Installed apps** | Yes | No | App functionality (app rules, install alerts) | Required: setup can't finish without it. Sent only after Agree on the app information screen (`apps/child-android/app/src/main/java/com/familyshield/agent/setup/AppInfoSharing.kt:36`). | Package, label, system flag, whether Android treats it as essential, and each app's public launcher icon (Base64, `InstalledAppDto.icon`; `apps/child-android/app/src/main/java/com/familyshield/agent/network/dto/PayloadDtos.kt:129-141`; upload `apps/child-android/app/src/main/java/com/familyshield/agent/apps/InstalledAppsReporter.kt:68-75`). Install alert (`apps/child-android/app/src/main/java/com/familyshield/agent/receivers/InstallAlertDelivery.kt:97-115`). |
| **App activity: Other actions** | Yes | No | App functionality | Required | SOS (`apps/child-android/app/src/main/java/com/familyshield/agent/sos/SosActivity.kt:222-244`); access request from the block screen (`apps/child-android/app/src/main/java/com/familyshield/agent/enforcement/BlockActivity.kt:505-525`) |
| **App activity: In-app search history** | Yes | No | App functionality (safety alerts, search safety review) | Optional: browser, YouTube, Google app, and monitored social-app searches are collected under the parent's `web_search` / `youtube` switches even when `in_app_search` is off; searches inside other apps on OSRA's reviewed list (games, video, music, shopping, education, reference) sit behind the parent's dedicated `in_app_search` switch (**on by default for newly created child profiles**; existing profiles stay unchanged; profiles missing the key default to off — ADR-0069, `services/api/src/lib/defaultRules.ts:7,14,61,67-107`, `services/api/src/routes/family.ts:309`); maps/navigation, banking/finance, health/medical and crisis/helpline apps are always excluded. | Capture (`apps/child-android/app/src/main/java/com/familyshield/agent/social/SearchCapture.kt`, `AppSearchPolicy.kt`, `AppSearchTracker.kt`), reviewed package list (`apps/child-android/app/src/main/resources/com/familyshield/agent/social/reviewed-in-app-search-packages.tsv`), masked on device (`SearchQueryPolicy.kt`), uploaded via `POST /v1/content/search-event` (`services/api/src/routes/content.ts:229`) with fixed engine keys (never raw third-party package names). Every captured search (both unflagged at `info`, `:374-377`, and flagged, `:394-426`) is stored encrypted in the family vault (`SocialEvent`), not only flagged ones, and deleted after 90 days (§5). |
| **Web browsing history** | **Yes** | No | App functionality (help or crisis service alerts) | Required (part of web filter) | Even with `SITE_NAMES_ENABLED` off, a visit to a help or crisis service sends its `serviceId` (never the raw URL or page path) to the server as a `helpline_visit` alert (`apps/child-android/app/src/main/java/com/familyshield/agent/vpn/HelplineAlertReporter.kt:99-137`), as disclosed in the app (`disclosure_web_filter_intro`, `apps/child-android/app/src/main/res/values/strings.xml:630`). DNS is otherwise filtered on the phone and forwarded to the network's resolver (`apps/child-android/app/src/main/java/com/familyshield/agent/vpn/FilterVpnService.kt:634-654,668-677`). General visited host names (`recordSiteVisit` / `flushSiteVisits`, `FilterVpnService.kt:565,600` → `postActivityEvents`, `ApiService.kt:142`) upload only when the deployment flag `SITE_NAMES_ENABLED` is true (`services/api/src/lib/siteNames.ts:12`, `ruleSync.ts:241`, `SiteVisitGate.kt:39-44`); the production task-definition check refuses that flag (`scripts/check-production-taskdef.mjs:106`), so general visited host names are not sent in this Play release (staging may set it for test families; lifting it for production requires updating the privacy notice first, Karim's condition 16 Nov, osra#1218). With `SITE_NAMES_ENABLED` off, a blocked-site attempt reaches the parent as an alert with no site name (`FilterVpnService.kt:541-550`). When the network's resolver is unknown, queries go to Cloudflare's and Google's public resolvers (`FilterVpnService.kt:635,804`); OSRA never receives them and both resolvers are named in the privacy policy (decision 12 B). |
| **App info and performance: Diagnostics** | Yes | No | App functionality; fraud prevention, security and compliance (tamper detection, update prompts); analytics (ML Kit barcode scanner) | Required | See §3.1. Also ML Kit barcode scanner collects device and app information, speed figures, and error codes for diagnostics and usage analytics (https://developers.google.com/ml-kit/android-data-disclosure). |
| **App info and performance: Crash logs** | No | — | — | — | No crash SDK in `apps/child-android/app/build.gradle.kts:403-470`. Firebase Messaging and ML Kit barcode disclosures are now reflected in Diagnostics and Device or other IDs above; still to check: Play services location (§6, Claude). |
| **Device or other IDs** | Yes | No | App functionality (push, device authentication), security, analytics (ML Kit barcode scanner) | Required | FCM token (`apps/child-android/app/src/main/java/com/familyshield/agent/services/FirebaseMessagingSvc.kt:70-84`; `apps/child-android/app/src/main/java/com/familyshield/agent/network/dto/PayloadDtos.kt:108-110`) and Firebase installation ID (https://firebase.google.com/docs/android/play-data-disclosure); ML Kit barcode scanner device or per-installation identifier for diagnostics and usage analytics (https://developers.google.com/ml-kit/android-data-disclosure). The device name typed at pairing, which defaults to the model (`apps/child-android/app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt:2642`), is stored as the phone's label (`services/api/src/routes/devices.ts:703`). |
| **Financial info** | No | — | — | — | No payment code or permission |
| **Health and fitness** | No | — | — | — | — |

### 3.1 What "Diagnostics" covers

| What | Evidence |
|---|---|
| Battery %, location-permission state, the rules version the phone has applied | `apps/child-android/app/src/main/java/com/familyshield/agent/network/dto/PayloadDtos.kt:49,56,62` |
| **Device model and OS version**, sent once at pairing | `apps/child-android/app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt:2640-2641`; checked at `services/api/src/routes/devices.ts:146-148`; stored at `:703-704` (`services/api/prisma/schema.prisma:421,425`). The SOS alert title names the model (`apps/child-android/app/src/main/java/com/familyshield/agent/sos/SosActivity.kt:228`). |
| **The ADR-0034 capability report**: the app's build (app, version, build number, flavour), the state of each setup permission, the state of each protection feature, and how many other user profiles or spaces the phone has, by kind. Counts and kinds only: no user names, ids or app lists. | Built on the phone (`apps/child-android/app/src/main/java/com/familyshield/agent/capabilities/CapabilitiesPolicy.kt:103-134`; `apps/child-android/app/src/main/java/com/familyshield/agent/capabilities/CapabilityReporter.kt:60-73`). Shape `packages/shared-types/src/capabilities.ts:92-272`. Sent with every telemetry upload and when a permission changes (`apps/child-android/app/src/main/java/com/familyshield/agent/network/dto/PayloadDtos.kt:63-70`; `apps/child-android/app/src/main/java/com/familyshield/agent/telemetry/UsageReporter.kt:303-323,592-615`), and at pairing (`apps/child-android/app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt:2635,2648`). The server keeps the latest report and its receipt time (`services/api/src/routes/devices.ts:530-531,716,1511-1513`; `services/api/prisma/schema.prisma:499-500`). The parent sees it on the Phone setup screen. |
| The app's build on every request (`X-OSRA-Client` header) | `apps/child-android/app/src/main/java/com/familyshield/agent/network/ClientHeader.kt:18-34`; added at `apps/child-android/app/src/main/java/com/familyshield/agent/di/NetworkModule.kt:56-64`; stored when it changes (`services/api/src/middleware/clientHeader.ts:84-99`; `services/api/prisma/schema.prisma:506-509,1207`) |
| Tamper alerts (Accessibility switched off, overlay revoked, VPN in use, and similar) | `apps/child-android/app/src/main/java/com/familyshield/agent/receivers/AccessibilityOffReceiver.kt:113-121`; `apps/child-android/app/src/main/java/com/familyshield/agent/services/LocationService.kt:793-855` |
| A flag that OSRA's data was cleared on the phone, sent at pairing | `apps/child-android/app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt:2644` |

Model and OS version were under "Device or other IDs" in the 29 October draft. They are not identifiers, so
they move here with the capability report. Karim confirmed Diagnostics on 2026-11-11.

### 3.2 Ephemeral processing

- **Unflagged** chat text is processed and dropped without storage (`services/api/src/routes/social.ts:502-507`).
- **Flagged** text is stored, so the type cannot be declared "ephemeral" as a whole.

## 4. Parent app

The parent app *reads* the child's data from the server. Google counts only what an app sends off the device,
so the child's data types are declared on the child agent's form.

| Data type | Collected | Shared | Purpose | Optional? | Evidence |
|---|---|---|---|---|---|
| **Location (approximate/precise)** | **Yes** (Karim, 2026-11-11) | No | App functionality (geofence alerts) | Optional: only when the parent adds a place | The app uploads the **geofence points the parent places**, such as home or school (`services/api/src/routes/location.ts:447`). It never reads the parent's own device location: no location permission (`apps/parent-app/android/app/src/main/AndroidManifest.xml:4-7`). Declared anyway, so a reviewer sees nothing left unsaid. |
| **Personal info: Name** | Yes | No | Account management, app functionality | Required | Parent display name and family name (`services/api/src/routes/auth.ts:95-102`); child display name (`services/api/src/routes/family.ts:52`) |
| **Personal info: Email address** | Yes | No | Account management, developer communications (digest, reset) | Required | `services/api/src/routes/auth.ts:96`; invitee emails (`services/api/src/routes/invites.ts:127-142`); extra digest recipients (`services/api/src/routes/digests.ts:24-25`) |
| **Personal info: User IDs** | Yes | No | Account management | Required | Server account ids and tokens (`services/api/src/routes/auth.ts:324-327`) |
| **Personal info: Other** | Yes | No | App functionality (age-aware rules), legal (consent record) | Required | Child's date of birth (`services/api/src/routes/family.ts:54`), used for the age rules and to end protection on the 18th birthday; the age group on the day of consent; consent method, jurisdiction and dates (`services/api/src/routes/family.ts:43-48`); family region and time zone (`services/api/src/routes/auth.ts:102-104`) |
| **Personal info: Phone number** | Yes | No | Account management, security | Optional (only when the parent verifies a phone number) | Parent phone verification screen (`apps/parent-app/lib/features/settings/phone_verify_screen.dart:93`, `apps/parent-app/lib/api/phone_mfa_api.dart:122-127`). The server keeps the verified number on `Parent.phoneNumber` (`services/api/src/routes/auth.ts:2273,2304`, `services/api/prisma/schema.prisma:151`) until changed or account deletion (`services/api/src/lib/accountDeletion.ts:82,92,103,117`). |
| **Personal info: Address, race, religion, sexual orientation, politics** | No | — | — | — | — |
| **Financial info** | No | — | — | — | The consent method "credit card" is a label the parent picks. No card data is collected and no route checks it (`services/api/src/routes/family.ts:41-44`). Changes with the first build that sells the plan. |
| **Messages, Photos, Audio, Files, Calendar, Contacts** | No | — | — | — | No such permission (`apps/parent-app/android/app/src/main/AndroidManifest.xml:4-7`). The optional `avatarUrl` field is not sent by any parent screen (`apps/parent-app/lib/api/models.dart:187`). |
| **App activity: Other user-generated content** | Yes | No | App functionality | Required | Rules, place names, commands, consent declarations (parent-app calls to `/v1/rules`, `/v1/location/geofences`, `/v1/devices/:id/command`) |
| **App activity: App interactions** | Yes | No | App functionality, analytics (Google Maps SDK) | Required (the map part only when the parent opens the map screen) | No OSRA analytics SDK (`apps/parent-app/pubspec.yaml:7-23`), but the Google Maps Android SDK collects map movements when camera functions are used (`apps/parent-app/lib/features/map/family_map_screen.dart:648`; https://developers.google.com/maps/documentation/android-sdk/play-data-disclosure). Also, once `SUMMARY_SKIPS_SEEN_LINES_ENABLED` is on (it is off on every server until legal version 4 is signed), and this makes the row required: which flagged messages were on the parent's screen in an alert's details (`apps/parent-app/lib/features/alerts/seen_lines.dart`), so that this parent gets no summary for them. App functionality only, never shown to another parent. Two records with two lifetimes (ADR-0088): the mark on a message is deleted after two days by the nightly run; the note that a parent's summary was skipped names only the parent, the alert and the delivery, and is deleted with the alert, after up to a year. |
| **App activity: Other actions** | Yes | No | App functionality | Optional: only when a parent marks a flagged message | A parent can mark a flagged message **Concerning** or **Not concerning**, and take the mark back (`apps/parent-app/lib/providers/social_vote_provider.dart:259-267`). The server stores the choice, who made it, when, how often it changed, and the category and AI model version of that message (`services/api/src/routes/social.ts:950-993`; `SocialEventFeedback`, `services/api/prisma/schema.prisma:920-940`). The other parents of the family see it with the parent's name. It is deleted with the message record after 90 days, or with the parent's account. "Not concerning" also stops alerts for the same wording from that sender for seven days (`services/api/src/lib/senderMute.ts:28,164`). A copy for training the AI is made only with the parent's separate consent for that (`services/api/src/lib/trainingFeedback.ts:8-32`). |
| **App activity: In-app search history** | No | — | — | — | No analytics or search-history upload in the parent app. |
| **Web browsing** | No | — | — | — | — |
| **App info and performance: Diagnostics** | Yes | No | App functionality (update/compatibility check, consent record, Google Maps SDK), analytics (Google Maps SDK) | Required | No OSRA crash or analytics SDK. Every request carries `X-OSRA-Client: parent-app/<version>+<build> (<platform>)` (`apps/parent-app/lib/api/client_identity.dart:25-39`), and push registration sends `platform` and optional `appVersion` (`apps/parent-app/lib/api/push_api.dart:73-77`, `services/api/src/routes/me.ts:50-54,113-114`). Kept on `ParentPushToken` (`clientApp`, `clientVersion`, `clientBuild`, `clientFlavour`, `platform`, `appVersion`; `services/api/src/middleware/clientHeader.ts:100-106`, `services/api/prisma/schema.prisma:320-329`) until logout (`DELETE /v1/me/push-token`, `services/api/src/routes/me.ts:189`), token prune/revoke, or account deletion (`services/api/src/lib/accountDeletion.ts:83,104`); `clientVersion` also on `ParentConsentEvent` (`services/api/src/routes/auth.ts:383,413`, `services/api/src/routes/me.ts:279,299,312`, `services/api/prisma/schema.prisma:1165`) until account deletion (`accountDeletion.ts:114`). Parsed `clientApp`/`clientBuild` at `debug` log level (`clientHeader.ts:64`) and daily aggregate census counts (`services/api/src/jobs/clientVersionCensus.ts:27-28`) stay in CloudWatch API logs for **90 days in production** (14 days in staging; `infra/terraform/base/logs.tf:6-7`, `infra/terraform/base/tests/environments.tftest.hcl:87,208`). Google Maps Android SDK also sends device information and diagnostics (`family_map_screen.dart:648`; https://developers.google.com/maps/documentation/android-sdk/play-data-disclosure). |
| **App info and performance: Crash logs** | Yes | No | Analytics, app functionality (Google Maps SDK) | Optional (when the parent opens the map screen) | Google Maps Android SDK sends stack traces and crash figures (`apps/parent-app/lib/features/map/family_map_screen.dart:648`; https://developers.google.com/maps/documentation/android-sdk/play-data-disclosure). |
| **Device or other IDs** | Yes | No | App functionality (push, Google Maps SDK), analytics (Google Maps SDK) | Required (Firebase Messaging / Installations auto-init on signed Play builds; OSRA's own push-token upload and Google Maps SDK identifiers remain optional) | Signed Play builds require `google-services.json` with no Firebase auto-init override (`apps/parent-app/android/app/build.gradle.kts:68-81`), and `FcmPushTokenSource` initializes Firebase before checking notification permission (`apps/parent-app/lib/push/fcm_push_token_source.dart:65-88`), so Firebase Messaging / Installations can collect a per-installation ID at startup (https://firebase.google.com/docs/android/play-data-disclosure). OSRA's own FCM token upload to `POST /v1/me/push-token` stops on notification-permission denial (`apps/parent-app/lib/push/push_registration.dart:106-113,135-144`; `apps/parent-app/lib/api/push_api.dart:67-77`; `services/api/src/routes/me.ts:109`). Google Maps Android SDK sends IP address and its own identifier only when opening the map screen (`apps/parent-app/lib/features/map/family_map_screen.dart:648`; https://developers.google.com/maps/documentation/android-sdk/play-data-disclosure). |
| **Health** | No | — | — | — | — |

## 5. Retention the code enforces

A nightly job deletes old rows (`services/api/src/jobs/usageRollup.ts:46-59,99`; `services/api/src/lib/usageModel.ts:1277-1365`).
The numbers are the code's defaults. The repository sets no override for production, so check the deployed
environment before quoting them.

| Data | Kept | Evidence |
|---|---|---|
| Location history | **30 days.** An override may lower it to 7 days, and it can never exceed the general window. | `services/api/src/lib/usageModel.ts:66-71,1283,1315,1334-1347`; `services/api/.env.example:38-39,49` |
| Flagged chat excerpts, search events, activity events | 90 days | `services/api/src/lib/usageModel.ts:49-57,1278,1303,1310`; `services/api/src/routes/content.ts:374-377,394-426`; `services/api/.env.example:48` |
| Daily app-usage totals | 365 days | `services/api/src/lib/usageModel.ts:87-90,1284,1316-1317`; `services/api/.env.example:54` |
| Installed-app list, capability report | Replaced by each new report; deleted when the phone is unpaired or the child is erased | `services/api/src/routes/devices.ts:976,1511-1513`; `services/api/prisma/schema.prisma:484,499-500`; `services/api/src/lib/usageModel.ts:1373,1423` |
| Alerts | App, kind, level and time: up to **12 months** (decision 10 B). Without names after 90 days, see the next row | Deleted at the 365-day window in `applyRetention` (`services/api/src/lib/usageModel.ts:80-85,1285,1322-1329`); erased with the child at `:1425` |
| The sender's or chat's name or number in a message alert; the channel and title in an alert about a flagged video; the name of the service in a help or crisis service alert | **90 days** from the alert's last message, never longer (decision of 26 Dec 2026, ADR-0097). **In the code since #2380 and #2391, not on the live server yet:** it must run there before a build is uploaded | `services/api/src/lib/alertSenderNames.ts`; `services/api/src/lib/alertHelplineNames.ts`; `messageRetentionDays` in `services/api/src/lib/usageModel.ts` |
| Parent phone number, parent app version and platform | Phone number until changed or account deletion; push-token build/platform fields until logout, token prune/revoke, or account deletion; consent-event `clientVersion` until account deletion; CloudWatch API logs (debug build fields and daily aggregate census counts) **90 days in production** (14 days in staging) | `services/api/src/routes/auth.ts:2273,2304`; `services/api/src/middleware/clientHeader.ts:64,100-106`; `services/api/src/routes/me.ts:189,279`; `services/api/src/jobs/clientVersionCensus.ts:27-28`; `services/api/src/lib/accountDeletion.ts:82-83,92,103-104,114,117`; `infra/terraform/base/logs.tf:6-7` |
| Everything of a family | Until the account is deleted (§2.1) | — |

## 6. Decisions, and what is still owed

Karim's answers (2026-11-11) to the eight open items of the first version:

| # | Item | Answer | Still owed |
|---|---|---|---|
| 1 | Is delivering the child's data to the parent "sharing"? | **No** (decision 8) | — |
| 2 | The web deletion URL | **`https://osratech.com/delete-account`** (decision 5) | Today the page asks for an email to `support@osratech.com` and promises 30 days (English only); wiring the forward to the API page at `/v1/account/delete` and Arabic copy remain owed. |
| 3 | Parent app location | **Declare it** (card, 2026-11-11), §4 | — |
| 4 | Google SDK self-reporting | Checked for Firebase Messaging, ML Kit barcode, and Google Maps (reflected in §3 and §4); Parent app "Data shared" stays **No** (store builds will use only Google Maps before the first upload). | Play services location check. |
| 5 | Fallback DNS resolvers | **Keep Cloudflare and Google, name both in the privacy policy** (decision 12 B) | The privacy policy text |
| 6 | Message monitoring on by default | **The parent picks the apps during setup, all ticked** (decision 14) | The setup step and its consent text, #562 D |
| 7 | Alert retention | **12 months** (decision 10 B); the sender's or chat's name in a message alert only **90 days** (2026-12-26) | The retention window, #562 A; deleting the name, #2380, on the live server |
| 8 | Model, OS version and the capability report under "Diagnostics" | **Diagnostics** (card, 2026-11-11), §3.1 | — |

Other decisions that touch this form: the support address is `support@osratech.com`, the privacy policy is at
`https://osratech.com/privacy` (decision 5), and email goes through AWS SES instead of Resend (decision 11,
#562 C). Until #562 C lands, the email sender is Resend, which is also a service provider under §1.
