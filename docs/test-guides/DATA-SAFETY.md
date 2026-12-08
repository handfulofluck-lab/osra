# What the Play Data Safety form has to be told, and where each answer comes from

Play asks, per data type: **collected? shared? optional? encrypted in transit? deletable on request?** and what it
is used for. This page answers each one **from the code**, with the file and line the claim rests on, so the
person filling the form does not have to take anyone's word for it, and so a reviewer can check a row by opening
a file.

It is **input to the form, not the form**, and nobody has signed it. Where the code does not settle a question, the
row says so instead of guessing.

**Path shorthand.** `child/` is `apps/child-android/app/src/`, `api/` is `services/api/`, `infra/` is
`infra/terraform/env/`. Every line number is on `main` at `9ea45b12` (8 Dec 2026).

**Two flavours, two answers.** The child app ships as **Play** (`com.osratech.child`, on Google Play) and **Full**
(`com.osratech.child.full`, downloaded from the website, ADR-0039). The split is set in
`apps/child-android/app/build.gradle.kts:263-284`: Play has `CAPTURE_NOTIFICATIONS=false` and
`CAPTURE_CALL_SMS=false`, Full has both `true`. Full-only permissions live in `child/full/AndroidManifest.xml`; the
Play form answers only for the Play artefact. The columns below say which build collects each type.

**Switches that are OFF.** Several collections exist in the code behind a switch that is off by default and that
`scripts/check-production-taskdef.mjs:99-113` refuses in a production task definition. They are listed in §3 and
marked **OFF** in the rows. Today they are on only in staging (`infra/ecs.tf:82,85`).

## 1. What the child app sends

All traffic is HTTPS: the release build refuses cleartext (`child/main/res/xml/network_security_config.xml:4`),
which CI checks (`.github/workflows/child-android.yml:202-204`). The database volume is encrypted
(`infra/rds.tf:64`). Collection stops while the parent's consent is withdrawn: the server checks it on the scan,
search, activity and location routes (`api/src/routes/social.ts:344`, `api/src/routes/content.ts:160`,
`api/src/routes/devices.ts:1346`, `api/src/routes/location.ts:257`) and the agent checks it before reading
(`child/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt:742-750`).

Retention windows come from `api/src/lib/usageModel.ts`: raw rows 90 days (`:37-40`), location 30 days (`:49-54`),
alerts 365 days (`:63-68`), daily rollups 365 days (`:70-73`), deleted by the job at `:396-414`.

