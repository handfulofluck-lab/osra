# OSRA French Language Bureau Glossary (`fr`, LTR)

**Authority:** French Language Bureau (`Neon`), aligned with Apple France (iOS/iPadOS), Google / Android France, and Microsoft Windows French UI conventions.
**Scope:**
- **Parent app:** `apps/parent-app/lib/l10n/app_fr.arb` (plus Android/iOS runner labels)
- **Child Android:** `apps/child-android/app/src/main/res/values-fr/strings.xml` and `apps/child-android/app/src/full/res/values-fr/full_update_strings.xml`
- **Child iOS:** `apps/child-ios/Sources/FamilyShieldAgent/Resources/fr.lproj/Localizable.strings`, `Localizable.stringsdict`, and app/extension `InfoPlist.strings`
- **Desktop Windows:** `apps/agent-desktop/Resources/AgentStrings.fr.resx`
- **API email:** `services/api/data/email-l10n/fr.json`

## Brand, Register & Formatting Rules

- **Brand names:** Keep **OSRA** (brand and parent app) and **OSRA Kids** (child app) unchanged and untranslated everywhere.
- **Register (`vous`):** **`vous`** is the editorial standard across Parent, Child Android, Child iOS, Windows, and email copy. Quoted parent-to-child dialogue inside Parent `coach*` guidance uses `tu` in the quoted speech itself. **Shipped exceptions (remediation tracked separately):** three Child Android strings currently use `tu` (`values-fr/strings.xml`: `time_request_notice_approved`; `full/res/values-fr/full_update_strings.xml`: `full_update_blocked_body`, `full_update_verification_refused`).
- **Brevity & consistency:** Keep button labels short and reuse the same nouns across alerts, settings, and the screens they open.
- **Typography & digits:** Use Western digits (`0–9`), typographic apostrophe (`’`), French guillemets (`« … »`), and a space (non-breaking space where supported) before `:`, `;`, `?`, and `!`.
- **Plurals & placeholders:** Preserve all ICU placeholders (`{name}`, `{count}`, etc.) and Android/iOS/Windows format specifiers (`%1$s`, `%1$d`, `%@`, `%d`, `{0}`) verbatim. In French ICU plurals, `=0` and `=1` take singular agreement (`0 alerte`, `1 alerte`), while `2+` (`other`) take plural.

---

## Core OSRA Terminology (Shipped UI)

Terms in this table govern copy that actually ships in OSRA across Parent, Android, iOS, Windows, and email.

| Concept | Preferred French (`fr`) | Context & Shipped Notes |
| --- | --- | --- |
| Brand / Parent app | **OSRA** | Never translate. |
| Child app | **OSRA Kids** | Never translate. |
| Parent PIN (OSRA PIN) | **code parental** | Canonical OSRA PIN term across Parent, Android, and iOS (`code` in short follow-up prompts). Keep distinct from the device unlock **code PIN** (see OS table below). *Existing divergence tracked separately: Windows `AgentStrings.fr.resx` currently uses `Code PIN parent` / `code PIN` (8 keys), Parent `alertTitlePinLocked` uses `codes PIN parental`, and Android `pin_error_*` (5 keys) use `code PIN`.* |
| Pair / Pairing code | **associer** / **code d’association** | Preferred verb and noun across Parent, Android, and iOS. Do not use *jumeler* or *appairer* in new strings. *Existing variations tracked separately: Windows `AgentStrings.fr.resx` currently uses `Jumeler` / `Code de jumelage` / `Jumelage` (8 keys), and API email `services/api/data/email-l10n/fr.json` uses `jumeler` in `childDeletedBody` (1 key).* |
| Pause / Resume (device) | **Mettre en pause** / **Reprendre** | Device-level pause action (`pause` / `resume`; Windows overlay `En pause` / `mis en pause`). Keep distinct from internet-specific pause below. |
| Pause Internet / Resume Internet | **Suspendre l’accès à Internet** / **Rétablir l’accès à Internet** | Full action and dialog phrasing (`homePauseInternet`, `homeResumeInternet`, `commandPauseInternet`, `commandResumeInternet`; Child Android `Accès à Internet suspendu` / `rétabli`). Compact controls use **Suspendre Internet** / **Rétablir Internet** (`pauseNet` / `resumeNet`). |
| Lock device / Unlock | **verrouiller l’appareil** / **déverrouiller** | Device-level lock (`Verrouiller` / `Déverrouiller`, Windows `Verrouillé`). Never use *bloquer* for device lock. |
| Block / Allow (apps & websites) | **bloquer** / **autoriser** | App and website rules (`Bloquer` / `Autoriser`, `Bloqué`). Never use *verrouiller* for apps or websites. |
| Ring device / Stop ringing | **faire sonner le téléphone** / **arrêter la sonnerie** | Keep ringing and locking as distinct actions. Short action buttons use **Faire sonner** (`ring`, `commandRing`). |
| Screen time (duration) | **temps d’écran** | Lowercase for OSRA duration/limits (`Temps d’écran` in title-case tab/section headers). Distinct from Apple’s system setting *Temps d’écran* (see OS table). |
| Daily limit | **Limite quotidienne** | Canonical OSRA daily-limit label across Parent and Android (`dailyLimit`, `dailyLimitDuration`, `alertTitleDailyLimit`, `stNoLimitSet`, `insightsTrendLimitLine`, `insightsNoDailyLimit`, `c05_rule_daily_limit_title`; companion Insights header `insightsDailyBudgetLabel`: `Budget quotidien`). |
| App limits (OSRA) | **limites d’utilisation** | OSRA per-app limits (`appsFilterLimited`, `youtubeRestrictedDesc`, iOS `screen_time_footer_off/on`; Child Android blocked reason uses `Limite d’application atteinte`, action sheet uses `Limite de temps`). |
| Bedtime | **Heure du coucher** | Routine label across Parent, Android, and Windows (`bedtime`, `c02_reason_bedtime`, `OverlayBedtimeMessage`). |
| School days | **Jours d’école** | Schedule label (`stSchoolDays`). |
| Weekend | **Week-end** | Shipped wording (`stWeekend`) on Screen Time. Do not rename on one screen alone (see Pending Design-Review Drafts below for proposed `#1058` card titles). |
| More time request | **demande de temps supplémentaire** | Parent history/alerts (`alertTitleTimeRequest`, `extraScreenTime*`). Child action reads **Demander plus de temps** (`c01_ask_more_time`, `daily_ask_more_time`). Conversational prompts may use *temps d’écran en plus* / *minutes de plus*. |
| Access request (blocked app) | **demande d’accès** / **Demander l’accès** | Child action (`block_request_access`, iOS `groups_*`); Parent prompt `{child} demande à utiliser {app}` (`accessRequestTitle`). |
| Location | **position** / **localisation** | Use **position** for map tab and coordinates (`tabLocation`, `noLocationYet`, `locationRecentre`, `alertSosWhere*`). Use **localisation** for the permission, history, and feature (`grantLocation`, `locationHistory*`, Android/iOS permission copy). |
| Notifications and alerts | **notifications**, **alertes** | A *notification* is delivered by the OS/push channel; an *alerte* is the safety/activity item in OSRA. |
| SOS | **SOS** | Keep **SOS** uppercase across Parent, Android, iOS, and Windows (`OSRA SOS` / `SOS OSRA`). |
| Grooming (safety category & potential alert) | **Sollicitation à des fins sexuelles** (category label) | Shipped safety category label (`alertCategoryGrooming`, `riskGrooming`, `setupMonitoringIntro`). **Alert wording status:** final copy for the potential grooming alert (`alertTitleGrooming` / `alertBodyGrooming`) is left to safety and French language review and **must maintain uncertainty** (e.g., *possible* / *potentiel*, never stating certainty). Parent coaching prose (`coachGroomingTitle`) may use plain phrasing (*manipuler*). |

