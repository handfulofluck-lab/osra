# OSRA Language Bureau Glossary — Bahasa Melayu (`ms`)

- **Android resource directory:** `values-ms`
- **CLDR plural categories:** `other`
- **Script direction:** `LTR`
- **Reference platforms:** Samsung One UI (ms-MY), Google Android / Digital Wellbeing (ms-MY), Apple iOS / Screen Time (ms-MY), Meta Family Center (ms-MY)

## Style Rules

- Use natural, standard Malaysian Malay (ms-MY) matching Samsung, Google Android, Apple iOS, and Meta Family Center Malaysia terminology.
- Strictly avoid Indonesian vocabulary or spelling (NO Pengaturan, Setelan, Izin, Notifikasi, Perangkat, Kata sandi, Baterai, Menit, Blokir, Unduh, Perbarui, Konfirmasi, Aksesibilitas, Jadwal, Jeda).
- Parent app tone: clear, calm, respectful, direct ('anda' for parent where pronoun is needed; natural concise verbs on buttons/labels).
- Child-facing Android strings: warm, simple, clear, reassuring, suitable for ages 8+ ('anda' or friendly direct imperative / 'ibu bapa anda' for 'your parent'). Never scary or technical.
- Keep brand and product names unchanged: OSRA, OSRA Kids, Android, iPhone, iPad, iOS, Windows, macOS, Samsung, Google, Apple, WhatsApp, Instagram, TikTok, Snapchat, YouTube, Discord, Telegram, Chrome, Safari, QR, PIN, SOS, VPN, DNS, SMS, URL.
- Use Western digits (0-9) everywhere. Preserve all {placeholders}, ICU plural syntax, and %1$s / %1$d format specifiers verbatim.
- Keep button labels, tab labels, and chip labels concise so they fit 320px viewports without truncation or overflow.

## Standard Terms

| English | Approved Term | Platform Reference | Notes |
|---|---|---|---|
| Settings | **Tetapan** | Samsung One UI / Google Android / Apple iOS (ms-MY) | Universal Malaysian OS term. |
| Screen time | **Masa skrin** | Apple iOS / Google / Meta (ms-MY) | Standard Malaysian equivalent for Screen Time. |
| Digital Wellbeing | **Kesejahteraan Digital** | Google Android / Samsung (ms-MY) | Official Malaysian Android/Samsung menu name. |
| Notifications | **Pemberitahuan** | Google Android / Samsung / Apple iOS (ms-MY) | Standard across all Malaysian OS UIs. |
| Permissions | **Kebenaran** | Google Android / Samsung / Apple iOS (ms-MY) | Standard ('Kebenaran apl', 'Berikan kebenaran'). |
| Accessibility | **Kebolehcapaian** | Google Android / Samsung / Apple iOS (ms-MY) | Official Malaysian Android/iOS Settings name. |
| Device admin | **Pentadbir peranti** | Google Android / Samsung (ms-MY) | Official Malaysian Android Device Administrator name. |
| Usage access | **Akses penggunaan** | Google Android / Samsung (ms-MY) | Official Malaysian Android permission name. |
| Battery optimization | **Pengoptimuman bateri** | Google Android / Samsung (ms-MY) | Official Malaysian Android battery setting name. |
| Display over other apps | **Papar di atas apl lain** | Google Android / Samsung (ms-MY) | Official Malaysian Android overlay permission name. |
| Location | **Lokasi** | Google / Samsung / Apple (ms-MY) | Standard. |
| Lock / Unlock | **Kunci / Buka kunci** | Google / Samsung / Apple (ms-MY) | Standard ('Kunci peranti', 'Dikunci'). |
| Pause / Resume | **Jeda / Sambung semula** | Google / Apple (ms-MY) | Standard ('Tangguh sementara' or 'Henti sementara' for Pause device, 'Sambung semula' for Resume; prefer 'Henti sementara' / 'Sambung semula' to stay unmistakably Malaysian). |
| Block / Blocked / Allow / Allowed | **Sekat / Disekat / Benarkan / Dibenarkan** | Google / Samsung / Apple / Meta (ms-MY) | Standard Malaysian terminology (never 'Blokir' or 'Izinkan'). |
| App / Apps | **Apl / Aplikasi** | Google Android / Apple iOS (ms-MY) | 'Apl' for compact buttons/labels (Google Android ms-MY standard), 'aplikasi' acceptable in full sentences. |
| Device / Devices | **Peranti** | Google / Samsung / Apple (ms-MY) | Always 'Peranti' (never 'Perangkat'). |
| Parent / Guardian | **Ibu bapa / Penjaga** | OSRA / Meta / Google (ms-MY) | Standard Malaysian phrasing. |
| Child / Children | **Anak / Kanak-kanak** | OSRA / Google Family Link (ms-MY) | 'Anak' for the parent's child, 'kanak-kanak' for general children. |
| Family | **Keluarga** | OSRA / Google / Apple (ms-MY) | Standard. |
| Sign in / Sign out / Sign up | **Log masuk / Log keluar / Daftar** | Google / Apple / Meta (ms-MY) | Standard Malaysian auth labels. |
| Password | **Kata laluan** | Google / Apple / Samsung (ms-MY) | Always 'Kata laluan' (never 'Kata sandi'). |
| PIN | **PIN** | Google / Samsung / Apple (ms-MY) | Always 'PIN'. |
| Two-factor authentication / MFA | **Pengesahan dua faktor** | Google / Apple / Meta (ms-MY) | Standard. |
| Alert / Alerts | **Amaran** | Google / Apple / OSRA (ms-MY) | Standard for safety alerts (distinct from OS 'Pemberitahuan'). |
| Schedule / Bedtime / Downtime | **Jadual / Waktu tidur / Waktu rehat** | Google / Apple (ms-MY) | Malaysian spelling is 'Jadual' (never 'Jadwal'). |
| Extra time / Request extra time | **Masa tambahan / Minta masa tambahan** | Google / Apple (ms-MY) | Natural Malaysian phrasing. |
| Grant / Decline | **Berikan / Tolak** | Google / Apple / OSRA (ms-MY) | Concise button labels. |
| Pair / Paired / Pairing code | **Gandingkan / Digandingkan / Kod gandingan** | Google / Samsung / Apple (ms-MY) | Standard Malaysian device pairing terms ('Pautkan' for linking accounts). |
| Update / Download / Install | **Kemas kini / Muat turun / Pasang** | Google Play / Android (ms-MY) | Standard Malaysian Play Store terms. |
| Save / Cancel / Confirm / Delete / Remove | **Simpan / Batal / Sahkan / Padam / Alih keluar** | Google / Samsung / Apple (ms-MY) | Standard Malaysian action buttons ('Padam' for Delete, 'Alih keluar' for Remove). |
| Minute / Hour / Day | **minit / jam / hari** | CLDR ms | Standard Malaysian time units (never 'menit'). |
| Parental consent | **Persetujuan ibu bapa** | Google / Apple (ms-MY) | Standard Malaysian consent phrase. |
| Privacy / Terms | **Privasi / Terma** | Google / Apple / Meta (ms-MY) | Standard ('Terma perkhidmatan', 'Dasar privasi'). |
| Protection | **Perlindungan** | OSRA / Google / Samsung (ms-MY) | Standard. |

