### Android child lock and block screens — OSRA brand block and slogan (#829, U30)
- Moved `LockActivity` and legacy `BlockScreen` onto `OsraTheme` (light and dark, no red), adding the 72 dp OSRA brand block (`brand_header`), 56 dp `tint` state badge (padlock / crossed signal), calm `tint` emergency note box (`Emergency calls still work.`), and the 40 dp hairline + slogan (`Safe devices, peaceful homes.` / Arabic Bureau wording) + plain non-clickable `osratech.com` footer.
- Updated `BlockedAppScreen` (C-02) to display the OSRA brand tile beside `brand_header` and the hairline + slogan + `osratech.com` footer underneath the emergency note, keeping all existing `#1179` cards and actions unchanged.
- Documented the slogan and its allowed/disallowed surfaces in `docs/design/BRAND.md` (§7).
