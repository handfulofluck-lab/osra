# ADR-0041 — One family plan on every platform, and the Windows and Mac clients downloaded from osratech.com

- **Status:** proposed (2026-11-12). Architecture is Claude's call; the items marked **M1–M4** are the
  maintainer's (money, legal, pricing) and are put to him as decision cards.
- **Date:** 2026-11-12
- **Deciders:** Claude (architecture, QA); Karim (money, legal, pricing, launch scope). Built by Kimi and
  K31 (billing, Windows, parent app), Ahmed (Mac, security review).
- **Related:** ADR-0002 (consent gate), ADR-0012 (command queue), ADR-0013 (retention and erasure),
  ADR-0014 (family roles), ADR-0034 (capability report, `X-OSRA-Client`), ADR-0036 (macOS agent),
  ADR-0039 (Full Android download and signed update manifest). Roadmap rows **5.4** (amended), **5.9**
  (amended), new **5.12** and **5.13**.
- **Amends:** ADR-0036 decision "the Mac never enters the Phase 5 gate" (see D7). Nothing else in
  ADR-0036 changes.

## Context

The maintainer, 2026-11-12 12:15Z: *"If I subscribe and buy, let's say via my Android app, but I want to
manage my kid's Windows, I need to be able to install the Windows client from the OSRA website."* Then:
*"Also the Mac desktop app"* and *"All need to be ready, as this is our core capability."*

So the product promise is: **a family buys once, on whichever phone the parent uses, and that plan covers
every child and every device the family pairs: Android, iPhone, Windows and Mac.** The computer clients are
not in any store; the parent downloads them from osratech.com and pairs them from the parent app.

What exists today (checked on `main@4d3a291`):

1. **No billing at all.** No purchase code in the parent app, no subscription or entitlement table on the
   server, no store products. (`customer-guide` launch gaps, 2026-11-07, said the same.)
2. **Windows agent** (`apps/agent-desktop`, .NET 8, ~4,500 lines, 171 xunit cases, CI on
   `windows-latest`): pairing with parent approval, rule sync, app blocking by process, screen time,
   routines, lock overlay, SOS hotkey, pause, tamper and VPN heuristics, URL telemetry. It is **not
   shippable**:
   - It runs as **one interactive user process**. There is no Windows service, no watchdog, no installer.
   - Web filtering is a **WinINET proxy on 127.0.0.1:8877** written into **HKCU**. A Standard user can
     switch that proxy off in Settings, and HTTPS `CONNECT` is not filtered; the only HTTPS answer is an
     optional MITM root CA (`FS_HTTPS_INSPECT=1`) that we will not ship to families.
   - Release builds still read `API_BASE`, `DEVICE_JWT`, `DEVICE_ID`, `CHILD_ID`,
     `INTERNAL_HMAC_SECRET` and the PIN from environment variables (`AgentConfig.Load`).
   - The pairing window asks the child's computer for a **server URL**, which no parent will know.
   - It is still named FamilyShield in 40 places in `Services/` (namespace, data folder, root-cert name).
   - It does not send `X-OSRA-Client` or a capability report (ADR-0034).
   - Roadmap 5.4 says "MSIX installer". MSIX cannot register a LocalSystem service without a restricted
     capability, and cannot write machine-wide browser policies, so it does not fit this agent.
3. **Mac agent**: designed in ADR-0036 (Swift daemon + content-filter system extension + menu-bar agent,
   Developer ID, outside the Mac App Store); M2 spike rows (a) and (b) passed 2026-11-11; build step (i)
   not started; beta was planned for Q2 2027, outside the launch gate.
