# OSRA Kids on iPhone: Apple's privacy manifest

Apple wants a file in every app that says what the app collects and why it uses certain protected interfaces. Since
May 2024 App Store Connect refuses an upload that uses one of them without a reason
([Apple](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)).

- `apps/child-ios/App/PrivacyInfo.xcprivacy`: the app. It also names everything the four extensions send.
- `apps/child-ios/Extensions/PrivacyInfo.xcprivacy`: one file, copied into each of the four extensions, because Apple
  wants it in the bundle of every program that uses such an interface. It names only the interfaces.

The app links no package from anyone else, so there is no other file to check. The privacy answers in App Store Connect
are a separate step. Nothing here has been entered there.

## 1. What the app collects

"Collects" means that it leaves the phone. Every row is linked to the child's entry in the family, is not used for
tracking, and has the purpose App Functionality. Paths are in `apps/child-ios/Sources/FamilyShieldAgent/`.

| Apple's type | What it is in OSRA | Where |
|---|---|---|
| Precise location | Position, accuracy and time; the position in an SOS | `Location.swift`, `SosDelivery.swift` |
| Coarse location | The same while "Precise Location" is off on the phone | `PreciseLocation.swift` |
| User ID | The child's ID in the family, with each upload | `Location.swift`, `DeviceActivityMonitor.swift` |
| Device ID | The push token, and the ID this phone gets at pairing | `PushRegistration.swift`, `PairingClient.swift` |
| Emails or text messages | The message a child writes under "ask for help", and who gets it | `HelpRequest.swift` |
| Other user content | The phone's name if somebody types one at pairing; the names of the app groups | `PairingClient.swift`, `CapabilityReport.swift` |
| Product interaction | A tap on SOS or on the button of the block screen, with its time | `SosDelivery.swift`, `ShieldConfiguration.swift` |
| Other usage data | The parent PIN opened the phone, for how long, and too many wrong tries; what became of a command | `PinReports.swift`, `DeviceCommands.swift` |
| Other diagnostic data | App version, iPhone or iPad, iOS version, which permissions are on, how many apps are in a group | `CapabilityReport.swift`, `PairingClient.swift` |

**Left out on purpose**

- **Name:** the child's name comes from the server to the phone, never the other way.
- **Date of birth:** not on this phone at all (`privacy-labels-date-of-birth.md`).
- **Browsing history, messages from other apps, calls, contacts, photos, sound:** the app reads none of them. Apple's own
  filter blocks websites and does not tell us which ones.
- **Crash and performance data:** no such library is in the app.

## 2. The protected interfaces

| Interface | Reason | Why |
|---|---|---|
| `UserDefaults` | 1C8F.1, app and extensions | The app and its extensions share their settings in the app group |
| `UserDefaults` | CA92.1, app only | `SetupSteps.swift` keeps one setting in the app's own store: which pairing is still being set up |
| System start time | 35F9.1, app and extensions | `RingController.swift` measures how long a ring has lasted (`systemUptime`) |

- **Not used:** file times, free disk space, the list of keyboards.
- **Not on Apple's list, as far as we read it:** `clock_gettime_nsec_np` (waiting times of SOS, PIN and commands) and the
  system value `kern.boottime` (`RingBackend.swift`). Both stay on the phone; only elapsed times are sent. If Apple adds
  them, 35F9.1 fits the first one; the second one would need a new look.
- **`AppleLanguages`** is read in a debug build only, never in the one Apple gets.

## 3. What keeps it true

`apps/child-ios/scripts/check-app-bundle.py` runs on each full iPhone build. It fails if the app or an extension has no
such file, if the file is broken or says "tracking", or if the built program uses a protected interface that its file does
not name. It does not check the data rows of section 1: whoever makes the app send something new adds the row here, in
the file and in App Store Connect.

Before the first upload: make Xcode's privacy report from the archive and compare it with section 1.
