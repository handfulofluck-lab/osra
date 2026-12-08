# OSRA Language Bureau Glossary — Bahasa Indonesia (`id`)

- **Android resource directory:** `values-in`
- **CLDR plural categories:** `other`
- **Script direction:** `LTR`
- **Reference platforms:** Samsung One UI (id-ID), Google Android / Digital Wellbeing (id-ID), Apple iOS / Screen Time (id-ID), Meta Family Center (id-ID)

## Style Rules

- Use natural, contemporary Indonesian (id-ID) matching Samsung, Google Android, Apple iOS, and Meta Family Center terminology.
- Parent app tone: clear, calm, respectful, direct ('Anda' for parent where pronoun is needed, or natural impersonal imperative in buttons/labels; avoid stiff bureaucratic prose).
- Child-facing Android strings: warm, simple, clear, reassuring, suitable for ages 8+ ('kamu' for child, 'orang tuamu' for 'your parent'). Never scary or technical.
- Keep brand and product names unchanged: OSRA, OSRA Kids, Android, iPhone, iPad, iOS, Windows, macOS, Samsung, Google, Apple, WhatsApp, Instagram, TikTok, Snapchat, YouTube, Discord, Telegram, Chrome, Safari, QR, PIN, SOS, VPN, DNS, SMS, URL.
- Use Western digits (0-9) everywhere. Preserve all {placeholders}, ICU plural syntax, and %1$s / %1$d format specifiers verbatim.
- Keep button labels, tab labels, and chip labels concise so they fit 320px viewports without truncation or overflow.

## Standard Terms

| English | Approved Term | Platform Reference | Notes |
|---|---|---|---|
| Settings | **Pengaturan** | Samsung One UI / Apple iOS / Meta (id-ID) | Use 'Pengaturan' consistently (most widely recognized across Samsung, iOS, Meta; Android stock sometimes uses 'Setelan', prefer 'Pengaturan' for OSRA and Samsung/iOS parity). |
| Screen time | **Durasi layar** | Apple iOS / Meta (id-ID) | Natural, concise equivalent for 'Screen time' ('Waktu layar' also understood; standardize on 'Durasi layar'). |
| Digital Wellbeing | **Kesehatan Digital** | Google Android / Samsung (id-ID) | Official Android/Samsung menu name in Indonesia. |
| Notifications | **Notifikasi** | Google Android / Samsung / Apple iOS (id-ID) | Standard across all Indonesian OS UIs. |
| Permissions | **Izin** | Google Android / Samsung / Apple iOS (id-ID) | Standard ('Izin aplikasi', 'Berikan izin'). |
| Accessibility | **Aksesibilitas** | Google Android / Samsung / Apple iOS (id-ID) | Official Android Settings section name. |
| Device admin | **Admin perangkat** | Google Android / Samsung (id-ID) | Official Android Device Administrator name. |
| Usage access | **Akses penggunaan** | Google Android / Samsung (id-ID) | Official Android Settings permission name. |
| Battery optimization | **Pengoptimalan baterai** | Google Android / Samsung (id-ID) | Official Android battery setting name. |
| Display over other apps | **Tampilkan di atas aplikasi lain** | Google Android / Samsung (id-ID) | Official Android overlay permission name. |
| Location | **Lokasi** | Google / Samsung / Apple (id-ID) | Standard across all platforms. |
| Lock / Unlock | **Kunci / Buka kunci** | Google / Samsung / Apple (id-ID) | Standard ('Kunci perangkat', 'Terkunci'). |
| Pause / Resume | **Jeda / Lanjutkan** | Google / Samsung / Apple (id-ID) | Standard ('Jeda perangkat', 'Lanjutkan'). |
| Block / Blocked / Allow / Allowed | **Blokir / Diblokir / Izinkan / Diizinkan** | Google / Samsung / Apple / Meta (id-ID) | Standard across all Indonesian apps. |
| App / Apps | **Aplikasi** | Google / Samsung / Apple (id-ID) | Always 'Aplikasi' (not 'Apl'). |
| Device / Devices | **Perangkat** | Google / Samsung / Apple (id-ID) | Always 'Perangkat' (not 'Peranti'). |
| Parent / Guardian | **Orang tua / Wali** | OSRA / Meta Family Center (id-ID) | Standard ('orang tua', 'wali'). |
| Child / Children | **Anak** | OSRA / Google Family Link (id-ID) | Standard ('anak', 'anak-anak' when explicitly plural). |
| Family | **Keluarga** | OSRA / Google / Apple (id-ID) | Standard. |
| Sign in / Sign out / Sign up | **Masuk / Keluar / Daftar** | Google / Apple / Meta (id-ID) | Concise standard auth labels. |
| Password | **Kata sandi** | Google / Apple / Samsung (id-ID) | Always 'Kata sandi' (never 'Kata laluan'). |
| PIN | **PIN** | Google / Samsung / Apple (id-ID) | Always 'PIN'. |
| Two-factor authentication / MFA | **Autentikasi dua faktor** | Google / Apple / Meta (id-ID) | Standard. |
| Alert / Alerts | **Peringatan** | Google / Apple / OSRA (id-ID) | Standard for safety alerts (distinct from OS 'Notifikasi'). |
| Schedule / Bedtime / Downtime | **Jadwal / Waktu tidur / Waktu istirahat** | Google Family Link / Apple Screen Time (id-ID) | Natural parent/child phrasing. |
| Extra time / Request extra time | **Waktu tambahan / Minta waktu tambahan** | Google Family Link / Apple Screen Time (id-ID) | Clear and natural. |
| Grant / Decline | **Berikan / Tolak** | Google / Apple / OSRA (id-ID) | Concise button labels. |
| Pair / Paired / Pairing code | **Pasangkan / Terpasang / Kode pemasangan** | Google / Samsung / Apple (id-ID) | Standard device pairing terms. |
| Update / Download / Install | **Perbarui / Unduh / Pasang** | Google Play / Android (id-ID) | Standard Indonesian Play Store terms. |
| Save / Cancel / Confirm / Delete / Remove | **Simpan / Batal / Konfirmasi / Hapus** | Google / Samsung / Apple (id-ID) | Standard action buttons. |
| Minute / Hour / Day | **menit / jam / hari** | CLDR id | Standard Indonesian time units (never 'minit'). |
| Parental consent | **Persetujuan orang tua** | Google Family Link / Apple (id-ID) | Standard legal/UX consent phrase. |
| Privacy / Terms | **Privasi / Ketentuan** | Google / Apple / Meta (id-ID) | Standard. |
| Protection | **Perlindungan** | OSRA / Google / Samsung (id-ID) | Standard. |

