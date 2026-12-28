### API — "Not concerning" feedback reports what it actually muted (#1531)
- `POST /v1/social/events/:id/feedback` now returns `mute: { kind }`: `sender_muted` when a business sender was muted, `template_suppressed` when a person's template was muted for seven days, `no_mute` when the vote wrote nothing, and `null` on a "Concerning" vote, which undoes a mute rather than creating one.
- The field reports what the route applied, not what it intended: a chat contact with no usable template writes no mute and therefore reports `no_mute`.
- Additive and ignored by existing clients. The parent line that consumes it ships separately, with the wording the Bureaus approve.
