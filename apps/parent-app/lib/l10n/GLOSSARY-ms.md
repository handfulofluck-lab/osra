# OSRA Malay Language Bureau Glossary (`ms`, LTR)

**Authority:** Indonesian & Malay Language Bureau (`Hydrogen`), aligned with standard Malaysian Malay (`ms-MY`) UI conventions across Android, Apple iOS, Samsung One UI, and Microsoft Windows.
**Android resource directory:** `values-ms`
**CLDR plural categories:** `other`
**Script direction:** `LTR`
**Scope:**
- **Parent app:** `apps/parent-app/lib/l10n/app_ms.arb` (plus Android/iOS runner labels)
- **Child Android:** `apps/child-android/app/src/main/res/values-ms/strings.xml` and `apps/child-android/app/src/full/res/values-ms/full_update_strings.xml`
- **Child iOS:** `apps/child-ios/Sources/FamilyShieldAgent/Resources/ms.lproj/Localizable.strings`, `Localizable.stringsdict`, and app/extension `InfoPlist.strings`
- **Desktop Windows:** `apps/agent-desktop/Resources/AgentStrings.ms.resx`
- **Transactional emails:** `services/api/data/email-l10n/ms.json`

## Brand, Register & Formatting Rules

- **Brand names:** Keep **OSRA** (brand and parent app) and **OSRA Kids** (child app) unchanged and untranslated everywhere, along with platform/app names (`Android`, `iPhone`, `iPad`, `iOS`, `Windows`, `macOS`, `Samsung`, `Google`, `Apple`, `WhatsApp`, `Instagram`, `TikTok`, `Snapchat`, `YouTube`, `Discord`, `Telegram`, `Chrome`, `Safari`) and standard acronyms (`QR`, `PIN`, `SOS`, `VPN`, `DNS`, `SMS`, `URL`).
- **Strictly avoid Indonesian vocabulary or spelling:** Never use Indonesian forms in Malaysian Malay UI copy (`Pengaturan`, `Setelan`, `Izin`, `Notifikasi`, `Perangkat`, `Kata sandi`, `Baterai`, `Menit`, `Blokir`, `Unduh`, `Perbarui`, `Konfirmasi`, `Aksesibilitas`, `Jadwal`, `Jeda`, `Durasi layar`, `Ponsel`, `Orang tua`).
- **Parent & Child register (`anda` / `ibu bapa anda`):** Clear, calm, polite Malaysian Malay using `anda` across Parent, Child Android, Child iOS, and Desktop Windows (`ibu bapa anda` on child-facing screens). Quoted parent-to-child sample sentences inside Parent `coach*` guidance naturally use `kamu` (`5` keys). *(Existing Child Android outlier tracked separately: `time_request_notice_approved` currently uses `Ibu bapa kamu` instead of `Ibu bapa anda`.)*
- **Digits & placeholders (R9):** Use Western digits (`0-9`) everywhere. Preserve all ICU `{placeholders}` and Android/iOS/Windows format specifiers (`%1$s`, `%1$d`, `%@`, `{0}`) verbatim.
- **Brevity:** Keep button, tab, and chip labels concise so they fit `320 px` viewports without truncation or overflow.

---

## Core OSRA Terminology (Shipped UI)

Terms in this table govern copy that actually ships in OSRA across Parent, Android, iOS, Windows, and email catalogs.

