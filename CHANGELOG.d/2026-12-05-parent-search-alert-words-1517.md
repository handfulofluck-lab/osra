### Parent app — flagged-search alerts open straight to the decrypted search words (#1517)
- Opening a flagged-search alert (`bodyKey: alertBodySearchFlagged`) in the parent app now loads `GET /v1/alerts/:id/searches` and displays the vault-decrypted search words directly inside Alert detail (in both English and Arabic, with localized `alertBodySearchFlagged`).
- Later searches throttled inside the same 5-minute window appear in the same alert detail under a count heading, while alerts-only guardians without `social` permission receive the calm permission notice instead of decrypted words.
