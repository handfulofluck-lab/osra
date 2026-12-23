# Production AI releases

One `release-<id>.json` per model set (ADR-0077 D2). `release-2026-12-23.json` is a **candidate**: its
`approvals` are empty, and production must not pin it until all four are filled in. Filling them changes the
record's SHA-256.

| Field | Content |
|---|---|
| `schema`, `release_id` | `osra-ai-release.v1` and the release's name |
| `serving_config` | `{file, sha256}`. Lists the served languages, their model and cut-offs. No hybrid language |
| `models.<tag>` | `archive_key` (`own-model/<tag>-<archive_sha256>.tar.gz`), `archive_sha256`, and `manifest` with all six checkpoint files as `sha256sum` lines (`<digest>  <file>`) |
| `controls` | `{file, sha256}`. Per language: `model_positive`, `model_negative`, `plain_negative`, all synthetic |
| `approvals` | `independent_verification`, `bureau_review`, `security_review`, `release_authorization`: each a link, or `null` until given. `/health/ready` reports `approved: false` while any is `null` |

A `model_positive` must be harmful text the keyword rules miss, and a `model_negative` harmless text they
flag. The engine refuses a set that rules alone could pass, and refuses any language without a set.

The engine reads `OSRA_AI_RELEASE` (file name), `OSRA_AI_RELEASE_SHA256` and `OSRA_AI_RELEASE_BUCKET`.
A change to any part is a new release file. Never edit one that has been deployed: a rollback needs it.
