### API — the permission a Play phone needs before it reads a message preview (#1981, ADR-0076)
- `POST /v1/social/preview-permission`: a signed request that names only the phone. It answers one opaque token for each app that is allowed now, and an id that changes when the disclosure must be shown again. OSRA Kids Full gets nothing here and needs nothing.
- The token differs after every accepted change of consent, the family switch or that app's switch, also when everything ends on again. The server keeps the count behind it (`RuleSet.incomingPreviewRevisions`); no save can set it and no answer shows it.
- `POST /v1/social/scan` refuses a Play preview without the current token with `preview_not_current`, before any analysis, and checks again before storing a flagged result. Context lines for such an event need the same token.
- A flagged Play preview is marked on the event (`SocialEvent.origin`). It is never stored as a training sample and never exported. The parent's vote itself is kept.
- A phone with no stored edition is marked when it sends something only OSRA Kids Full can send (`Device.legacyFullSeenAt`). Once `OSRA_STORE_LISTENER_RELEASED=1` is set, a notification item from a phone with neither is refused with `edition_unconfirmed`. The setting is off, so nothing changes for families yet.
- Migration `0072_preview_permission`.
