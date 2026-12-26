### API — message previews have no switch of their own (#1981, ADR-0090)
- Previews on phones with OSRA Kids from Google Play follow "Social monitoring" for the app. The family switch, the
  switch per app and `GET`/`PATCH /v1/family/incoming-previews` are removed; no released app used them.
- One server setting, `INCOMING_PREVIEWS_ENABLED`, off everywhere. The production check refuses it.
- Previews are refused for a family in the United States or whose country is not known, also on the test server.
- `POST /v1/social/preview-permission` takes what the phone says about the notice and notification access. A phone that
  has not passed the notice in this pairing gets no permission, so connected children do not change.
- `GET /v1/devices` and `GET /v1/family/me` carry `messagePreviews` per phone: whether the check runs there, and if not, why.
- Migration `0100` adds four columns to `Device`. The old switch columns stay until a later migration.
