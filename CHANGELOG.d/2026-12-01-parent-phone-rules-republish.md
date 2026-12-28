### API — a verified or changed parent phone refreshes the child's Call-a-parent contacts (#1394 review)
- When `/v1/auth/phone/confirm` verifies or changes a parent's phone, every child in the family gets its
  rules version bumped and republished, so the `parentCall` contact projection reaches the child on its
  next sync instead of waiting for an unrelated rules save.
- A child without a ruleset row is skipped (it serves defaults). A republish failure is logged and never
  turns a confirmed phone into an error for the parent.
- Tests: family with two children bumps both and republishes only the one with a row; an empty family
  writes nothing.