| Concept | Preferred Malay (`ms`) | Context & Shipped Notes |
| --- | --- | --- |
| Brand / Parent app | **OSRA** | Never translate. |
| Child app | **OSRA Kids** | Never translate. |
| Settings | **Tetapan** | Canonical Malaysian OS and OSRA term across Parent, Android, and iOS. |
| Screen time | **Masa skrin** | Canonical term across Parent, Android, iOS, Windows, and email (never *Durasi layar*). |
| Daily limit | **Had harian** | Shipped Parent/Android label (`dailyLimit`: `Had harian: {minutes} min`). |
| Notifications / Alerts | **Pemberitahuan** / **Amaran** | **Pemberitahuan** for OS/push notifications across Parent and Android; **Amaran** for OSRA safety and activity alerts. |
| Permissions | **Kebenaran** | Standard across Parent and Android (`Kebenaran apl`, `Berikan kebenaran`; never *Izin*). |
| Location | **Lokasi** | Standard across Parent, Android, and iOS. |
| Lock / Unlock | **Kunci** / **Buka kunci** | Device-level lock (`Kunci peranti`, `Dikunci`; Windows `OSRA — Dikunci`). |
| Pause / Resume (device) | **Henti sementara** / **Sambung semula** | Canonical Malaysian Malay pause/resume across Parent and Android (`pause` / `resume`). Never use Indonesian *Jeda*. *(Existing Windows outlier tracked separately: `AgentStrings.ms.resx` still has `OverlayPausedTitle` = `OSRA — Dijeda` and `OverlayPausedMessage` = `PC ini dijeda…`.)* |
| Pause Internet / Resume Internet | **Henti sementara internet** / **Sambung semula internet** | Full Parent action/dialog phrasing (`homePauseInternet`, `homeResumeInternet`). Compact controls use **Henti net** / **Sambung net** (`pauseNet`, `resumeNet`). |
| Block / Blocked / Allow / Allowed | **Sekat** / **Disekat** / **Benarkan** / **Dibenarkan** | App and website rules across Parent, Android, and iOS (never *Blokir* or *Izinkan*). |
| App / Apps | **Apl** *(default)* / **Aplikasi** *(occasional full sentences)* | **Apl** is the shipped default across Parent, Android, iOS, Windows, and email. *Minor variation noted for review: 6 Parent prose strings (`mfaLoginStepBody`, `mfaLoginCodeWrong`, `alertBodyAppBlocked`, `whatsappSectionBody`, etc.) use `aplikasi`.* |
| Device / Devices | **Peranti** | Always **Peranti** (never *Perangkat*). Windows-specific overlay/refusal prompts use **PC ini** where English says `this PC`. |
| Parent / Guardian | **Ibu bapa** / **Penjaga** | Standard Malaysian phrasing (`ibu bapa`, `penjaga`; never *orang tua*). |
| Child / Children | **Anak** / **Kanak-kanak** | `Anak` for the parent's child; `kanak-kanak` for children in general. |
| Family | **Keluarga** | Standard. |
| Sign in / Sign out / Sign up | **Log masuk** / **Log keluar** / **Daftar** | Shipped auth labels across Parent, Android, and email. |
| Password | **Kata laluan** | Always **Kata laluan** (never *Kata sandi*). |
| PIN / Parent PIN | **PIN** / **PIN ibu bapa** | Keep **PIN** uppercase across Parent, Android, iOS, and Windows. |
| Two-step verification (MFA) | **Pengesahan dua langkah** | Shipped term across Parent and email (`authMfaReenrollRequired`, `deleteAccountMfaReenroll`, `mfaLoginStepBody`). |
| Schedule / Bedtime / Wind down | **Jadual** / **Waktu tidur** / **Persediaan tidur** | Shipped schedule and routine labels (`bedtime`, `windDown`, `commandWindDown`, `OverlayBedtimeMessage`; never *Jadwal*). |
| School days / Weekend | **Hari persekolahan** / **Hujung minggu** | Shipped schedule labels (`stSchoolDays`, `stWeekend`). **Weekend wording pending `#1058` / ADR-0075 design review**; do not rename on one screen alone. |
| Extra time / Request extra time | **Masa tambahan** / **Minta masa tambahan** | Shipped across Parent, Android, and iOS (`bonusTime`, `alertTitleTimeRequest`, `c01_ask_more_time`, `daily_ask_more_time`). |
| Access request (blocked app) | **Minta akses** | Shipped Child iOS/Android action (`block_request_access`) and Parent `accessRequest*` flow (`19` keys). |
| Grant / Decline | **Berikan** / **Tolak** | Concise action labels for parent decisions. |
| Pair / Paired / Pairing code | **Gandingkan** / **Digandingkan** / **Kod gandingan** | Shipped across Parent, Android, iOS, and Windows. **Pautkan** is used for linking an account (`pairP05ConfirmLink`). |
| Update / Download / Install | **Kemas kini** / **Muat turun** / **Pasang** | Standard Malaysian app update and install terms (never *Perbarui* or *Unduh*). |
| Save / Cancel / Confirm / Delete / Remove | **Simpan** / **Batal** / **Sahkan** / **Padam** / **Alih keluar** | Standard Malaysian action buttons (`Padam` for Delete, `Alih keluar` for Remove; never *Konfirmasi*). |
| Minute / Hour / Day | **minit** (`min`) / **jam** / **hari** | Standard Malaysian time units (never *menit*). |
| Parental consent | **Persetujuan ibu bapa** | Shipped consent phrasing (`parentalConsent`). |
| Privacy / Terms / Protection | **Privasi** / **Terma** / **Perlindungan** | Standard legal and status terminology (`Terma perkhidmatan`, `Dasar privasi`). |
| SOS | **SOS** | Keep **SOS** uppercase across Parent, Android, iOS, and Windows (`OSRA SOS`). |
| Grooming (safety category & potential alert) | **Pengantunan** / **Kemungkinan pengantunan** | Consistent across `alertCategoryGrooming`, `alertTitleGrooming`, and `alertBodyGrooming`; preserves uncertainty (`Kemungkinan …`). |
| Wellbeing score | **Kesejahteraan** | Shipped in `wellbeingScore` (`Kesejahteraan {score}/100`). Keep distinct from Android's Digital Wellbeing menu name below. |

