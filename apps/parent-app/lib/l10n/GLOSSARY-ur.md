# OSRA Urdu Language Bureau Glossary (`ur`, RTL)

**Authority:** Samsung (One UI), Apple (iOS), Google (Android / Digital Wellbeing / Family Link), and Meta official Urdu UI conventions.
**Scope:** Parent app (`app_ur.arb`), Android child (`values-ur/`), iOS child & parent (`ur.lproj/`).
**Direction & Digits (R9 — MANDATORY):** Urdu is **right-to-left (RTL)**. Always use **Western digits (`0-9`)** on every surface — NEVER emit Arabic-Indic (`٠-٩`) or Extended Arabic-Indic (`۰-۹`) digits. Keep brand name **OSRA** (or `OSRA` in LTR span) intact.
**Tone:**
- **Parent-facing:** Clear, respectful, calm modern Pakistani Urdu (`آپ` register), matching Google/Samsung Urdu settings UI. Avoid archaic or overly Persianized words when the everyday Urdu smartphone term is standard.
- **Child-facing (ages 8+):** Simple, warm, gentle, easy to read (`تم` / friendly `آپ` — e.g. `اپنے والدین سے اجازت مانگیں`, `آج کا وقت ختم ہو گیا ہے`). Never scary or bureaucratic.

## Core Platform & OSRA Terminology

| English | Urdu (`ur`) | Reference / Notes |
|---|---|---|
| Settings | ترتیبات (سیٹنگز) — use `ترتیبات` consistently | Android / Samsung Urdu standard (`ترتیبات`) |
| Screen Time | اسکرین ٹائم | Apple / Google Urdu standard |
| Digital Wellbeing | ڈیجیٹل فلاح (ڈیجیٹل ویل بینگ) — use `ڈیجیٹل فلاح` | Google Android Urdu standard |
| Notifications | اطلاعات (نوٹیفکیشنز) — use `اطلاعات` consistently | Android / iOS Urdu standard |
| Permissions | اجازتیں | Android / Google Urdu standard |
| Accessibility | رسائی (Accessibility) — use `رسائی کی سہولت` | Android Urdu standard |
| Usage Access | استعمال تک رسائی | Android Urdu standard |
| Device Admin | ڈیوائس ایڈمن | Android Urdu standard |
| Display over other apps | دیگر ایپس کے اوپر دکھائیں | Android Urdu standard |
| Battery optimization | بیٹری کی بہتری | Android Urdu standard |
| Location / Location Services | مقام / مقام کی خدمات | Google / Apple Urdu |
| Lock / Device locked | لاک کریں / ڈیوائس لاک ہے | Standard mobile Urdu |
| Pause / Pause internet | موقوف کریں / انٹرنیٹ روکیں | Clear parent Urdu |
| Downtime / Bedtime | آرام کا وقت / سونے کا وقت | Apple / Google Urdu |
| Daily limit | روزانہ حد | Standard Urdu |
| App limits | ایپ کی حدود | Standard Urdu |
| Web filter / Safe browsing | ویب فلٹر / محفوظ براؤزنگ | Standard Urdu |
| SafeSearch | محفوظ تلاش | Google Urdu (`محفوظ تلاش`) |
| PIN / Parent PIN | پِن / والدین کا پِن | Clear mobile Urdu (or `PIN`) |
| Passcode / Password | پاس کوڈ / پاس ورڈ | Standard mobile Urdu |
| Sign in / Sign out | سائن ان کریں / سائن آؤٹ کریں | Google / Samsung Urdu |
| Sign up / Create account | سائن اپ کریں / اکاؤنٹ بنائیں | Google Urdu |
| Pair / Pairing code | جوڑیں / جوڑنے کا کوڈ | Clear everyday Urdu |
| Unpair / Remove device | رابطہ ختم کریں / ڈیوائس ہٹائیں | Clear everyday Urdu |
| Family / Child / Parent | خاندان / بچہ / والدین | Standard Urdu |
| Alert / Alerts | الرٹ / الرٹس (or `انتباہ`) — use `الرٹ` / `الرٹس` | Clear modern Urdu UI |
| Activity / Activity log | سرگرمی / سرگرمی کی تاریخ | Google Family Link Urdu |
| Request access / Ask for more time | رسائی کی درخواست کریں / مزید وقت مانگیں | Simple child & parent Urdu |
| Allow / Block / Deny | اجازت دیں / بلاک کریں / مسترد کریں | Google / Meta Urdu |
| Approve / Decline | منظور کریں / انکار کریں | Standard Urdu |
| SOS / Emergency | SOS / ہنگامی حالت | Keep `SOS` |
| Ring device / Play sound | ڈیوائس پر گھنٹی بجائیں / آواز چلائیں | Clear mobile Urdu |
| Geofence / Safe zone | محفوظ علاقہ | Plain parent-friendly Urdu |
| Protection status | تحفظ کی صورتحال | Standard Urdu |
| VPN / DNS / Wi-Fi | VPN / DNS / Wi-Fi | Keep standard acronyms |
| Two-factor authentication (MFA) | دو مرحلہ توثیق | Google Urdu |
| Privacy Policy / Terms of Service | رازداری کی پالیسی / سروس کی شرائط | Google / Apple Urdu |
| Delete account | اکاؤنٹ حذف کریں | Google Urdu |
| Retry / Try again | دوبارہ کوشش کریں | Standard Urdu |
| Cancel / Save / Done / Continue | منسوخ کریں / محفوظ کریں / مکمل / جاری رکھیں | Standard Urdu |
| Back / Next / Close | واپس / اگلا / بند کریں | Standard Urdu |
| Online / Offline | آن لائن / آف لائن | Standard Urdu |
| Cyberbullying | آن لائن ہراسانی | Clear parent Urdu |
| Hate speech | نفرت انگیز کلام | Standard Urdu |
| Violence | تشدد | Standard Urdu |
| Self-harm | خود کو نقصان پہنچانا | Standard Urdu |
| Grooming | آن لائن ورغلانا | Plain, accurate parent Urdu |
| Sexual content | غیر اخلاقی مواد | Standard respectful Urdu |
| Substance use | منشیات کا استعمال | Standard Urdu |

## Plural & Formatting Rules (`ur`)
- Urdu uses ICU `one` and `other` (plus `=0` / `=1` where English has them).
- **MANDATORY (R9):** Use ONLY Western digits (`0-9`). Never use `۰-۹` or `٠-٩`.
- Always preserve all ICU placeholders (`{name}`, `{count}`, etc.) and Android/iOS format specifiers (`%1$s`, `%1$d`, `%@`, `%d`) verbatim.
- Avoid unnecessary English words when a clear Urdu word exists, while keeping standard tech acronyms (`OSRA`, `VPN`, `DNS`, `Wi-Fi`, `GPS`, `QR`, `SMS`, `SOS`, `PIN`).
