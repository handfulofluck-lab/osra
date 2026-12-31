# OSRA Parent on iPhone: Apple's privacy manifest

The file is `apps/parent-app/ios/Runner/PrivacyInfo.xcprivacy`. It names what **our own code** sends off the parent's
iPhone. Packages carry their own file, and
[Apple](https://developer.apple.com/documentation/bundleresources/describing-data-use-in-privacy-manifests) says ours
need not repeat them. The privacy answers in App Store Connect cover both together. Nothing here has been entered there.

## 1. What our own code collects

Every row is linked to the parent's account, is not used for tracking, and has the purpose App Functionality. The rows
follow the parent app's Google answers in `docs/store/play/data-safety.md` §4, where the evidence is.

| Apple's type | What it is in OSRA |
|---|---|
| Name | The parent's, the family's and the child's name |
| Email address | The parent's, invited people's, extra digest recipients |
| Phone number | Only when the parent verifies one |
| User ID | The account's ID |
| Device ID | The push token |
| Precise location | The places a parent sets, such as home or school, and the child's position sent to look up a place name (on an iPhone, Apple's own address service). The app never reads the parent's own position |
| Other user content | Rules, names of places, commands, consent declarations |
| Product interaction | Which flagged messages were on the screen. Off on every server until legal version 4 is signed |
| Other usage data | "Concerning" or "Not concerning" on a message |
| Other diagnostic data | The app's version and the platform, with each request |
| Other data types | The child's date of birth, consent details, region, time zone, language |

- **Buying is not in it.** The plan screen is switched off in this build. The change that switches it on for the iPhone
  must add `NSPrivacyCollectedDataTypePurchaseHistory`.
- **Interfaces that need a reason: none in our own code.** The Swift files in `ios/Runner` use neither `UserDefaults`,
  file times, start time, free space nor the active keyboards. Settings are saved through `shared_preferences`, which
  declares it itself.

## 2. The packages

Read in the versions pinned in `pubspec.lock` on 31 December 2026.

| Package | Own file | What it declares |
|---|---|---|
| firebase_messaging 15.1.0 | Yes | `UserDefaults` CA92.1 |
| flutter_local_notifications 21.0.0 | Yes | `UserDefaults` CA92.1 |
| shared_preferences_foundation 2.5.7 | Yes | `UserDefaults` 1C8F.1 |
| google_maps_flutter_ios 2.18.6 | Yes | Crash data, device ID, performance data, product interaction, user ID (linked); disk space 85F4.1, file times C617.1, start time 35F9.1, `UserDefaults` 1C8F.1 |
| flutter_secure_storage 9.2.4, geocoding_darwin 1.0.3, in_app_purchase_storekit 0.4.17+1, local_auth_darwin 2.0.5, package_info_plus 9.0.1, url_launcher_ios 6.4.2 | Yes | Nothing |
| firebase_core 3.4.0 | **No** | Its iPhone code uses none of the interfaces that need a reason. Google's Firebase libraries under it carry their own |
| path_provider_foundation 2.6.0, with objective_c | **No** | The same: none of those interfaces found |

The build check "The built app carries its privacy manifest" prints every file that is really in the app, and each
embedded library without one. Google's own map and Firebase libraries are seen only there.

## 3. Before each upload

1. In Xcode, make the archive's privacy report and compare it with §1 and §2.
2. The answers in App Store Connect must name everything in that report.
3. A new package, or new data sent by the app: change this page and the file in the same pull request.
