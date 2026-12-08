### Parent — a bedtime typed with Arabic-Indic digits is accepted (#771)
- `parseTime` in the Rules editor normalises Arabic-Indic (٠–٩) and Extended Arabic-Indic (۰–۹) digits before parsing, so `٢٢:٣٠`, `۲۲:۳۰` and `22:30` all mean the same time. Display stays Western; only the typed value is folded.
- Covers the one parent-side field where the helper was missing; the sign-in, MFA, re-auth and age fields already normalise. The iOS pairing-code field has no digit helper yet and is flagged for its owner.