## Banned Terms (Cross-Language Bleed Guard)

| Pattern | Reason |
|---|---|
| `\btetapan\b` | Malaysian Malay term for Settings; use 'Pengaturan' in Indonesian. |
| `\bkebenaran\b` | Malaysian Malay term for Permission (means 'truth' in Indonesian); use 'Izin'. |
| `\bpemberitahuan\b` | Prefer 'Notifikasi' for OS notifications in Indonesian. |
| `\bperanti\b` | Malaysian Malay term for Device; use 'Perangkat' in Indonesian. |
| `\bkata laluan\b` | Malaysian Malay term for Password; use 'Kata sandi' in Indonesian. |
| `\bminit\b` | Malaysian Malay spelling of minute; use 'menit' in Indonesian. |
| `\bbateri\b` | Malaysian Malay spelling of battery; use 'baterai' in Indonesian. |
| `\bkebolehcapaian\b` | Malaysian Malay term for Accessibility; use 'Aksesibilitas' in Indonesian. |
| `\bmuat turun\b` | Malaysian Malay term for Download; use 'Unduh' in Indonesian. |
| `\bkemas kini\b` | Malaysian Malay term for Update; use 'Perbarui' / 'Pembaruan' in Indonesian. |
| `\bsekat\b` | Malaysian Malay term for Block; use 'Blokir' in Indonesian. |
| `\blog masuk\b` | Malaysian Malay term for Sign in; use 'Masuk' in Indonesian. |
| `\blog keluar\b` | Malaysian Malay term for Sign out; use 'Keluar' in Indonesian. |
| `\bpentadbir peranti\b` | Malaysian Malay term for Device admin; use 'Admin perangkat' in Indonesian. |
