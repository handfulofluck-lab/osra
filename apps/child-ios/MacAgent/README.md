# OSRA Agent for the Mac (roadmap 5.9, build steps ii to iv)

The Mac's background agent: a launch daemon that runs as root with no window, and the OSRA menu with the child's SOS. It **pairs** with the server,
**syncs the child's rules** and **sends heartbeats**. The web filter (step iii) is a separate system extension,
built here but not yet run on a signed Mac; app blocking is in step (iv) of [ADR-0036](../../../docs/adr/0036-macos-child-agent-on-macos-27.md).
Issues #775 and #988.

## Where the code is, and why

| Path | What |
|---|---|
| `Package.swift` | Its own Swift package, nested in the shared package's folder. It depends on the package above (`..`) and copies nothing from it |
| `Sources/OSRAMacAgentCore/` | Everything testable: the cycle (`AgentLoop`), the System keychain store, the secret proof, the heartbeat, the capability report, the child-account check, the commands |
| `Sources/OSRAMacAgentFilter/` | The web filter's decisions: the rules, a connection's name, the policy file, the liveness file. No Network Extension, so all of it is unit-tested |
| `Sources/OSRAMacAgentFilterProvider/`, `SystemExtension/`, `FilterExtension/` | The system extension: the class macOS calls, its entry point, its Info.plist and entitlements |
| `Sources/OSRAMacMenu/` | The OSRA menu: the SOS panel, the pairing window, its words in seven languages, the line to the daemon |
| `Sources/OSRAMacMenuLink/` | What the menu and the daemon say to each other, and nothing else |
| `Host/`, `project.yml` | The app that carries the extension, turns the filter on and shows the menu, and the Xcode project that assembles it |
| `Sources/osra-agent/` | The binary, one line: it hands its arguments to `AgentCLI` |
| `Tests/OSRAMacAgentCoreTests/` | Unit tests; each names the fault that would break it |
| `launchd/com.osratech.agent.plist` | The launch daemon: `RunAtLoad`, `KeepAlive` |
| `scripts/install-dev.sh`, `scripts/uninstall-dev.sh` | The **test bed's** installer |
| `scripts/build-installer.sh`, `scripts/check-installer.sh`, `installer/` | The installer for families: how it is built, what must be in it, what it runs (below) |

It is a nested package rather than a target of the shared one so that the iPhone builds never compile a
macOS-only program, and it sits under `apps/child-ios/` so the existing CI path filter covers it unchanged.
`apps/agent-macos/` (the never-built .NET scaffold) is retired by ADR-0036 decision 2; removing it is its own
change.

