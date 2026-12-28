### WhatsApp sender: default Graph API version v25.0 (#1689)
- **Server (`services/api`):** `DEFAULT_WHATSAPP_META_API_VERSION` moves from `v20.0`, which Meta has retired, to `v25.0`, the version the staging task definition already sets (`infra/terraform/env/ecs.tf`). Only a deployment that leaves `WHATSAPP_META_API_VERSION` unset is affected; an explicit setting is still honoured. Staging sets `v25.0` explicitly, so this changes nothing there.
- **Setting:** `WHATSAPP_META_API_VERSION` (unchanged name and format `v<major>.<minor>`); default when unset is now `v25.0`; staging value `v25.0`.
- **Tests:** `services/api/test/whatsapp-graph-version-default.test.ts` (3 rows). A real send on the new default is not measured here.
