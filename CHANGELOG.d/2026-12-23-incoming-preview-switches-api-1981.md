### API — switches for incoming message previews, off by default (#1981, ADR-0076)
- Two new switches, both off for every existing and new family: one for the family (`Family.incomingPreviewsEnabled`, with a version number) and one per child and app (`RuleSet.incomingPreviews`). Migration `0072_incoming_previews`.
- `GET` and `PATCH /v1/family/incoming-previews`: every adult can read the family switch, only the owner can change it. A change made from an old screen answers 409 and changes nothing.
- A rules save that does not know the new switches keeps them as stored. Turning an app on needs the current rules version, the current family version and the family switch on. Turning one off does not need the family version.
- `POST /v1/social/scan` refuses a notification preview from the Play edition of OSRA Kids with `incoming_previews_off` while either switch is off, before any analysis, counting or storage, and checks again before storing a flagged result.
- OSRA Kids Full, screen captures and SMS keep their current rules. No released Play build sends previews, so nothing changes for families yet.