From the shared package it uses, unchanged: `PairingClient` (claim, wait for the parent's Allow),
`InternalSigner` (HMAC, ADR-0014), `AgentIdentityStore` with its `SecretStore` slot, `RuleSyncClient` /
`RuleSyncer` / `RuleStore`, `CommandClient` / `CommandDrainer`, and `DeviceRevocation`. The one change to the
shared package is additive: `PairingClient.claim` takes a `ClaimDevice` (default: the iPhone, as before), so
the Mac can say `platform: "macos"` and send its capability report with the claim.

## What it does

- **Server.** Chosen when the build is made (`MacAgentServer`): staging, or `https://api.osratech.com` in an
  installer built with `SERVER=production`. Pairing has no server field and no server option (ADR-0041 D5);
  nothing on the Mac can point the daemon elsewhere. `osra-agent version` says which one a build has.
- **Pairing.** `osra-agent pair` takes the 6-digit code, claims it, waits for the parent's Allow, then
  **proves the HMAC secret** before it stores anything or says `paired` (below).
- **Secrets.** The device token and the HMAC secret are in the **System keychain**, stored by the daemon's
  own binary as root. Another program has to ask for them, and that needs an administrator's password. The
  ids and the synced rules are in root's preferences (`/var/root/Library/Preferences`), which a standard user
  cannot read either.
- **The cycle** (`AgentLoop`): every 60 s it polls the command queue, the server's interval for a device it
  cannot wake by push. A rule change in the parent app queues `rules_updated`, which the shared drainer
  answers with a rule sync, so a change arrives within one poll. Commands the Mac cannot run are acknowledged
  `failed: not_supported`, never left silent. At start and every 15 minutes it also syncs the rules and sends
  a heartbeat (`POST /v1/devices/:id/telemetry` with the capability report), which is what shows the Mac as
  online in the parent app.
- **Honest report.** Every feature planned for the Mac is reported `unavailable`, except `web_filter`, which
  is `degraded` while the filter runs (below), and `child_account_admin` (next point). A feature says more only when its
  own test-Mac rows below have passed: then its name goes into `provenFeatures` in `MacCapabilityReport.swift`, in a pull
  request that links the result. No "applied rules version" is sent.
- **Child account.** `pair --child-user <account>` checks whether that macOS account is an administrator
  (ADR-0036 rule 4) and prints `warning: child_account_admin`; the daemon logs `child_account=…`. The claim
  and every heartbeat report it as `child_account_admin` (#663), and the parent app then shows its warning. Without
  `--child-user` nothing is reported.
- **Log.** Subsystem `com.osratech.agent`. Lines are fixed words and numbers only (state, HTTP status, rules
  version, counts): no ids, names, codes, tokens or rule contents.

### The secret proof

`#775`: "a wrong HMAC key must be refused by the server and the daemon must not report paired". No call the
daemon makes in this step is signed (rule sync, the poll and the heartbeat use the device token), so a wrong
secret would go unnoticed until the first alert. `SecretProof` therefore sends one request signed with the
secret and no token to `POST /v1/location/ping` **with no pings**: that route checks a device's signature
first and reads the body second. `401` means the signature was refused (`invalid_signature` for a wrong key);
`400` means it was accepted and the empty batch refused; nothing is stored either way. Pairing stores the
identity only after `accepted`. The daemon repeats the proof at every start and for every new pairing, and
while it is refused it sends nothing as the device: no poll, no heartbeat, so the parent sees the Mac go
offline. If the reason is one that a removal can cause (the server knows no such device), it asks the rules route every five minutes whether the Mac was removed: a
removal is confirmed twice before the device lets go (#690).

A Mac without a pairing also ends its web filter and its internet pause, however the pairing ended: removed by the
parent, found at start, or `unpair`. A failure is tried again on every cycle and at the next start.

## Commands (all but `version` need root)

```
osra-agent run                      the daemon (launchd starts it)
osra-agent pair [<code>] [--child-user <account>] [--device-name <name>]
osra-agent status                   paired | not_paired | secret_refused …, rules version, last sync
osra-agent unpair                   clears this Mac's side only, with the filter's rules
osra-agent version
```

With no code on the command line, `pair` reads it from standard input. The words these print are for the
test bed and the installer, not for families: this step has no screen and no translated text.

## The web filter (#988)

The daemon writes the family's web rules, and the helplines that are never blocked (#1811), to
`/Library/Application Support/OSRA/filter-policy.json` (root, `0600`). The extension reads that file, never the
server. For each outgoing connection it finds the site's name (from macOS, or from the connection's first bytes)
and allows or drops it. Without a policy file it allows everything.

The extension writes `filter-status.json` once a minute: that it runs, and **which policy version it holds**.
The daemon reports from that, never from its own copy of the policy:

| `web_filter` | When |
|---|---|
| `unavailable` | the extension is not running, or its file is older than 5 minutes |
| `degraded` | it runs. This is the best any build can say until the signed row below has passed |
| `ready` | not reported by any build yet (`FilterStatus.coverageProven`) |

Known limits: SafeSearch cannot be enforced by a content filter (it cannot redirect); blocked categories need the
blocklist pack; a connection opened while the family had no web rule at all has no recorded name, so the first rule
does not end it.

### Pause internet (#990)

`pause_internet` writes the pause into the same policy file. The extension looks at the file every two seconds, ends
the open connections the new policy forbids, and then says which version it holds. Only then is the command
acknowledged. Without that answer the command stays unacknowledged ("waiting" for the parent), the request is kept
in `pause-state.json`, and it takes effect when the filter is back. A Mac with no filter answers
`filter_not_installed`.

During a pause these stay reachable: OSRA's server (for Resume), the helplines, address look-ups (DNS, DHCP) and the
home network. A pause ends by itself after 24 hours, the iPhone's rule; the extension checks this too, so it holds
even if the daemon has died. A Mac removed from the family is released at once: no pause, no blocked sites.

`pause_internet` is still reported `unavailable` until the signed row below passes.

**Signing** needs two Developer ID profiles, both with Network Extensions: `com.osratech.agent.filter` and
`com.osratech.agent.host` (which also needs System Extension). `scripts/build-filter-extension.sh` builds, embeds
the profiles and signs. `scripts/check-filter-bundle.sh` checks the shape of the result; CI runs it unsigned.

### Test-Mac row (signed build)

| Do | Expect |
|---|---|
| Notarise, copy to `/Applications`, run `…/OSRAMacHost activate`, allow both prompts | `result: extension_active`, `result: filter_on`; `status` prints `filter: on` |
| `log stream --predicate 'subsystem == "com.osratech.agent"' --level info` | `event=filter_started`, `event=policy_applied version=N`; no `policy_unreadable` or `liveness_write_failed` |
| Block a site in the parent app, open it in Safari, Chrome, Firefox and Edge | it does not load; other sites do; a listed helpline still opens |
| Play a video, then pause the internet in the parent app | the video stops within about a minute (one poll); `event=pause_applied`; new pages do not load in any browser; a helpline does |
| Resume | pages load again; `event=resume_applied` |
| Restart the Mac during a pause | still paused, and Resume still works |
| Damage the policy file (`echo x \| sudo tee "/Library/Application Support/OSRA/filter-policy.json"`), then remove the Mac in the parent app | within about ten minutes `state=not_paired`, and the blocked site opens again |
| With no pause: a video call, a large download, a copy to a network drive | all work at normal speed (every internet connection now stays under the filter) |
| Read the next heartbeat in the parent app | web filter `degraded` |
| Run `OSRAMacHost deactivate` | `result: extension_removed`; within 5 minutes `web_filter` is `unavailable` |

## SOS (#2032)

Opened without a command, `OSRAMacHost` is the OSRA menu in the menu bar. The menu only draws. **The daemon owns the
SOS** (`SosDesk`): it counts down, sends and keeps trying, so an SOS also goes out when the menu is closed or crashes,
the child logs out or the Mac restarts.

| The child reads | When |
|---|---|
| Sending SOS in 5… | the five seconds in which Cancel stops it |
| Sending SOS… | until the first answer, 10 seconds at most |
| Sending SOS… with Cancel | the daemon doesn't answer yet, for example during an update. The menu asks for 20 seconds; if it is started again in that time, the new menu goes on asking. Then "Alert not sent", and after those words this press is never sent on its own |
| Alert sent | only after the server confirmed that it stored the alert |
| Not sent yet | no answer; the daemon tries for 24 hours (#1507), and at once when the connection returns |
| Alert not sent | at once when the server refuses, when the Mac has no family or the daemon does not answer; and after 24 hours |

- Every try carries the same key, so the server stores one alert. A press within 60 seconds of one that is waiting
  or sent changes nothing; later it is a second alert.
- `sos-pending.json` (root, `0600`) holds what is on its way, and goes when nothing is. No position: the Mac agent has
  no location service.
- The menu asks over XPC (`com.osratech.agent.sos`). A signed daemon answers only the OSRA app of its own team. The
  daemon takes the account from macOS, so one account never sees another's SOS.
- An internet pause does not stop an SOS: OSRA's server stays reachable, and the daemon never asks the rules first.

| Test-Mac row | Expect |
|---|---|
| Open the app as the child, press SOS, wait | countdown, "Sending SOS…", "Alert sent"; one alert in the parent app |
| Press SOS, then Cancel; again with Escape | nothing arrives |
| Press SOS, then hit Return, Space and SOS during the countdown | the countdown goes on; one alert arrives |
| Press SOS and end the app during the countdown | the alert arrives |
| Wi-Fi off, press SOS, restart the Mac, Wi-Fi on | "Not sent yet", the warning icon in the menu bar after the restart, then "Alert sent"; one alert |
| Pause the internet, then press SOS | "Alert sent" |
| As the child: `cat "/Library/Application Support/OSRA/sos-pending.json"` | refused |
| Signed build: `log show` after the start | `event=sos_listening peer_check=on` |

## The pairing window (#628)

On a Mac that belongs to no family the OSRA menu opens a window: the 6-digit code from the parent app and the child's
account on this Mac. The daemon claims the code, waits for the parent's Allow, and proves the secret before it says
"Paired" (above, "The secret proof").

- It proposes the standard account that is on the screen, or the only one there is. An administrator can be chosen; the
  window then says what that means.
- On a Mac that surely belongs to no family the menu shows "Pair this device" and advice for a child in danger, and no
  SOS, which nobody would get. Surely: no ids of a pairing, and the keychain answered that it holds no secret of one.
  In every doubt, and while an SOS is under way, the SOS is there; after the pairing it is back within two seconds.
- The daemon never pairs a Mac that is paired. Pairing it with another family needs the parent app, or `unpair` as root.
- After the pairing the menu leaves every account but the child's.
- There is no parent PIN: nothing in the menu is the parent's. The parent holds the administrator's password.

| Do on a signed build | Expect |
|---|---|
| Install in the parent's account | the window opens; the child's account is chosen |
| Enter the code, press the button, tap Allow | "Waiting…", then "Paired" and where to set the rules; the menu leaves the parent's account within half a minute after the window is closed |
| Open the menu before the pairing, and again after it without a new start | first "Pair this device" with the advice and no SOS, then "Send SOS to my parents" |
| Log in as the child | the OSRA menu is there and no window opens |
| Tap Deny instead; use an old code; turn the network off | each says its own reason and takes a new code |
| Remove the Mac in the parent app | at the next start of the menu the window is back |
| Turn on "Keyboard navigation" and press Tab through the window | the code, the names and the button take their turn; the button shows a ring; Return and Space press it |
| The same with VoiceOver | the button is read as a button, and as dimmed while the code is missing |

## Lock and bedtime (#628)

The daemon decides, and the OSRA menu in the child's session covers every display. Every two seconds the menu says what
its windows really show and hears what they should. **Lock is acknowledged only after that report**; with nobody logged
in it stays "waiting" for the parent and takes effect when the child logs in.

- Only the child's account is covered: the one named at pairing, or every standard account. A parent's is never. On a
  Mac with more than one standard account, always name the child's at pairing, so "locked" means the child's screen.
- The SOS is on the lock screen too.
- A Lock ends with the parent's Unlock, or by itself after 24 hours (the iPhone's rule). A restart does not lift it. If
  the clock was ahead when the Lock came, the 24 hours start when the clock is put right. A Mac removed from the family
  is released.
- If the daemon is silent for 10 minutes, the menu uncovers the screen: a fault of ours must not shut a child out.
- There is no parent PIN on the Mac yet, so Unlock comes only from the parent app.
- School hours and routines do not lock the Mac, because it may be needed for school.
- Still reported `unavailable` until the signed rows below pass.

| Test-Mac row | Expect |
|---|---|
| Lock in the parent app, child logged in | covered within about a minute (one poll); `event=lock_applied`; the parent reads "locked" |
| While locked: Cmd-Tab, Cmd-Space, Mission Control, Cmd-Q, Force Quit, a full-screen app, a second display | nothing gets in front of it |
| While locked: press SOS, then Escape; press SOS again and wait | cancelled; then "Alert sent" |
| Restart while locked | covered again after the child logs in |
| Unlock | uncovered; `event=unlock_applied` |
| Lock with nobody logged in | the parent reads "waiting"; covered at login |
| Log in as the parent while locked | not covered |
| Bedtime a few minutes ahead | covered with the end time; uncovered at the end |

## Blocked apps (#628)

The daemon looks at the child's running programs every two seconds and ends the ones the parent blocked, or that a
running routine blocks. It recognises an app by its bundle identifier and by the identifier it was signed with.
A program is recognised again when it changes. The menu tells the child which app and why.

- When a routine closes several apps, each gets its own window and its own time to save.
- An app opened while it is blocked closes at once. One that was already open is asked to quit and gets 20 seconds, so
  the child can save their work. The window that says so is at the top of the screen, clear of the app's own "Save?"
  question, and stays until the app has closed.
- Parts of macOS (the Finder, the Dock, the login window) and OSRA are never closed. What people installed in `/usr/local` is not macOS. "Always allowed" wins over a block.
- A routine that lists only *allowed* apps closes nothing on the Mac: that list may name phone apps alone.
- Not yet: the daily limit for the whole computer, school hours and blocked categories.
- The parent's list of apps is sent after a rule sync when it changed, and once a day: identifier, name, icon. Never
  what was opened, or when. The log never holds an app's name.
- Still reported `unavailable` until the signed rows below pass.

| Test-Mac row | Expect |
|---|---|
| Open the Mac's apps in the parent app | the Mac's apps with their icons |
| Block Chess, open it as the child | closes within about two seconds; the child reads why; `event=app_blocked was_open=false` |
| Write a line in TextEdit, then block TextEdit | it asks to save, and OSRA's window doesn't cover the question; closed after 20 seconds at the latest, then the window goes |
| Open the blocked app as the parent | stays open |
| Unblock it | opens again |

## The menu starts by itself (#628)

macOS starts the OSRA menu when somebody logs in and again when it ends
(`/Library/LaunchAgents/com.osratech.agent.menu.plist`, which only an administrator can change). The daemon listens for
it while the child's account is on the screen, starts it anew when it stops answering, and tells the parent app when it
does not come back.

In an account that is clearly not the child's, the menu stays away, so nobody sends an SOS there in the child's name. When
no child's account was named, or the daemon doesn't answer, it is shown.

| Test-Mac row | Expect |
|---|---|
| Restart, log in as the child | the OSRA menu is there without opening the app |
| Log in as the parent, child's account named at pairing | no OSRA menu; the process `OSRAMacHost` waits |
| The same without a named account | the menu is there |
| End the app `OSRAMacHost` | the menu is back within 10 seconds |
| Close the lid for ten minutes, open it | the same menu, not a new one; no `event=menu_started` in the log |

## When the lock screen can't be shown (#628)

During a Lock or a bedtime the daemon adds up the time in which the child's screen isn't covered. At two minutes the
parent gets one alert for that Lock or bedtime ("The lock screen isn't showing"), and the report to the parent says so
until it ends. The alert also covers short returns and a restart, and without internet it waits and is sent once.
It carries how long it waited, sleep included. From ten minutes on, the parent reads when it was instead of "right now";
after a restart of the Mac nobody knows that for certain, so the alert says no time.

| Test-Mac row | Expect |
|---|---|
| The menu held back for two minutes during a Lock with the Wi-Fi off, then Wi-Fi on after 15 minutes | one alert, with the time at which the two minutes were up |
| The same, with a restart of the Mac before Wi-Fi on | one alert, without a time |
| Lock for five minutes on a Mac that works | no alert, no `event=screen_not_covered` in the log |

## Usage and daily limits per app (#628)

The menu tells the daemon every five seconds the number of the program in front. The daemon looks up itself what it is,
adds the time, and closes an app whose minutes for the day are used up, in the way described above.

- Not counted: a locked screen, a dark display, a sleeping Mac, another account's session, parts of macOS, OSRA itself.
  A video that runs in front does count.
- The parent gets identifiers and whole minutes in dated windows with the heartbeat (`usageWindows`, #1729). A window
  never crosses midnight. It is kept on disk until the server has stored it, for up to 29 days. One that the server
  refuses three times by itself is dropped, so it can't hold up the others. One that is only ahead of the server's
  clock is kept.
- Without a pairing or the family's consent nothing is counted, and the count is deleted.
- Minutes are counted on this Mac alone: an hour on the phone does not shorten the hour here.
- `screen_time` is still reported `unavailable` until the signed rows below pass. After that it is `degraded` while the
  menu is silent, and while the parent has set a daily limit for the whole device: the Mac doesn't keep that one yet.

| Test-Mac row | Expect |
|---|---|
| Use Chess for five minutes, wait for a heartbeat | about five minutes for Chess in the parent app, on today's date |
| Lock the screen for five minutes with Chess in front | the count does not rise |
| Limit Chess to one minute more than was used | after that minute the child reads "You reached today's limit for Chess."; Chess closes within 20 seconds and closes again when opened |
| Give Chess a limit it has already passed, while it is open | the child reads "You reached today's limit for Chess." and has 20 seconds to save; then it closes |
| Restart the Mac, open Chess | still closed |
| Network off, use an app, network on | the minutes arrive once |
| Pair with an administrator as `--child-user` | the parent app shows its warning about the account |

## The installer (#628)

`scripts/build-installer.sh` puts the app with the web filter, the daemon and both launchd jobs in one package,
signs it and has Apple notarise it. Its first lines list what it needs. It has no default server.

- The files belong to root and go where launchd and macOS look for them. Installing needs an administrator.
- After the install, and after each update, it starts the daemon and the OSRA menu and asks macOS to install the
  web filter. A parent then allows the filter in System Settings.
- With nobody logged in, only the daemon starts. The menu starts at the next login and then replaces an older web filter.
- If the daemon doesn't start, the Installer says that the install failed. The new files are in place by then, so
  restarting the Mac or opening the package again starts it.
- An older package can be installed over a newer version. It needs an administrator, like every install.
- An update keeps the pairing: every version is signed with the same identifier and team, so the System keychain
  sees the same program. This works only between signed packages. Run `scripts/uninstall-dev.sh` before the first
  package on a Mac that had `install-dev.sh`.
- The version is in three places, `Host/Info.plist`, `FilterExtension/Info.plist` and `MacCapabilityReport`.
  `scripts/check-installer.sh` refuses a package in which they differ.

CI builds the package unsigned, checks what is in it, installs it on its own throwaway Mac and removes it again.

### Removing OSRA

`build-installer.sh` makes a second package, `OSRA-remove-….pkg`. It holds no program, only a script and its words. A
parent opens it and types an administrator's password; a child with a standard account can't.

- The web filter goes first. Only the app can ask macOS for that, in the session on the screen. If it fails, nothing
  else is touched, OSRA goes on, and the Installer says that it failed.
- Then the daemon and the menu in every open session stop. While this Mac still has its key, `osra-agent removed` tries an
  SOS that still waits a last time and tells the parent that OSRA was removed from this computer, for 20 seconds and one
  answer at most (`Farewell`). Without internet the removal goes on. If an SOS did not get out, a window says so before
  the last page: the Installer's own page can't change.
- Then go this Mac's side of the pairing and every file.
- The parent removes the computer in the parent app as well; the package says so at the end.

### Test-Mac rows (signed package, `SERVER=staging`)

| Do | Expect |
|---|---|
| Download the package in Safari and open it | no "unidentified developer" warning; it asks for an administrator |
| `pkgutil --check-signature` and `spctl --assess --type install --verbose=2` on it | signed by us, `source=Notarized Developer ID` |
| Finish the install | the daemon runs, the OSRA menu is there, macOS asks to allow the web filter |
| Allow the filter, pair, then `status` | `result: filter_on` in the first, `paired` in the second |
| Install a package with a higher version over it | still paired without a new code; the rules still hold; the new version is in the next heartbeat |
| Install a higher version over `ssh` with nobody logged in, then log in as a **standard** user | `systemextensionsctl list` shows the new version of the filter, and macOS asks nothing |
| As a **standard** user, open the package | nothing is installed without an administrator's password |
| Open the remove package as a **standard** user | nothing is removed without an administrator's password |
| Open it with an administrator's password | its own page first, in the Mac's language, readable in light and dark; then no OSRA menu, no daemon, no "OSRA" under the filters in System Settings, nothing in `systemextensionsctl list` but perhaps "waiting to uninstall on reboot"; blocked sites open |
| Remove it from a paired Mac | the parent gets one alert that OSRA was removed from this computer, with the name it has in the app, and no second one later |
| The same with the internet off | it goes on, no alert; the last page says to remove the computer in the app |
| Let the filter stay: take the app's right to remove it away, or don't answer macOS for two minutes | the Installer says that it failed; no alert; the menu, the blocks and the SOS still work |
| Press SOS with the internet off, switch it on and at once open the remove package | the parent gets the SOS once, then the alert |
| The same, and leave the internet off | a window in the Mac's language says that an SOS couldn't be sent; then the last page |
| Look at the button on its first page, with the Mac in each language of OSRA | it has the name that the page says, in Arabic «تثبيت» |
| Restart, install OSRA again and pair | it works as the first time |
| Install it on an Intel Mac, if the team has one | the daemon starts |

## Updates (#628, ADR-0041's amendment of 2026-12-25)

The daemon updates the Mac by itself (`Sources/OSRAMacAgentCore/Update/`). **It is off in every build**:
`UpdateChannel.builtIn` holds no manifest key, and without one it asks nobody and writes nothing. The keys wait for the
maintainer.

1. Ten minutes after its start, and then every six hours, it reads `latest.json` and `latest.json.sig` from
   `https://osratech.com/mac/` (a staging build from `/mac/staging/`). The Ed25519 signature is over the exact bytes, and
   nothing is read from them before it holds. An older manifest than the newest one this Mac took is refused,
   and so is one that is dated more than a day ahead.
2. The package goes into `/Library/Application Support/OSRA/updates`, which only root can open. `PackageCheck` asks for our
   team's installer certificate, Apple's notarisation with its ticket in the file, our package identifier, and the same
   version, build and team for the app, the web filter and the daemon inside. The new daemon must be for the same server
   and no test build with a planted fault. The team is the one that signed the running
   daemon; one without a Developer ID signature takes no update.
3. It waits for an SOS and a Lock every time, and for bedtime and a Mac in use for 7 days, or 24 hours for an urgent one.
4. A launchd job of its own (`osra-agent install-update`) gives the file to macOS's `installer` and waits five minutes for
   the new daemon. If that fails it starts what is installed. A version is tried three times, at least a day apart; a newer
   manifest for the same version starts anew. A lost
   connection uses up no try.
5. How the last check ended goes to the server with every normal report, in the `update` block that Android sends too
   (ADR-0060): the time, the result, one word from a fixed list for a failure, and the build. The server needs #2200 before
   the first key is in a build: without it, it refuses a Mac's whole report when it finds the block.

`latest.json`, written and signed offline by `scripts/sign-update-manifest.mjs` (#2201), never in CI:

```json
{ "schema": 1, "platform": "macos", "keyId": "…", "version": "0.2.0", "build": 2,
  "url": "https://osratech.com/mac/OSRA-0.2.0-2.pkg", "size": 0, "sha256": "…", "urgent": false,
  "releasedAt": "2027-01-01T00:00:00Z", "expiresAt": "2027-01-31T00:00:00Z" }
```

### Test-Mac rows (two signed packages and a test key, `SERVER=staging`)

| Do | Expect |
|---|---|
| Offer N+1 with the screen unused | it installs within a cycle; still paired; the new version in the next heartbeat; the log says `event=updated` |
| The same with a site blocked and a video playing | the site stays blocked; write down how long no app was closed, and whether macOS asked anybody about the web filter |
| Offer it during a Lock, at bedtime, during an SOS | `event=update_waits` with the reason, and nothing changes on the screen |
| Press SOS at the moment the job starts, and once more five seconds later | one alert each time, and never "Alert not sent" |
| As an administrator, switch Gatekeeper off, then offer N+1 | write down what `spctl` says; `gatekeeper_off` in the log and in the team's lookup, and nothing is installed |
| Offer a package that is signed by another team, one without a ticket, and one with an old daemon inside | `wrong_signer`, `not_notarised`, `wrong_contents` in the log and in the team's lookup; the file is gone |
| As a **standard** user, open the updates folder | refused |
| Switch the Mac off while `installer` works | after the start the daemon runs and is paired; it tries again a day later |
| Let the Mac sleep for half an hour while `installer` works | after waking the install ends normally; `event=updated`, and never `interrupted` |
| An unsigned build with a test key | `no_team` |

## Build and test

```bash
cd apps/child-ios/MacAgent
swift build
swift test
```

CI runs the same in the `macos-core` job of `.github/workflows/ios-ci.yml`.

## Test-Mac rows (the "Done when" of #775)

On the test Mac, as an administrator, with staging up:

```bash
cd apps/child-ios/MacAgent
sudo ./scripts/install-dev.sh
sudo /Library/PrivilegedHelperTools/com.osratech.agent pair --child-user <the child's account>   # type the code
log stream --predicate 'subsystem == "com.osratech.agent"' --level info
```

| Row | Do | Expect |
|---|---|---|
| Pair | make a code in the parent app (Add a computer), run `pair`, tap Allow | `waiting_for_parent`, then `paired`; log `state=paired`, `event=rules_synced version=N`, `event=heartbeat status=202`; the Mac is online in the parent app |
| Rule change | change a rule in the parent app | within about a minute: `event=commands handled=1 refused=0` and `event=rules_synced version=N+1` |
| Wrong HMAC key | `sudo ./scripts/install-dev.sh --plant-wrong-hmac-key` (`version` then prints `PLANTED FAULT`), make a code, run `pair`, tap Allow | `waiting_for_parent`, then `error: secret_refused invalid_signature`, exit 1; never `paired`; `status` prints `not_paired`; no heartbeat line in the log. Install again without the flag afterwards, and remove the device the server made in the parent app. The daemon's side of this (a stored secret the server refuses) is `AgentLoopTests.testARefusedSecretIsNeverPairedAndNothingIsSentAsTheDevice` |
| Killed daemon | `sudo kill -9 $(pgrep -f com.osratech.agent)` | launchd starts it again within about 10 s (`event=start`) |
| Secret unreadable | as a **standard** user: `security find-generic-password -s com.osratech.agent -w /Library/Keychains/System.keychain` | refused (it asks for an administrator, or fails); `ls /var/root/Library/Preferences` is refused for that user too |

`sudo ./scripts/uninstall-dev.sh` removes everything the install put there.

## Not in this step

The Safeguard check (v) and push wake.