| Data type (Play's category) | Play | Full | Evidence | Kept as / retention |
|---|---|---|---|---|
| **Precise location** | **Yes**, when the parent grants it | Yes | `ACCESS_FINE_LOCATION` + `ACCESS_BACKGROUND_LOCATION` (`child/main/AndroidManifest.xml:33-34`); lat, lng, accuracy, time (`child/main/java/com/familyshield/agent/network/dto/PayloadDtos.kt:6-15`); stored at `api/src/routes/location.ts:276`. Purpose: where the child is, geofence alerts (`location.ts:111-168`) | `LocationPing` (`api/prisma/schema.prisma:737-748`), **30 days** |
| **Precise location in an SOS alert** | Yes, when the child presses SOS and a fix exists | Yes | five keys `lat`, `lng`, `accuracyM`, `takenAt`, `ageSeconds` in the alert's metadata (`child/main/java/com/familyshield/agent/sos/SosLocationPolicy.kt:5-20`, `api/src/lib/alertLocation.ts:1-24`) | `Alert.metadata` (`schema.prisma:777`), **365 days** |
| **App activity: app interactions** (screen time) | **Yes** | Yes | `PACKAGE_USAGE_STATS` (`child/main/AndroidManifest.xml:41`); per-app minutes, day total and unlock count in telemetry (`PayloadDtos.kt:25-34`). Purpose: limits, bedtime, the parent dashboard | `AppUsageDaily` (`schema.prisma:528-538`), **365 days**; the last telemetry body is cached in Redis for 24 h (`api/src/routes/devices.ts:1167`) |
| **App activity: installed apps** | **Yes** | Yes | launcher label, package id, system flag, "essential" flag and the launcher icon (`PayloadDtos.kt:105-123`). Purpose: the parent picks an app to limit by its name | `DeviceApp` (`schema.prisma:428-447`), replaced on every report; deleted with the device (`:443`) |
| **Messages: chat text read from the screen** (14 apps) | **Yes** | Yes | The accessibility service (in `src/main`, so in both builds) hands every window of a monitored app to `SocialCapture` (`AccessibilityMonitorService.kt:761-764`). The 14 apps are listed at `child/main/java/com/familyshield/agent/social/MonitoredApps.kt:15-18`. Visible text is read, phone numbers, emails and 4+ digit runs are replaced on the phone (`social/TextRedaction.kt:3-24`), and the text plus the contact name the app shows is sent to the server (`network/dto/SocialDtos.kt:13-25`). Per-app switch, **on by default** for a new child (`api/src/lib/defaultRules.ts:24-38`; agent default `data/RuleRepository.kt:410-416`). Purpose: concern detection | Every capture is scored (`api/src/routes/social.ts:183-203`); **only a flagged one is stored** (`social.ts:411-415`): the text, at most 240 characters (`social.ts:75`), AES-256-GCM encrypted (`social.ts:418`, `api/src/lib/snippetVault.ts:4-11`, `packages/crypto/src/index.ts:18-22`; `VAULT_KEY` required in production, `api/src/server.ts:66-67`). The contact name is a plain column (`schema.prisma:558`, written at `social.ts:424`). `SocialEvent`, **90 days** |
| **Messages: WhatsApp open-chat capture** | **Yes** | Yes | WhatsApp and WhatsApp Business queue every new visible bubble of the open chat (`social/SocialCapture.kt:17-26`). The chat's identity is an HMAC keyed with a random key that stays on the phone (`social/ConversationIdentity.kt:15-27`); when the sender cannot be confirmed the scan is sent with `contactUncertain` (`SocialDtos.kt:25`, `schema.prisma:575`) | Same as the row above |
| **Messages: text from notifications** | **No**: the Play manifest declares no listener (`child/full/AndroidManifest.xml:2-6`) | **Yes** | `BIND_NOTIFICATION_LISTENER_SERVICE` and `NotificationCaptureService` (`child/full/AndroidManifest.xml:10,29-37`); message notifications of monitored apps go to the same scan with source `notification` (`child/full/java/com/familyshield/agent/services/NotificationCaptureService.kt:32-38,139-170`) | Same as the chat-text row |
| **Messages: SMS** | **No** (`child/full/AndroidManifest.xml:11-17`) | **Yes** | `READ_SMS` (`full/AndroidManifest.xml:17`). Each new SMS (never older history, `child/full/java/com/familyshield/agent/comms/CommsLogger.kt:38-48`) is sent as an activity row with the number and the first 120 characters of the body (`CommsLogger.kt:612,949`; `child/main/java/com/familyshield/agent/comms/CommsPayloadPolicy.kt:25-28`). With the parent's `sms` switch on (on for a new child, `defaultRules.ts:37`) the body is also scanned (`CommsLogger.kt:594-607`; server check `social.ts:351`) | Activity row: `ActivityEvent.payload` JSON (`schema.prisma:514-522`, written at `devices.ts:1358-1366`); the 120-character preview is **not** encrypted by the app (only the database volume is). **90 days**. A flagged scan is stored as in the chat-text row |
| **Calls: call log** | **No** (`full/AndroidManifest.xml:11-17`) | **Yes** | `READ_CALL_LOG` (`full/AndroidManifest.xml:16`); number, duration, direction (`SocialDtos.kt:85-102`, `CommsPayloadPolicy.kt:17-24`) | `ActivityEvent`, **90 days** |
| **Calls: WhatsApp calls** | **No** | **Yes** | read from WhatsApp's call notifications: the caller name WhatsApp shows, direction and an approximate length; the notification body is never read (`NotificationCaptureService.kt:40-44,180-188`; `SocialDtos.kt:86-101`) | `ActivityEvent`, **90 days** |
| **Web browsing: searches** | **Yes** | Yes | the accessibility service reads YouTube searches (app field and `youtube.com/results`) and searches on nine web engines from a browser's address bar (`social/SearchCapture.kt:22-32`, called at `AccessibilityMonitorService.kt:768-772`); redacted on the phone (`social/SearchQueryPolicy.kt:72`); sent as engine + query (`SocialDtos.kt:111-116`). Switches `youtube` and `web_search`, on unless the parent turns them off (`api/src/routes/content.ts:104-113,161-171`) | Encrypted like messages (`content.ts:193`). **Every YouTube search** is stored (`content.ts:198-203`); other engines only when flagged (`content.ts:207-216`). `SocialEvent`, **90 days** |
| **Web browsing: site names (history)** | **OFF** | **OFF** | The DNS filter would send one host name per visit, never a path (`child/main/java/com/familyshield/agent/vpn/FilterVpnService.kt:539-552,600-606`), only while the server's `SITE_NAMES_ENABLED` is on (`api/src/lib/siteNames.ts:6-14`); the phone sends nothing while it is off (`vpn/SiteVisitGate.kt:34-44`) and the server drops anything sent (`api/src/lib/usageModel.ts:144-165,182-184`). Forbidden in production (`scripts/check-production-taskdef.mjs:101`) | If switched on: `WebVisit` (`schema.prisma:542-552`), host only, **90 days** at most (`siteNames.ts:85-91`) |
| **Web browsing: blocked-site attempts** | **Yes**, as a count | Yes | With site names off, a blocked attempt reaches the parent as an alert with **no host**, a coarse reason and one row per day (`FilterVpnService.kt:518-531`; server strips any host, `siteNames.ts:59-81`). With site names on, the alert would carry the host (`FilterVpnService.kt:522-524`) | `Alert`, **365 days** |
| **Messages: 3 before / 3 after context around a flagged message** | **OFF** | **OFF** | Release APKs are built with `SOCIAL_MESSAGE_CONTEXT_ENABLED=false` unless they point at staging (`apps/child-android/app/build.gradle.kts:142-145,230-241`); the server refuses the upload outside staging (`api/src/lib/socialMessageContext.ts:59-61`, `social.ts:589-591`); forbidden in production (`check-production-taskdef.mjs:113`) | If switched on: `SocialEvent.contextCipher`, encrypted (`schema.prisma:574`) |
| **Device or other IDs** | **Yes** | Yes | `Device` (`schema.prisma:337-422`): model and OS version (`:341-342`), FCM push token (`:379`), a SHA-256 hash of `ANDROID_ID` used to retire the old row when the same phone re-pairs (`:380-383`). Purpose: pairing, push wake, the parent's device list | Until the device is removed or the child is erased (`usageModel.ts:497,509`) |
| **App info and performance: crash logs** | **No** | No | No crash reporter in the app's dependencies (`apps/child-android/app/build.gradle.kts:378-415`) or the parent app's (`apps/parent-app/pubspec.yaml:7-28`) | — |
| **App info and performance: diagnostics** | **Yes** | Yes | battery %, boot time and boot count, location-grant state, applied rules version, capability report (`PayloadDtos.kt:34-72`); app version, build and flavour from the `X-OSRA-Client` header (`schema.prisma:407-412`). Purpose: device health, restart and tamper detection | `Device` columns (`schema.prisma:348,373-378,397,405,409-412`), until the device is removed |
| **Photos and videos** | **No** | No | `CAMERA` is declared for the pairing QR code only (`child/main/AndroidManifest.xml:45-51`); the scanner uses `ImageAnalysis` with no capture or file write (`child/main/java/com/familyshield/agent/setup/PairQrScanActivity.kt:154-155`) | — |
| **Health, contacts, calendar, files, audio** | **No** | No | no permission for them in either manifest (`child/main/AndroidManifest.xml:32-51`, `child/full/AndroidManifest.xml:10-20`) | — |

**Where the text goes to be scored.** `analyzeWithAi` posts the text to `AI_ENGINE_URL` (`api/src/routes/social.ts:183-192`).
That service is ours (`services/ai-engine/app.py:39-40`) and loads its model from a local path
(`services/ai-engine/model.py:154-160`); this path calls no third-party model. Under the staging scope the route
takes a separate staging QA path instead (`api/src/routes/social.ts:369-373`).

## 2. What the parent app and the parent's account hold

The parent app (`apps/parent-app`) has its own Play listing and form. These rows are for it.

| Data type (Play's category) | Collected? | Evidence | Kept as / retention |
|---|---|---|---|
| **Email address** | **Yes**, required | `Parent.email` (`api/prisma/schema.prisma:102`). Purpose: sign-in, account mail, the deletion link | Life of the account |
| **Email verification** | **Yes** | at registration a single-use link is mailed (`api/src/routes/auth.ts:274-290`); the server keeps only a SHA-256 of the token (`schema.prisma:208-218`), valid 24 h (`api/src/lib/emailVerification.ts:5`), and the verified time (`schema.prisma:130`) | Token rows cascade with the parent |
| **Name** | **Yes** | `Parent.displayName` (`schema.prisma:104`); the child's display name and birth year, typed by the parent (`schema.prisma:297-298`) | Life of the account |
| **Phone number** | **Only if** the parent turns on phone-code 2FA | `Parent.phoneNumber` (`schema.prisma:113-117`); the SMS sender is configured only under `staging_sms_enabled` in the task definition (`infra/ecs.tf:93-97`) | Life of the account |
| **Device or other IDs: push token** | **Yes** | FCM/APNs token, platform, app version (`schema.prisma:274-292`), registered at `api/src/routes/me.ts:102` | Until the parent signs out or the account is deleted (cascade, `schema.prisma:289`) |
| **App activity: parent votes on flagged messages** | **Yes**, when the parent votes | `SocialEventFeedback`: verdict, the parent's name, model snapshot (`schema.prisma:599-619`), written at `api/src/routes/social.ts:754`, withdrawable at `:857` | Deleted with its `SocialEvent` (cascade, `schema.prisma:615`), so **90 days** |
| **AI learning feedback** (`TrainingFeedbackSample`) | **OFF** | A vote is copied with its encrypted message for model training only when the parent has granted `ai_improvement`, the child's consent is active and the child is not a US child under 13 (`api/src/lib/trainingFeedback.ts:8-21`; table `schema.prisma:626-658`). That consent can be offered only with `CONSENT_AI_IMPROVEMENT_VISIBLE=true` (`api/src/lib/consentCopy.ts:202-204`, `api/src/lib/parentConsent.ts:222-224`), which is forbidden in production (`scripts/check-production-taskdef.mjs:105`). The monthly export is off unless `TRAINING_BATCH_ENABLED=true` (`api/src/jobs/trainingFeedbackBatch.ts:59-61`) | If switched on: deleted when the vote, the consent, the child or the parent goes (`trainingFeedback.ts:18-20`) |
| **Crash logs** | **No** | `apps/parent-app/pubspec.yaml:7-28` lists `firebase_messaging` (`:20`) and no crash or analytics SDK | — |

## 3. The switches that are OFF, in one place

| Switch | What it would collect | Default | Production |
|---|---|---|---|
| `SITE_NAMES_ENABLED` | host names of sites visited, and the host in blocked-site alerts | off (`api/src/lib/siteNames.ts:12-14`) | refused (`scripts/check-production-taskdef.mjs:101`) |
| `SOCIAL_MESSAGE_CONTEXT_ENABLED` | 3 messages before and after a flagged one | off in the app (`apps/child-android/app/build.gradle.kts:145`) and the API (`api/src/lib/socialMessageContext.ts:59-61`) | refused (`check-production-taskdef.mjs:113`) |
| `CONSENT_AI_IMPROVEMENT_VISIBLE` | the AI-training opt-in, and with it `TrainingFeedbackSample` | off (`api/src/lib/consentCopy.ts:202-204`) | refused (`check-production-taskdef.mjs:105`) |
| `TRAINING_BATCH_ENABLED` | the monthly export of training samples | off (`api/src/jobs/trainingFeedbackBatch.ts:59-61`) | allowed, must be `true` or `false` (`check-production-taskdef.mjs:162-164`) |

## 4. The permissions Play scrutinises, and why the Play build is different

- **SMS and call log are Full only.** `child/full/AndroidManifest.xml:11-17` declares `READ_CALL_LOG` and `READ_SMS`
  with the reason beside them: Play's SMS/Call-Log policy has **no exception** for parental control, so the Play
  build must not request them, and its observer does not register (`build.gradle.kts:278-279`).
- **Notification access is Full only** (`child/full/AndroidManifest.xml:2-10`). The Play artefact has no listener,
  so it cannot receive a notification.
- **The accessibility service is in the Play build** (`child/main/AndroidManifest.xml:66-75`,
  `BIND_ACCESSIBILITY_SERVICE`). In both builds it does more than enforce limits: it reads chat text in the 14
  monitored apps and searches (`AccessibilityMonitorService.kt:761-772`). The service's own description string says
  only "OSRA monitors app usage to enforce your parent's screen-time rules"
  (`child/main/res/values/strings.xml:14`). Play requires a prominent in-app disclosure and, for monitoring apps, a
  justification video; whether the current disclosure covers chat and search reading is for the reviewer of this
  page to decide. The video is not made.

## 5. Deletion, consent and sharing

| Question Play asks | Answer | Evidence |
|---|---|---|
| Can a user request deletion? | **Yes**, without installing anything: a public page mails a 30-minute single-use link, the link asks for the password, and the erase runs | `api/src/routes/account.ts:23-42`; `AccountDeletionToken` (`api/prisma/schema.prisma:196-206`) |
| Does deletion remove the child's data? | It runs one function that lists every child-scoped table and Redis key | `eraseChildData()` (`api/src/lib/usageModel.ts:489-513`) |
| Is consent recorded? | Yes. Per child: method, jurisdiction, grant, expiry, revocation and a third-party-sharing flag. Per parent: each sign-up acceptance with wording version, locale, text hash and surface | `ConsentRecord` (`schema.prisma:861-875`); `ParentConsentEvent` (`schema.prisma:827-845`) |
| Is data shared with third parties? | The code sends nothing to an analytics or ad SDK. It uses service providers, which Play counts as "shared with service providers" and must be declared: email through AWS SES or Resend, whichever is configured; push through FCM and APNs; SMS codes through AWS; hosting on AWS | `api/src/lib/email/index.ts:179-196`; `api/src/lib/push/fcm.ts:172`, `api/src/lib/push/apns.ts:82`; `api/src/lib/sms/index.ts:17`; no analytics dependency in any `package.json` or in `apps/parent-app/pubspec.yaml` |
| Children's data (COPPA / GDPR-K)? | A parental-control tool: the **parent** consents and the child's device reports. The form has to say the data comes from a child's device under parental consent | `ConsentRecord` above; consent checks listed in §1 |

## 6. What this page does not settle

- **Whether our processors are named the way Play wants.** That is a legal wording question for the privacy policy.
- **The Full build's own answers.** It reads SMS, call log and notifications, so it needs its own declaration
  wherever it is distributed; §1 marks those rows.
- **Google SDK disclosures.** The child app links Google Play services location, Firebase Messaging and ML Kit
  barcode scanning (`apps/child-android/app/build.gradle.kts:387-388,402`); the parent app links Google Maps and
  geocoding (`apps/parent-app/pubspec.yaml:14,24`). What those SDKs send themselves is in Google's own SDK
  documentation, not in this repository.
- **Anything the code cannot show**: whether Play's reviewers accept the accessibility justification, the IARC
  answers, and the store listing's claims. Those are console decisions.

**Nobody has verified this page.** It was first written from `main` at `fdf92c19` on 2026-11-16 and refreshed
against `main` at `9ea45b12` on 2026-12-08. Whoever fills the form should check each row against the file named in
it before the form is submitted.