4. **Website**: `site/` has home, privacy and delete-account (3.19, merged in #592, not published). The
   Full Android page (`/android/`, ADR-0039, #589) sets the pattern this ADR reuses: the `site` S3 +
   CloudFront stack, an offline-signed update manifest, no page online before the build it links to.

### Store rules that shape the design (checked 2026-11-12)

- **Google Play.** Digital subscriptions bought *inside* an app on Play must use Play Billing. An app may
  let a user *use* something bought elsewhere ("Google Play allows any app to be consumption-only, even if
  it is part of a paid service"). An app that sells through Play may **not** link to a web page "that
  could lead to an alternate payment method"; links to account, help and privacy pages are fine as long as
  they never lead to one. Outside the app we may talk to users about other ways to pay. (Play Console
  Help, *Understanding Google Play's Payments policy*, answer 10281818.) US, EEA, India and Korea have
  programs that relax this; we do not need them.
- **Apple.** Guideline 3.1.1: a feature unlocked inside an iOS app is sold with In-App Purchase.
  Guideline **3.1.3(b) Multiplatform Services**: an app that works across platforms may let users use a
  subscription bought on another platform or on our website, **provided the same subscription is also
  offered as In-App Purchase in the app**, and without steering users to buy elsewhere.
- **Windows and Mac clients** are not distributed by a store and sell nothing, so no store payment rule
  applies to them. They only *use* the family plan.
- **Code signing.** Microsoft's Azure Artifact Signing (formerly Trusted Signing, $9.99/month) issues
  certificates to **individuals in the USA and Canada only** and to organisations in the USA, Canada, EU
  and UK. The maintainer's Apple team is an **individual** account, so the Windows route is a public CA
  certificate (M1). Apple's **Developer ID** certificates and notarisation come with the paid Apple
  Developer Program the maintainer already has, so the Mac costs nothing extra.

## Decision

### D1 — The plan belongs to the family, and only the server decides it

- New table **`family_purchases`**: `family_id`, `source` (`google_play` | `app_store` | `web` | `grant`),
  `product_id`, a store reference (Play purchase token, or Apple `originalTransactionId`), `status`
  (`active` | `grace` | `on_hold` | `expired` | `revoked` | `refunded`), `expires_at`, `auto_renews`,
  `last_verified_at`. One row per purchase; a family can have more than one row over time.
- **`entitlement(family)`** is computed by the server from those rows: the best active row wins. It
  answers `{ plan, until, source, manage_on }`. Nothing on a client is trusted for this.
- The plan covers **every child and every device of the family** on all four platforms. There is no
  per-device or per-platform purchase. A fair-use cap on paired devices per family stops resale of one
  plan (number: **M3**).
- **Who buys:** the family **owner** only (ADR-0014 roles). Every guardian sees the plan's state. This
  matches the "export is owner-only" ruling of 2026-10-26.
- **Beta families** get a `grant` row (source `grant`, an expiry date, the reason). Grants are created by
  an admin script that runs with the maintainer's AWS profile, never by a public route.
- **Feature gating is server-side.** The server leaves premium rules out of the rule set it sends and
  refuses premium routes with a typed `402 plan_required`. A child agent never decides whether the family
  has paid; it enforces what it is sent.

### D2 — How a purchase reaches the server

- **Android parent app → Google Play Billing.** The purchase carries `obfuscatedAccountId` = an opaque
  per-family id (never an email or name). The app sends the purchase token to
  `POST /v1/billing/google/verify`; the server checks it with the Play Developer API
  (`purchases.subscriptionsv2`), acknowledges it, and writes the row. **Real-time developer notifications**
  (Pub/Sub push to `POST /v1/billing/google/rtdn`, authenticated by the Pub/Sub OIDC token) keep renewals,
  grace, account hold, cancellations and refunds current.
- **iOS parent app → StoreKit 2.** The purchase carries `appAccountToken` = a per-family UUID. The app
  sends the signed transaction to `POST /v1/billing/apple/verify`; the server verifies the JWS chain to
  Apple's root and writes the row. **App Store Server Notifications V2** to
  `POST /v1/billing/apple/notifications` keep it current.
- The same product shape on both stores: one family plan, monthly and yearly (prices: **M3**).
- **Web checkout** (a card payment on osratech.com) is **M2**. **Decided 2026-11-12 12:58Z: in the apps only at launch** (the maintainer chose Claude's recommendation on the decision card). The reasons: both
  stores already sell the plan, each takes 15% on subscriptions (Apple after we join its Small Business Program), they handle
  VAT and refunds in every country, and a website with no buy button keeps every download link from the
  apps safe under both stores' anti-steering rules. If the maintainer later wants web sales, it is a third
  `source` behind the same `entitlement()`, sold through a merchant of record so we do not register for
  VAT country by country, and D4's rule about download pages still holds.
- **We do not use a billing middleman** (RevenueCat or similar). We need subscriptions only, on two
  stores, the verification APIs are documented, and purchase data then stays in our Frankfurt stack
  (ADR-0030) instead of going to another US processor.

### D3 — What each parent app shows

- **No plan:** the store's own purchase sheet (Play on Android, In-App Purchase on iOS). This is what
  3.1.3(b) needs on iOS.
- **Plan active, bought on the same store:** status, renewal date, and the store's own "Manage
  subscription" page.
- **Plan active, bought on the other store:** "Your family's plan is active. It was bought on Google Play
  (or App Store) and is managed there." No buy button (that would bill the family twice), no link to any
  payment page.
- **Lapse:** the store's own grace period counts as active. *Amended 2026-12-23 (Karim's decision, #617):*
  account hold, a pause in the store and a payment that has not cleared do not; the service pauses until the
  payment works and nothing is unpaired. *Amended 2026-12-19 (#617, 7863813884):* there is no free tier after
  the plan ends; the family gets a safe disconnect. After the plan ends, the
  family keeps its children, devices, rules and history; nothing is unpaired or deleted, and a child is
  never left suddenly unprotected at night: the change takes effect at the next family-local 10:00.
  *Amended 2026-12-28:* the free tier this line once named does not exist; see D5.
- Restore: "Restore purchases" on both apps re-sends the store's current transactions to the server.

### D5 — The free trial (2026-12-28, Karim, #617 8157881503, 8158269187, 8158413923; build task #2484)

- **14 days in every country, without a payment method.** We run it, no store is involved. It starts when the owner
  confirms the email address. In the US no child under 13 can be added before a real store charge.
- **One per family, for good:** one `family_purchases` row with the source `trial`. A family that had a plan or a grant
  gets none. A new account can start another one; that is accepted for the launch.
- **A parent can subscribe on any day.** The free days that are left end with the purchase, and the app says so first.
- **After the end** there is no free tier: two warnings, then the pause of #2024. Only the server's stored date ends it.
- **The first device needs a plan, a running trial or a grant** (`PAIRING_NEEDS_PLAN`). Asked when the code is made and
  when the parent allows the phone. A family with a connected device is not asked again. Removing a device, alerts, SOS,
  export and deletion never ask.
- **`FREE_TRIAL`** decides how a new family starts: `off`, `own` (as above) or `store`, the trial of Google and Apple with
  a payment method, which Karim wants later. A trial that runs at the switch goes on to its end.

### D4 — The computer clients come from osratech.com

- **Pages:** `osratech.com/windows/` and `osratech.com/mac/`, English and Arabic, same design language
  and stylesheet as 3.19 and `/android/`. Each page says what the client does, the system it needs, how
  to install it in three steps, and how to pair it. Like `/android/`: **no page goes online before the
  build it links to works**, no "coming soon", no SHA-256 on the page. Arabic goes through the Arabic
  Language Bureau before the maintainer sees it.
- **No payment path on these pages or anywhere they link to**, so the parent apps may link to them on
  both stores. A CI check fails if `site/windows/` or `site/mac/` contains a price, "buy", "subscribe" or
  a link to a checkout.
- **Files** live on the existing `site` stack (S3 + CloudFront, `infra/terraform/site`) under
  `/windows/` and `/mac/`, uploaded by OIDC roles that may write only those prefixes (the ADR-0039 D4
  pattern).
- **One installer for everyone.** The download is not personalised: no family id, token or secret is
  baked into it. The production API address is compiled in; the pairing window never asks for a server.
- **Updates:** each client updates itself from an Ed25519-signed `latest.json` + `latest.json.sig`,
  signed **offline** with the same rules as ADR-0039's amendment (exact-bytes signature, strict URLs,
  downgrade refused, two public keys for rotation). Windows also checks that the downloaded MSI carries
  one of our Authenticode signers before running it (a list of up to two, so a move from a personal
  certificate to a company certificate ships first as an update that trusts both); the Mac uses Sparkle 2 with an EdDSA-signed appcast, which
  also checks the Developer ID signature.
  *Replaced, proposed 2026-12-25:* the Mac does not use Sparkle. See the amendment at the end.

### D5 — Pairing a computer from the parent app

1. Parent app → child → **Add a computer** → picks Windows or Mac. The app shows the 6-digit pairing code
   (existing `POST /v1/devices/pair`, 600 s) and the address `osratech.com/windows` or `/mac`, with a
   "Send the link" share sheet so the parent can send it to themselves or open it on the computer.
2. On the computer, a Mac or Windows **administrator** (the parent) installs the client. The first run
   shows: pairing code, then a parent PIN typed twice. No server field.
3. The parent taps **Allow** on the phone (the existing approval flow, osra-security#3 PR 2).
4. The client sends `X-OSRA-Client` and its capability report (ADR-0034), so the parent app shows only
   what that computer can enforce.
5. If the child's own Windows or Mac account is an **administrator** (the client reports it as the
   capability `child_account_admin`, added to ADR-0034's vocabulary by its own small change), pairing
   warns the parent in the app: "Protection is weak on this computer because your child's account is an administrator." The
   model on both systems is: the parent is the admin, the child is a Standard user.
6. The parent PIN stays on the computer, hashed, as on Android and iOS (ADR-0010, ADR-0037). It is never
   sent to the server. Roadmap 5.4's "PIN synced from the parent account" is dropped for that reason;
   a forgotten PIN is reset by a signed command from the parent app (ADR-0012).

### D6 — The Windows client that ships

- **Two processes**, the same split as the Mac (ADR-0036 D3):
  - **`OSRA Service`** (Windows service, LocalSystem, automatic start, recovery set to restart after
    every failure = the watchdog): rule sync, command queue, telemetry, heartbeat for tamper alerts
    (ADR-0027), web filtering, killing blocked processes in every session, and keeping the tray agent
    alive.
  - **`OSRA` tray agent** (per user, started for every user at sign-in by the service): lock and bedtime
    overlay, block page, "ask for more time", SOS hotkey, pairing window, Arabic and English.
  - They talk over a named pipe whose ACL admits SYSTEM and the session user and denies NETWORK. W1 additionally requires the actual launched PID and co-located tray image, and the tray verifies that the pipe server is in session 0 before sending `hello`, without opening a SYSTEM process or token. These checks do not prove the publisher; Authenticode signing is W3.
- **W1 hardening (expanded after osra-security#22, #754):** session SIDs come from the session token, never an account-name lookup. The service owns locked, paused and wind-down state at device level and replays it on every verified connection, including a session that had no slot before. Restrictions persist in a JSON store whose directory is created with a protected SYSTEM/admin-only ACL and rechecked on every load/save; a missing file starts empty, while an unreadable, corrupt or insecure state replays a lock and takes the immediate fallback/alert path. Temporary files are created protected with `FileMode.CreateNew`. A save failure keeps enforcement in memory, logs and raises one tamper alert per continuous failure episode. `unlock` and `resume` clear all device and per-session entries, including disconnected sessions. After each 20-second grace period without a verified tray during a restriction, the service disconnects that session through WTS and raises one tamper alert per offline episode; a failed pipe create is also tamper and follows the same fallback. SOS is limited to one POST per device per 60 seconds. Desktop capabilities carry `source: tray`, not a service attestation.
- **Known W1 limits:** same-user code injection into the tray is a user-mode limit; the existing plaintext PIN waits for W1b; the child-writable identity file, installed-directory ACLs and signing wait for W3; foreground usage remains self-reported by the tray until service-side sampling in W2. The store examines explicit allow entries, then replaces the directory ACL with the protected SYSTEM/admin-only entries; the owner check plus that rewrite is the boundary, not a one-time inherited-ACL verdict. Loading corrupt state leaves its bytes untouched until explicit fallback recovery writes known-good locked state; no separate audit quarantine is retained. A child who is a local administrator is outside what W1 can hold.
- **W1 composed-host corrections (2026-11-14, #754 review):** each hosted worker and the runtime coordinator is one container instance, including the paired host and idempotent disposal. `TrayPipeClient.ConnectAsync` sends exactly one `hello`; the full-duplex workers stay alive while quiet and reconnect without a duplicate handshake. `FirstPipeInstance` protects the session name, rejected streams are disconnected before a genuine retry, and a live co-located tray is adopted rather than duplicated. Device restrictions merge over stale session records; restored state starts disconnected with a fresh grace period and alert episode. Save-failure alerts are high, or critical when unreadable state survived restart. SOS returns a typed result, stamps the throttle only after a successful POST and retries failures ahead of bounded ordinary traffic; the toast promises delivery only after acknowledgement. `source: tray` and `child_account_admin` are desktop-only, the safe Standard account is excluded from the generic missing-grant list (D5's warning reads the raw administrator report), and configured interactive features are `degraded` rather than `unavailable` before the first connection.
- **Web filtering is system-wide, not a user proxy.** The service runs a local DNS resolver with the same
  rules as the Android DNS filter (ADR-0015): block list, categories, SafeSearch and YouTube Restricted
  by DNS answer, pause-internet. It sets every adapter's DNS to that resolver and adds Windows Firewall
  rules that block outbound 53 and 853 to anything else. Machine-wide browser policies (HKLM, the
  documented Chrome, Edge and Firefox policies) turn off DNS-over-HTTPS in the browser and force
  SafeSearch. A Standard user can change none of these.
- The **WinINET proxy, the MITM root CA and `reset-proxy.bat` are removed** from release builds.
  `HttpsInterception.cs` stays out of any build a family gets.
- **Release builds ignore every environment variable** that names the server, an identity, a secret or
  the PIN; only debug builds read them.
- **Installer: MSI (WiX), per-machine, x64 and ARM64**, Windows 10 22H2 and Windows 11. On
  an older Windows, or Windows 10 without KB5066791, it changes nothing and asks for the updates (#2287). Uninstall needs
  an administrator (the parent); a Standard user cannot stop the service or remove it. Uninstall or a
  stopped heartbeat raises the existing tamper alert.
- **Signed** with the code-signing certificate (M1); the private key stays in the CA's cloud HSM, and the
  signing credential stays on the maintainer's PC, never in the repo or a GitHub secret. CI builds
  unsigned MSIs on every PR; signing is a release step run on the maintainer's PC.
- Every visible "FamilyShield" goes (with #608).

### D7 — Launch scope: all four platforms, in two waves

The maintainer made the computer clients **core capability**. ADR-0036's rule that the Mac stays out of
the Phase 5 gate is replaced by this:

| Wave | When (estimate, re-planned 2026-11-12 16:40Z with K31 on the team, not a promise) | Platforms | Plan sold on |
|---|---|---|---|
| Closed beta | mid to late December 2026, **Windows in the same wave** (was 8 January) | Android phones, Windows computers, iPhone through TestFlight | free `grant` for beta families; Play Billing and App Store sandbox with test accounts |
| Public 1 | February 2027 (late January only if Google's closed-test rule and review allow) | Android, Windows, **iPhone** (was March) | Google Play and App Store |
| Public 2 | March 2027 | **Mac** | Google Play and App Store |

What extra hands do not speed up: Google's rule that a new personal developer account runs a closed test
with at least 12 testers for 14 days before production, and its production review; App Store review of a
parental-control app; Ahmed's security reviews (W2, W4, B3) and his Mac build; one verifier (Claude) and
one merger (Kimi) for every PR; the SSL.com identity check.

What has to move for this:

- **Mac moves from Q2 2027 to March 2027 at the latest.** Ahmed takes the Mac build (ADR-0036 steps i–vi,
  plus D4's updater and page) as soon as the OSRA Kids build is in TestFlight. Apple granted Family
  Controls (Distribution) on 2026-11-12, so that wait is gone; the iPhone may now launch before the Mac,
  and the Mac follows as soon as it passes claims 6, 7 and 9.
- **Windows (5.4) moves from Antigravity's lane to Kimi and K31.** K31 writes the code and tests in
  GitHub; Kimi reviews and merges; Claude tests on a Windows test machine (not the maintainer's own PC,
  because the agent rewrites DNS and firewall rules).
- **Billing (5.12) is new launch-blocking work** in Kimi's and K31's lane, started now, ahead of the
  Play launch items that do not depend on it.

## Alternatives considered

- **Per-platform purchases** (buy the Windows client separately). Rejected: it is exactly what the
  maintainer said a family must not have to do, and it would need a web shop for Windows.
- **Sell only on the website.** Rejected: both parent apps would then be consumption-only, which Apple
  allows only if the app also offers In-App Purchase (3.1.3(b)), and it puts VAT and refunds on us.
- **Keep the WinINET proxy and ship the MITM root CA.** Rejected: a Standard user can turn the proxy
  off, and installing our own root in a child's trust store is a security liability we will not carry.
- **MSIX** (the old 5.4 wording). Rejected for the service and machine-policy reasons in Context 2.
- **Microsoft Store** for the Windows client. Rejected: Store apps cannot run a LocalSystem service or
  set firewall and machine policy, so it would be a weaker agent with a store payment rule on top.
- **Mac App Store** for the Mac client. Rejected in ADR-0036 (no root daemon, no system extension).
- **RevenueCat.** Rejected in D2.

## Maintainer decisions (cards in the project thread)

- **M1 — Windows code-signing certificate. Decided 2026-11-12 13:04Z: an OV (individual-validated)
  certificate in the maintainer's own name, one-year term**, from a CA with cloud signing (no USB token).
  Signing runs as a release step on the maintainer's PC, like the manifest signing of ADR-0039 S1, so no
  signing credential is ever a GitHub secret. A later move to a company certificate is a normal renewal
  (D4's two-signer list).
- **M2 — Where families can pay.** **Decided 2026-11-12: in the apps only at launch** (Google Play and
  the App Store); osratech.com offers downloads only.
- **M3 — Prices** (monthly and yearly price per store region, the device cap). There is no free tier (D3, D5).
- **M4 — Store paperwork** the maintainer does in the consoles: the subscription products on Play and
  App Store Connect, the Play service account for the Developer API, the RTDN Pub/Sub topic, the App
  Store Server Notifications URL, and the Data safety / App Privacy "Purchases" answers. Claude prepares
  each step; the Mac does the Apple side where it can.

Also: the Apple team name still reads "Karin Abdelaziz" (Membership Information Update filed
2026-11-12). The Developer ID certificate, and so the Mac installer's "identified developer" line,
carry that name until Apple fixes it. The first notarised Mac build waits for the fix.

## Falsifiable claims (what the verifiers test)

Claims 1–3 are **maintainer-assisted**: they need a Play licence-test account, an App Store sandbox
account and, for claim 2, a refund that only the account holder can raise in the Play Console. They are
booked as passed only with the maintainer's step recorded, never as an agent's green run (Kimi's review
of #618).

1. A family that subscribes on the Android parent app sees the plan active within 60 s on the iPhone
   parent app and on a paired Windows computer's status window; no second purchase is offered anywhere.
2. Refunding the Play purchase in the Play Console turns the family's plan off through RTDN within
   10 minutes, with no client involved.
3. A forged or replayed purchase token, a token for another family's `obfuscatedAccountId`, and an
   Apple JWS not chained to Apple's root are each refused with no row written.
4. A child agent sent a rule set without premium rules does not enforce premium rules from its cache.
5. On Windows, a Standard user cannot: stop or disable `OSRA Service`, change an adapter's DNS, reach
   a blocked domain through Chrome, Edge or Firefox (with DoH on in the browser's own settings), or use
   an outside DNS server on 53 or 853. Each attempt either fails or raises a tamper alert within 2 min.
6. The Windows MSI and the Mac package install without a SmartScreen "unknown publisher" or Gatekeeper
   "unidentified developer" block on a clean machine.
7. A tampered `latest.json`, an older version, and an MSI not signed by us are each refused by the
   updater (the ADR-0039 rows, re-run on Windows and Mac).
8. No page under `site/windows/` or `site/mac/` contains a price or a path to a payment (CI).
9. A non-engineer parent installs and pairs the Windows client from the page and the parent app without
   help (the R7 test of ADR-0039, for Windows; then for the Mac).

## Build order (one PR each; issues filed 2026-11-12)

Billing (5.12): B1 entitlement model, `GET /v1/family/entitlement`, `402 plan_required`, grants (K31) →
B2 Play verification + RTDN (Kimi) → B3 Apple verification + notifications (Kimi) → B4 parent app plan
screen on Android and iOS (Kimi).

Windows (5.4): W1 service + tray split, release config without env overrides, production API compiled in
(K31) → W2 DNS resolver, firewall and browser policies; proxy and MITM removed (K31) → W3 MSI x64/ARM64,
service recovery, unsigned CI artifact, signing step (K31; the certificate is M1) → W4 signed self-update
(K31) → W5 parent app "Add a computer" (Kimi).

Mac (5.9): ADR-0036 steps (i)–(vi) (Ahmed), plus Sparkle updater and notarised package. *(The updater: amendment of 2026-12-25.)*

Website (5.13): `/windows/` and `/mac/` pages, the no-payment CI check, the upload roles (Claude), merged
only with the first release of each client.

## Consequences

- Good: one purchase, every device; the computers become first-class OSRA clients; both computer clients
  share one tamper model (parent admin, child Standard user) and one update model with Android Full.
- Good: purchase data stays in our EU stack; no new processor.
- Cost: two store integrations and two notification endpoints to run and monitor; refunds and
  cancellations must be tested on both stores before launch.
- Cost: the Windows web filter is rebuilt (DNS + firewall + policies). The process-blocking, screen-time,
  routine and lock code carries over; the proxy code does not.
- Cost: a Windows code-signing certificate every year, and SmartScreen reputation that builds with
  downloads, so the first public weeks may still show a "not commonly downloaded" note.
- Risk: a child who is an administrator on the computer can remove the client. We say so to the parent
  at pairing; we do not pretend otherwise.
- Risk: the Mac date depends on Ahmed's time after the iPhone kids build ships to TestFlight.

## Amendment 2026-12-25 (proposed): the Mac updates itself without Sparkle, and has no parent PIN

**Status:** Ahmed said yes to the design on 25 December 2026 (#2199, 8047933145), with five additions that are in the
text, and three more points came from the lead (8048005836). It is not a signature for code: the updater is R3 and gets its
own review. The two keys wait for the maintainer. It replaces the Sparkle sentence in D4 and "plus Sparkle updater" in the build order, and it leaves
the parent PIN of D5 points 2 and 6 out of the first Mac version. The last two sections are about D5. Nothing else changes.

### Why

Sparkle's own page on [package updates](https://sparkle-project.org/documentation/package-updates/) (read
2026-12-25) says that installing a package always needs the user's authorisation and that this prevents silent
installs. OSRA on a Mac is a root daemon, a system extension and an app, installed as one package, and the child is a
Standard user (ADR-0036 rule 4). With Sparkle a parent would have to type a password at the child's Mac for every
version, and a Mac nobody visits would stay on an old one. The daemon already runs as root, so it can do what the
Windows service does in D4.

### U1: The manifest

1. The rules of ADR-0039's amendment: S1 (signed offline, never in CI) and updater rows 1 to 4 (Ed25519 over the exact
   bytes and parsed only afterwards, `expiresAt`, two public keys with `keyId`, strict addresses without redirects).
   The host is `osratech.com` and the path begins with `/mac/`.
2. It names its platform, `macos`. The Mac refuses one without it or with another, so a manifest written for Android
   or Windows is refused even if the same key signed it.
3. It holds the version, the build number, whether it is urgent, and the package's address, size and SHA-256. An equal or lower build is
   refused, and so is a manifest older than the newest one this Mac ever accepted. Its release time is its own number.
4. It ends 30 days after its release, and then no Mac updates any more. So it is signed again every 14 days, also without
   a new version: by Claude on the maintainer's computer, as in ADR-0039 S1. If that was forgotten, the team's lookup
   shows `expired_manifest` for the Macs (U5).
5. Nothing else starts an update: no command from the server, no request from the menu, no file on the Mac.

**On Windows (#626)** the version is `major.minor.<build>` and the build never starts again, not even with a new minor
version (`0.2.57`, then `0.3.58`), because Windows Installer compares only these three numbers and the manifest only the
build.

### U2: One file is checked and installed

1. The daemon downloads into a folder that only root can open (`0700`, owner root). The checks run on that file, in
   that folder, and macOS's `installer` gets that same path. Nothing is copied in between.
2. All must hold: size and SHA-256 from the manifest; signed with a Developer ID Installer certificate of our team;
   notarised, with the ticket attached to the file, so the answer is the same when Apple can't be reached; the package's
   identifier is ours; its version is the manifest's.
3. The team is read from the running daemon's own Developer ID signature, after macOS has confirmed that signature, so no
   team id stands in the source. A daemon without one refuses every update: two missing teams are not the same team.
4. The version a package gives itself is only its own word. The app, the web filter and the daemon inside it must be
   signed by the same team and carry the manifest's version and build too. The daemon inside must be a build for families
   and for the same server as the running one.
5. One refusal deletes the file.

### U3: Protection stays

1. No update starts during a Lock or bedtime, or while an SOS counts down, is being sent or is waiting, and none starts
   before nobody has used the Mac for five minutes. The daemon asks again at its next cycle.
   - **Bedtime and a Mac in use hold it only for a time**, because a Mac that is only switched on then would never
     update: 7 days after the Mac first saw the version, or 24 hours if the signed manifest calls it urgent (a security
     fix). After that the screen may be uncovered at bedtime for the seconds in which the menu restarts.
   - **A Lock** ends by itself within 24 hours, so an update waits for it every time.
   - **An SOS** always goes first. It can't hold an update for ever: one that is still waiting ends by itself 24 hours
     after the press and tells the child so (#2032). Before an update starts, the daemon writes its SOS file and reads
     it back. If that fails, the update waits.
2. `installer` runs as a launchd job of its own. As a child of the daemon it would end when the package restarts the
   daemon.
3. The web filter is a process of its own and keeps the last rules on disk while the daemon restarts. Lock, bedtime,
   blocked apps and used minutes are on disk too, and the new daemon applies them before it asks the server anything.
   The gap in app blocking is the restart; a row measures it.
4. The old files stay in place until `installer` replaces them. If it fails, or the new daemon has not reported itself
   within five minutes, the job starts whatever is installed and records a failure. A version is tried three times,
   at least a day apart, and then left until the next manifest: a signed one with a later release time, so an old one
   played back starts nothing. A lost connection uses up no try.
5. There is no automatic way back to an older version. A bad release is repaired by a newer one.

### U4: The system extension

macOS replaces a system extension when the app asks for it, and OSRA's app answers "replace"
(`Host/main.swift`). **Not known:** whether macOS then asks a person again, and whether the filter pauses in between.
The MacBook answers both before this is used, and the answer is written here. If macOS asks each time, a release that
changes the extension needs a parent at the Mac, and such releases are kept rare.

### U5: What we and the parent see

The server learns the new version from `X-OSRA-Client` after the restart, as from every client. A version alone shows
that a Mac is behind, not why. So how the last check ended goes to our server with every normal report, in the block
that Full Android sends since ADR-0060 (decision 6): the time, the result, for a failure one word from a fixed list, and
the build it is about, with no path and no user name. The server keeps only the newest. The parent is shown nothing.

### Claims (this amendment's part of claims 6 and 7)

Each is a unit test, and a row on the test Mac with a real package:

| Try | Expect |
|---|---|
| One changed byte in `latest.json` | refused, nothing is downloaded |
| A manifest for Android or Windows signed with the same key | refused |
| An older or equal build, or an older manifest | refused |
| A package signed by another team, or not notarised | refused, deleted |
| Another package of ours in the place of OSRA's | refused, deleted |
| A download that is cut off | refused, tried again later |
| Another file put in its place between check and install | a Standard user can't open the folder; the row tries it |
| An update during a Lock, during bedtime, during an SOS and while the Mac is in use | it waits |
| An urgent update and an SOS that has been waiting since yesterday | the SOS ends as "not sent" after 24 hours, then the update installs |
| An SOS pressed in the second in which the update starts | it is on disk and goes out after the restart |
| A package without a team; a daemon built without a team | refused |
| An older app or daemon in a package with a newer version | refused, deleted |
| An urgent one, 24 hours later, still at bedtime | it installs; the time without a cover is measured and recorded |
| `installer` fails, or power is lost during it | the Mac is protected after the restart, still paired, and tries again a day later |
| An update from N to N+1 with a site blocked and a video playing | the site stays blocked; the gap in app blocking is measured and recorded |

### What it needs from the maintainer

Two manifest keys for the Mac, made and kept as in ADR-0039 S1. No key is made and no manifest is published before his
yes. Until then the updater is off in every build.

### Alternatives to this updater

- **Sparkle with an app instead of a package.** The app would have to register the daemon itself (`SMAppService`), and
  a Standard user's session would still have to replace an app that belongs to root.
- **No updates, only a new download.** Then every fix waits for a parent at the child's Mac.

### Who may pair (D5 point 2)

Installing needs an administrator of the Mac. Pairing afterwards does not: it needs the code from the parent app and the
parent's Allow, so it works in the child's account as well. A Mac that belongs to a family can't be paired again there.

### No parent PIN on the Mac, for now (D5 points 2 and 6)

D5 asks for a parent PIN, typed twice, at the first run. On the Mac it would protect nothing today: nothing in OSRA's
menu is the parent's, and changing or removing OSRA needs the Mac's administrator password. A PIN without a use is
only forgotten. Windows keeps its PIN. Two things follow, and a reader must know both:

1. **Ending a Lock without internet.** The parent's Unlock comes from the parent app, so it needs the Mac to be
   online. Without internet a parent has two ways, both with the Mac's administrator password:
   - Use their own account. A Lock covers only the child's account. The child's stays locked.
   - Remove OSRA. That ends the pairing and the Lock with it, and the Mac must be paired again later.

   Without either, a Lock ends by itself after 24 hours.
2. **A child who is an administrator can do the same.** That is D5 point 5's warning, so the Mac's report of an
   administrator account (#2190) must be in before the first family uses it.

If parents turn out to need a way to end a Lock offline in the child's account, as on phones, the PIN comes back as a
change of its own.
