### Server — no calls and no text messages from families in the United States (#1372)
- The activity route of OSRA Kids Full no longer stores `call` and `sms` rows when the family's region or time zone
  says United States. Every other row in the same upload is kept. The Google Play edition never sends such rows.
- The "unknown contact" alert, which carries the other number, is refused for the same families.