## Banned Terms (Cross-Language Bleed Guard)

| Pattern | Reason |
|---|---|
| `\bpengaturan\b` | Indonesian term for Settings; use 'Tetapan' in Malay. |
| `\bsetelan\b` | Indonesian term for Settings; use 'Tetapan' in Malay. |
| `\bnotifikasi\b` | Indonesian term for Notification; use 'Pemberitahuan' in Malay. |
| `\bperangkat\b` | Indonesian term for Device; use 'Peranti' in Malay. |
| `\bkata sandi\b` | Indonesian term for Password; use 'Kata laluan' in Malay. |
| `\bsandi\b` | Indonesian term for Password; use 'Kata laluan' in Malay. |
| `\bmenit\b` | Indonesian spelling of minute; use 'minit' in Malay. |
| `\bbaterai\b` | Indonesian spelling of battery; use 'bateri' in Malay. |
| `\baksesibilitas\b` | Indonesian term for Accessibility; use 'Kebolehcapaian' in Malay. |
| `\bunduh\b` | Indonesian term for Download; use 'Muat turun' in Malay. |
| `\bperbarui\b` | Indonesian term for Update; use 'Kemas kini' in Malay. |
| `\bpembaruan\b` | Indonesian term for Update; use 'Kemas kini' in Malay. |
| `\bblokir\b` | Indonesian term for Block; use 'Sekat' in Malay. |
| `\bkonfirmasi\b` | Indonesian term for Confirm; use 'Sahkan' in Malay. |
| `\bjadwal\b` | Indonesian spelling of Schedule; use 'Jadual' in Malay. |
| `\bizin\b` | Indonesian term for Permission; use 'Kebenaran' in Malay. |
| `\bizinkan\b` | Indonesian verb for Allow; use 'Benarkan' in Malay. |
| `\bdiizinkan\b` | Indonesian verb for Allowed; use 'Dibenarkan' in Malay. |
| `\badmin perangkat\b` | Indonesian term for Device admin; use 'Pentadbir peranti' in Malay. |
| `\bautentikasi\b` | Indonesian term for Authentication; use 'Pengesahan' in Malay. |
