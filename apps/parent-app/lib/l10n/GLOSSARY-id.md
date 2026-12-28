# OSRA Indonesian Language Bureau Glossary (`id`, LTR)

**Authority:** Indonesian & Malay Language Bureau (`Hydrogen`), aligned with contemporary Indonesian (`id-ID`) UI conventions across Android, Apple iOS, Samsung One UI, and Microsoft Windows.
**Android resource directory:** `values-in`
**CLDR plural categories:** `other`
**Script direction:** `LTR`
**Scope:**
- **Parent app:** `apps/parent-app/lib/l10n/app_id.arb` (plus Android/iOS runner labels)
- **Child Android:** `apps/child-android/app/src/main/res/values-in/strings.xml` and `apps/child-android/app/src/full/res/values-in/full_update_strings.xml`
- **Child iOS:** `apps/child-ios/Sources/FamilyShieldAgent/Resources/id.lproj/Localizable.strings`, `Localizable.stringsdict`, and app/extension `InfoPlist.strings`
- **Desktop Windows:** `apps/agent-desktop/Resources/AgentStrings.id.resx`
- **Transactional emails:** `services/api/data/email-l10n/id.json`

## Brand, Register & Formatting Rules

- **Brand names:** Keep **OSRA** (brand and parent app) and **OSRA Kids** (child app) unchanged and untranslated everywhere, along with platform/app names (`Android`, `iPhone`, `iPad`, `iOS`, `Windows`, `macOS`, `Samsung`, `Google`, `Apple`, `WhatsApp`, `Instagram`, `TikTok`, `Snapchat`, `YouTube`, `Discord`, `Telegram`, `Chrome`, `Safari`) and standard acronyms (`QR`, `PIN`, `SOS`, `VPN`, `DNS`, `SMS`, `URL`).
- **Parent register (`Anda`):** Clear, calm, respectful, direct Indonesian (`Anda` when a pronoun is needed; natural impersonal imperatives in buttons and labels). Quoted parent-to-child sample sentences inside Parent `coach*` guidance naturally use `kamu`.
- **Child register (`kamu` / `orang tuamu`):** Warm, simple, reassuring phrasing suitable for ages 8+ on Child Android and Child iOS runtime screens. Parent-operated setup/pairing screens on the child phone (`pair_intro`, `pair_scanned_check`, `pair_pin_body`, `repair_confirm_body`) address the parent with `Anda`. *(Existing register items tracked separately for review: Child Android `battery_drop_notice_body` uses `Ponsel Anda`, and Desktop Windows `AgentStrings.id.resx` uses `orang tua Anda` on 7 pairing/SOS strings.)*
- **No Malaysian Malay leakage:** Never use Malaysian-only vocabulary (`Tetapan`, `Pemberitahuan`, `Peranti`, `Kata laluan`, `Minit`, `Henti sementara`, `Sekat`, `Benarkan`, `Muat turun`, `Kemas kini`, `Sahkan`, `Kebolehcapaian`, `Jadual`).
- **Digits & placeholders (R9):** Use Western digits (`0-9`) everywhere. Preserve all ICU `{placeholders}` and Android/iOS/Windows format specifiers (`%1$s`, `%1$d`, `%@`, `{0}`) verbatim.
- **Brevity:** Keep button, tab, and chip labels concise so they fit `320 px` viewports without truncation or overflow.

---

## Core OSRA Terminology (Shipped UI)

Terms in this table govern copy that actually ships in OSRA across Parent, Android, iOS, Windows, and email catalogs.

