# ADR-0098 — The battery setting is a required setup step on every Android phone

- **Status:** proposed
- **Date:** 2026-12-26
- **Deciders:** Karim chose "Yes, on every phone" on 26 Dec 2026; Claude (lead) set the scope.
- **Supersedes:** in [ADR-0047](0047-server-owned-setup-window.md), the word "Battery" in point 2 ("remain recommended").
  Everything else there stays as it is.
- **Related:** [ADR-0087](0087-setup-notice-follows-the-permissions.md), #1636, #1707.

## Context

Android slows an app down in the background to save battery, unless a person allows it to run. Until now OSRA Kids required
that setting on Xiaomi, Redmi and POCO only, by a list of makers, and recommended it on all others.

Two things in Android's own code matter for a required step (Settings and SettingsLib, Android 9 to 15):

- **The one-tap question** (`ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`) closes at once, without a word, for an app
  without `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`. Google Play limits that permission, so our Play edition doesn't hold it
  and its button opened nothing on plain Android.
- **The list of apps** (`ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS`) shows an active device administrator as unrestricted
  and greys it out (`PowerAllowlistBackend.isDefaultActiveApp`), while `isIgnoringBatteryOptimizations` stays false.

## Decision

1. **Required on every Android phone, in both editions.** There is no list of makers any more. The phone, the server and
   the Parent app's setup page count the step the same way. The two-part step on Xiaomi phones stays as it is.
2. **The Play edition opens the phone's list**, and the app's own settings page if the list can't be opened. The Full
   edition keeps the one-tap question, with the list behind it.
   Android's list begins with the apps that are already allowed, so OSRA isn't on its first page. The step's page therefore
   says how to get there: "All apps", OSRA Kids, "Don't optimize", "Done", in Android's own words for each language. Samsung's
   list has a switch instead and gets its own sentence. At large text the sentence stands above the reason, and the maker's
   older hint is left out. A Xiaomi phone without the maker's own battery screen gets the sentence on the second part.
3. **The step comes before Device admin.** After Device admin the list no longer offers the switch. A setting that was given
   before stays.
4. **A phone without the switch gets through.** It is recognised by what its Android offers, never by its maker or model:
   - neither the one-tap question (where the edition may ask it) nor the list exists on the phone; or
   - the edition has only the list, and Device admin is already active on Android 9 or later.
   On such a phone the row isn't shown and the report says `battery: not_applicable`. The server and the Parent app then
   leave the step out. For every other required permission `not_applicable` still counts as missing. A failed look at the
   phone counts as "the switch exists".
5. **A phone that finished its setup isn't sent back into it.** Completion is never taken away. If the setting is off or gets
   lost, today's notice on the phone and today's alert (`battery_exemption_lost`) tell the parent. The notice from ADR-0087
   leaves the setting out, so one loss isn't told twice. OSRA Kids' home page shows "Finish setup", which leads to the step.
6. On a phone without any battery screen there is no such notice either: nobody could do what it asks.

## Reasoning

The step protects everything that has to happen in time: Lock, Ring, SOS and alerts. A list of makers is always out of date.
Asking Android what it offers isn't, and it can't be used to skip the step on a phone that has the switch.

## Alternatives considered

- **Let the parent skip the step when the switch can't be found.** Everybody could skip it then.
- **Ask to turn Device admin off, give the setting, and turn it on again.** This opens the protection for a moment and is a
  long way for a parent. The order in point 3 avoids it.
- **Ask for the permission in the Play edition.** Google allows it for few kinds of apps, and a refusal costs weeks.
- **Require it only from new app versions**, by build number. Only phones of our own team run older ones. There the parent
  gets the usual reminder after 30 minutes, and the row for the step is in the app.

## Consequences

- One more step on most phones: eight in the Play edition, nine in the Full edition.
- The app names both settings pages in its manifest's `<queries>`. Without them Android would hide the pages, and every phone
  would look like one without the switch. A row on the emulator checks this.
- If Device admin was turned on first in the Play edition, setup ends without the setting. The notice and the alert from point
  5 still come. To give the setting then, Device admin has to be off for a moment.
- A maker may change the list or the greyed-out rule. What a phone really shows is checked on a Redmi and a Galaxy S23.

## Evidence

`BatterySwitchPolicyTest`, `OnboardingPolicyTest`, `BatterySwitchInstrumentedTest`, `device-setup-policy.test.ts`,
`device-setup-one-notice-1208.test.ts`, `onboarding_test.dart`, probe row G32b. The rows on real phones are open.