---

## Native OS & System Reference Terms (Android / Apple iOS / Windows)

Terms in this table name native operating-system surfaces or settings. Items marked **Reference only** do **not** currently appear in shipped OSRA strings and should not be mistaken for active OSRA keys.

| Platform | English OS Term | Malay OS Term (`ms`) | Shipped Status & Notes |
| --- | --- | --- | --- |
| Android / iOS | Settings | **Tetapan** | **Shipped** across Android, iOS, and Parent instructions. |
| Android | Accessibility | **Kebolehcapaian** | **Shipped** (`grantAccessibility`, `accessibility_service_label`, `setup_accessibility_settings_unavailable`). |
| Android | Device admin | **Pentadbir peranti** | **Shipped** (`grantDeviceAdmin`, `c05_grant_device_admin_title`, `pair_pin_body`). |
| Android | Usage access | **Akses penggunaan** | **Shipped** (`grantUsageAccess`, `c05_grant_usage_title`). |
| Android | Display over other apps | **Papar di atas apl lain** | **Shipped** (`grantOverlay`, `c05_grant_overlay_title`). |
| Android | Battery (unrestricted) | **Bateri: tidak terhad** / **Tiada sekatan** | **Shipped** (`grantBattery`, `oem_hint_xiaomi_battery`). |
| Android | Battery optimization | **Pengoptimuman bateri** | **Reference only** (not currently in shipped OSRA strings). |
| Android | Digital Wellbeing | **Kesejahteraan Digital** | **Reference only** (not currently in shipped OSRA strings; OSRA's own `wellbeingScore` uses `Kesejahteraan`). |
| Apple iOS | Downtime | **Waktu rehat** | **Reference only** (not currently in shipped OSRA strings; OSRA ships `Waktu tidur` and `Persediaan tidur`). |
| Windows | Windows desktop agent | **PC ini** / **peranti ini** | **Shipped** in `AgentStrings.ms.resx` (`PC ini` on overlays and pairing refusals; `peranti ini` in `PairingTitle`). |