| Concept | Preferred Indonesian (`id`) | Context & Shipped Notes |
| --- | --- | --- |
| Brand / Parent app | **OSRA** | Never translate. |
| Child app | **OSRA Kids** | Never translate. |
| Settings | **Pengaturan** | Shipped across Parent, Android, and iOS. Do not use *Setelan* in OSRA UI copy. |
| Screen time | **Durasi layar** | Canonical OSRA term across Parent, Android, iOS, Windows, and email. *Existing Parent outlier tracked separately: 2 keys (`screenTimeShownOnIphone`, `alertBodyScreenTimeExceeded`) currently use `Waktu layar` / `waktu layar`.* |
| Daily limit | **Batas harian** | Shipped Parent/Android label (`dailyLimit`: `Batas harian: {minutes} mnt`). |
| Notifications / Alerts | **Notifikasi** / **Peringatan** | **Notifikasi** for OS/push notifications; **Peringatan** for OSRA safety and activity alerts. |
| Permissions | **Izin** | Standard across Parent and Android (`Izin aplikasi`, `Berikan izin`). |
| Location | **Lokasi** | Standard across Parent, Android, and iOS. |
| Lock / Unlock | **Kunci** / **Buka kunci** | Device-level lock (`Kunci perangkat`, `Terkunci`; Windows `OSRA — Terkunci`). |
| Pause / Resume (device) | **Jeda** / **Lanjutkan** | Canonical Indonesian device pause/resume (`pause` / `resume`; Windows `OSRA — Dijeda`, `PC ini dijeda`). |
| Pause Internet / Resume Internet | **Jeda internet** / **Lanjutkan internet** | Full Parent action/dialog phrasing (`homePauseInternet`, `homeResumeInternet`). Compact controls use **Jeda net** / **Lanjut net** (`pauseNet`, `resumeNet`). |
| Block / Blocked / Allow / Allowed | **Blokir** / **Diblokir** / **Izinkan** / **Diizinkan** | App and website rules across Parent, Android, and iOS. |
| App / Apps | **Aplikasi** | Always **Aplikasi** in OSRA prose (never *Apl*). Verbatim quoted OS menu labels (such as Samsung's `"Nonaktifkan apl yg tdk dipakai"` in `oem_hint_samsung_battery`) are preserved as written by the OS. |
| Device / Devices | **Perangkat** | Canonical cross-platform term (never *Peranti*). Windows-specific overlay/refusal prompts use **PC ini** where English says `this PC`. |
| Parent / Guardian | **Orang tua** / **Wali** | Standard (`orang tua`, `wali`; child runtime screens use `orang tuamu`). |
| Child / Children | **Anak** | Standard (`anak`, `anak-anak` when explicitly plural). |
| Family | **Keluarga** | Standard. |
| Sign in / Sign out / Sign up | **Masuk** / **Keluar** / **Daftar** | Concise standard auth labels. |
| Password | **Kata sandi** | Always **Kata sandi** (never *Kata laluan*). |
| PIN / Parent PIN | **PIN** / **PIN orang tua** | Keep **PIN** uppercase across Parent, Android, iOS, and Windows. |
| Two-step verification (MFA) | **Verifikasi dua langkah** | Shipped term across Parent and email (`authMfaReenrollRequired`, `deleteAccountMfaReenroll`). |
| Schedule / Bedtime / Wind down | **Jadwal** / **Waktu tidur** / **Waktu tenang** | Shipped schedule and routine labels (`bedtime`, `windDown`, `commandWindDown`, `OverlayBedtimeMessage`). |
| School days / Weekend | **Hari sekolah** / **Akhir pekan** | Shipped schedule labels (`stSchoolDays`, `stWeekend`). **Weekend wording pending `#1058` / ADR-0075 design review**; do not rename on one screen alone. |
| Extra time / Request extra time | **Waktu tambahan** / **Minta waktu tambahan** | Shipped across Parent, Android, and iOS (`bonusTime`, `alertTitleTimeRequest`, `c01_ask_more_time`, `daily_ask_more_time`). |
| Access request (blocked app) | **Minta akses** | Shipped Child iOS/Android action (`block_request_access`) and Parent `accessRequest*` flow (`19` keys). |
| Grant / Decline | **Berikan** / **Tolak** | Concise action labels for parent decisions. |
| Pair / Paired / Pairing code | **Pasangkan** / **Dipasangkan** / **Kode pemasangan** | Shipped across Parent, Android, iOS, and Windows (`PairingTitle`, `PairingCodeLabel`, `pair_button`). |
| Update / Download / Install | **Perbarui** / **Unduh** / **Pasang** | Standard Indonesian app update and install terms (`Pembaruan` for noun). |
| Save / Cancel / Confirm / Delete / Remove | **Simpan** / **Batal** / **Konfirmasi** / **Hapus** | Standard action buttons. |
| Minute / Hour / Day | **menit** (`mnt`) / **jam** / **hari** | Standard Indonesian time units (never *minit*). |
| Parental consent | **Persetujuan orang tua** | Shipped consent phrasing across Parent and Android (`parentalConsent`). |
| Privacy / Terms / Protection | **Privasi** / **Ketentuan** / **Perlindungan** | Standard legal and status terminology. |
| SOS | **SOS** | Keep **SOS** uppercase across Parent, Android, iOS, and Windows (`OSRA SOS`). |
| Grooming (safety category & potential alert) | **Grooming** *(category)* / **Kemungkinan pendekatan manipulatif** *(title)* | *Existing split tracked separately for safety + ID Bureau review:* `alertCategoryGrooming` ships `Grooming`, `alertBodyGrooming` ships `Kemungkinan grooming terdeteksi…`, and `alertTitleGrooming` ships `Kemungkinan pendekatan manipulatif`. Any revision must preserve uncertainty (`Kemungkinan …`). |
| Wellbeing score | **Kesehatan Digital** *(shipped in `wellbeingScore`)* | *Uncertain term flagged for review:* `wellbeingScore` ships `Kesehatan Digital {score}/100`, which overlaps with Android's Digital Wellbeing brand name. |

---

## Native OS & System Reference Terms (Android / Apple iOS / Windows)

Terms in this table name native operating-system surfaces or settings. Items marked **Reference only** do **not** currently appear in shipped OSRA strings and should not be mistaken for active OSRA keys.

| Platform | English OS Term | Indonesian OS Term (`id`) | Shipped Status & Notes |
| --- | --- | --- | --- |
| Android / iOS | Settings | **Pengaturan** | **Shipped** across Android, iOS, and Parent instructions. |
| Android | Accessibility | **Aksesibilitas** | **Shipped** (`grantAccessibility`, `accessibility_service_label`, `setup_accessibility_settings_unavailable`). |
| Android | Device admin | **Admin perangkat** | **Shipped** (`grantDeviceAdmin`, `c05_grant_device_admin_title`, `pair_pin_body`). |
| Android | Usage access | **Akses penggunaan** | **Shipped** (`grantUsageAccess`, `c05_grant_usage_title`). |
| Android | Display over other apps | **Tampilkan di atas aplikasi lain** | **Shipped** (`grantOverlay`, `c05_grant_overlay_title`). |
| Android | Battery (unrestricted) | **Baterai: tidak dibatasi** / **Tidak ada pembatasan** | **Shipped** (`grantBattery`, `oem_hint_xiaomi_battery`, `battery_drop_notice_body`). |
| Android | Battery optimization | **Pengoptimalan baterai** | **Reference only** (not currently in shipped OSRA strings). |
| Android | Digital Wellbeing | **Kesehatan Digital** | **Reference only** as an OS settings menu name (also appears once in OSRA's `wellbeingScore`, flagged above). |
| Apple iOS | Downtime | **Waktu istirahat** | **Reference only** (not currently in shipped OSRA strings; OSRA ships `Waktu tidur` and `Waktu tenang`). |
| Windows | Windows desktop agent | **PC ini** / **perangkat ini** | **Shipped** in `AgentStrings.id.resx` (`PC ini` on overlays and pairing refusals; `perangkat ini` in `PairingTitle`). |