---

## Native OS & System Reference Terms (Apple / Android / Windows)

Terms in this table name native operating-system surfaces or settings. Items marked **Reference only** do **not** currently appear in shipped OSRA strings and should not be mistaken for active OSRA keys.

| Platform | English OS Term | French OS Term (`fr`) | Shipped Status & Notes |
| --- | --- | --- | --- |
| Apple iOS | Settings | **Réglages** | **Shipped** on iOS (`location_open_settings`, `alarm_denied_button`, `screen_time_footer_denied`) and iPhone-specific Parent instructions (`iphoneHowItWorksStep3`). Never use *Paramètres* for Apple’s Settings app. |
| Apple iOS | Screen Time | **Temps d’écran** | **Shipped** (`commandRefusedLockScreenIos`, `grantFamilyControls`, iOS `screen_time*`). Capitalized when naming Apple’s system feature. |
| Apple iOS | Screen Time passcode | **code de Temps d’écran** | **Reference only** (not currently in shipped OSRA strings). Keep distinct from OSRA’s *code parental*. |
| Android | Settings | **Paramètres** | **Shipped** on Android (`setup_accessibility_settings_unavailable`, `qr_permission_denied`, `oem_hint_*`) and Parent’s own Settings tab / Android paths (`settingsTitle`, `homeTabSettings`, `ownerPresenceNoLockBody`). Never use *Réglages* for Android’s Settings app. |
| Android | Device unlock PIN | **code PIN** | **Shipped** in `ownerPresenceNoLockBody` (phone unlock screen PIN). Keep distinct from OSRA’s **code parental**. |
| Android | Accessibility / Accessibility service | **Accessibilité** / **Service d’accessibilité** | **Shipped** (`grantAccessibility`, `c05_grant_accessibility_title`). |
| Android | Usage access | **Accès aux données d’utilisation** | **Shipped** (`grantUsageAccess`, `c05_grant_usage_title`). |
| Android | Device admin | **Administrateur de l’appareil** | **Shipped** (`grantDeviceAdmin`, `c05_grant_device_admin_title`). |
| Android | Display over other apps | **Afficher par-dessus d’autres applications** | **Shipped** (`grantOverlay`; short Android label `Afficher par-dessus d’autres applis`). |
| Android | Digital Wellbeing and parental controls | **Bien-être numérique et contrôle parental** | **Reference only** (not currently in shipped OSRA strings). |
| Android | App timers | **Minuteurs d’application** | **Reference only** (not currently in shipped OSRA strings). Use *limites d’utilisation* for OSRA app limits. |
| Windows | Windows desktop agent | **cet ordinateur** | **Shipped** in `AgentStrings.fr.resx` for PC-specific prompts (`cet ordinateur` rather than *ce téléphone*). |

---

## Pending Design-Review Drafts (Not Yet Shipped)

These terms are proposed for upcoming design work and are **not** shipped UI strings yet:

| Issue / ADR | Proposed English | Draft French (`fr`) | Status |
| --- | --- | --- | --- |
| `#1058` / ADR-0075 | **Weekend** (1–2 day block incl. Fri/Sat/Sun) / **Day off** / **Days off** | **Week-end** / *Jour sans école* / *Jours sans école* | Draft only — pending ADR-0075 freeze, final English lock, and French Language Bureau review on rendered frames. |
