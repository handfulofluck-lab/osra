### API — the permission answer says that a repeated message raises no second alert (#1981, ADR-0076)
- `POST /v1/social/preview-permission` also returns `repeatsKnown: true`. A phone that isn't sure whether it checked a message before a restart sends it again only to a server that says so. Older apps ignore the field.
