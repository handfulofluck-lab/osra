# OSRA Turkish Language Bureau Glossary (`tr`, LTR)

**Authority:** Samsung (One UI), Apple (iOS/iPadOS), Google (Android / Digital Wellbeing / Family Link), and Meta official Turkish UI conventions.
**Scope:** Parent app (`app_tr.arb`), Android child (`values-tr/`), iOS child & parent (`tr.lproj/`).
**Digits & Formatting (R9):** Always Western digits (`0-9`). Brand name stays **OSRA** (child app: **OSRA Kids** or **OSRA Çocuk** only where English says "OSRA Kids" — keep **OSRA** intact as brand).
**Tone:**
- **Parent-facing:** Clear, calm, trustworthy, polite second-person (`siz` / `sen` — use natural modern app Turkish polite-imperative/second-person `siz` consistently on Parent screens, matching Apple/Samsung/Google Turkish settings UI).
- **Child-facing (ages 8+):** Simple, warm, non-scary, direct second-person (`sen`: e.g. `Ebeveyninden izin iste`, `Süren doldu`). Never bureaucratic or frightening.

## Core Platform & OSRA Terminology

| English | Turkish (`tr`) | Reference / Notes |
|---|---|---|
| Settings | Ayarlar | Apple / Samsung / Google |
| Screen Time | Ekran Süresi | Apple iOS (`Ekran Süresi`) |
| Digital Wellbeing | Dijital Denge | Google / Samsung Android (`Dijital Denge`) |
| Notifications | Bildirimler | Apple / Samsung / Google |
| Permissions | İzinler | Apple / Samsung / Google |
| Accessibility | Erişilebilirlik | Android / iOS (`Erişilebilirlik`) |
| Usage Access | Kullanım Erişimi | Android (`Kullanım Erişimi`) |
| Device Admin | Cihaz Yöneticisi | Android (`Cihaz Yöneticisi`) |
| Display over other apps | Diğer uygulamaların üzerinde göster | Android standard |
| Battery optimization | Pil optimizasyonu | Android / Samsung |
| Location / Location Services | Konum / Konum Servisleri | Apple / Google |
| Lock / Device locked | Kilitle / Cihaz kilitli | Apple / Samsung |
| Pause / Pause internet | Duraklat / İnterneti duraklat | Google Family Link |
| Downtime / Bedtime | Atıl Süre / Uyku Vakti | Apple (`Atıl Süre`) / Google (`Uyku Vakti`) |
| Daily limit | Günlük sınır | Apple / Google |
| App limits | Uygulama sınırları | Apple (`Uygulama Sınırları`) |
| Web filter / Safe browsing | Web filtresi / Güvenli gezinme | Standard TR |
| SafeSearch | Güvenli Arama | Google (`Güvenli Arama`) |
| PIN / Parent PIN | PIN / Ebeveyn PIN'i | Keep `PIN` uppercase |
| Passcode | Parola | Apple iOS (`Parola`) |
| Password | Şifre | Google / Samsung (`Şifre`) |
| Sign in / Sign out | Giriş yap / Çıkış yap | Standard TR mobile UI |
| Sign up / Create account | Kayıt ol / Hesap oluştur | Standard TR mobile UI |
| Pair / Pairing code | Eşleştir / Eşleştirme kodu | Standard TR (`Eşleştir`) |
| Unpair / Remove device | Eşleştirmeyi kaldır / Cihazı kaldır | Standard TR |
| Family / Child / Parent | Aile / Çocuk / Ebeveyn | Child screens may use `Anne veya baban` / `Ebeveynin` |
| Alert / Alerts | Uyarı / Uyarılar | Standard TR |
| Activity / Activity log | Etkinlik / Etkinlik geçmişi | Google Family Link |
| Request access / Ask for more time | Erişim iste / Ek süre iste | Apple / Google |
| Allow / Block / Deny | İzin ver / Engelle / Reddet | Apple / Samsung / Google |
| Approve / Decline | Onayla / Reddet | Standard TR |
| SOS / Emergency | SOS / Acil Durum | Keep `SOS` |
| Ring device / Play sound | Cihazı çaldır / Ses çal | Google Find My Device |
| Geofence / Safe zone | Güvenli bölge | Plain parent-friendly TR (never jargon) |
| Tamper / Protection status | Koruma durumu / Müdahale | Plain TR |
| VPN / DNS | VPN / DNS | Keep acronyms |
| Two-factor authentication (MFA) | İki faktörlü doğrulama | Apple / Google |
| Privacy Policy / Terms of Service | Gizlilik Politikası / Hizmet Şartları | Standard TR |
| Delete account | Hesabı sil | Apple / Google |
| Retry / Try again | Tekrar dene | Standard TR |
| Cancel / Save / Done / Continue | İptal / Kaydet / Bitti / Devam et | Apple / Google |
| Back / Next / Close | Geri / İleri / Kapat | Apple / Google |
| Online / Offline | Çevrimiçi / Çevrimdışı | Standard TR |
| Cyberbullying | Siber zorbalık | Standard TR |
| Hate speech | Nefret söylemi | Standard TR |
| Violence | Şiddet | Standard TR |
| Self-harm | Kendine zarar verme | Standard TR |
| Grooming | Çevrimiçi istismar / Kötü niyetli yaklaşım | Plain, accurate parent TR |
| Sexual content | Cinsel içerik | Standard TR |
| Substance use | Madde kullanımı | Standard TR |

## Plural & Grammar Rules (`tr`)
- Turkish uses `other` (and optionally `=0` / `=1` where English has explicit `=0` / `=1` clauses in ICU plurals). Note that in Turkish, nouns after numbers stay **singular** (`5 dakika`, `3 cihaz`, NOT `5 dakikalar`).
- Always preserve all ICU placeholders (`{name}`, `{count}`, etc.) and Android/iOS format specifiers (`%1$s`, `%1$d`, `%@`, `%d`) verbatim.
