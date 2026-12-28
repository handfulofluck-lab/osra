# Production AI releases

One `release-<id>.json` per model set (ADR-0077 D2). `release-2026-12-23.json` is a **candidate**: no approval file
names it yet, so the engine does not serve it.

| Field | Content |
|---|---|
| `schema`, `release_id` | `osra-ai-release.v1` and the release's name |
| `serving_config` | `{file, sha256}`. Lists the served languages, their model and cut-offs. No hybrid language |
| `models.<tag>` | `archive_key` (`own-model/<tag>-<archive_sha256>.tar.gz`), `archive_sha256`, and `manifest` with all six checkpoint files as `sha256sum` lines (`<digest>  <file>`) |
| `controls` | `{file, sha256}`. Per language: `model_positive`, `model_negative`, `plain_negative`, all synthetic |

A `model_positive` must be harmful text the keyword rules miss, and a `model_negative` harmless text they
flag. The engine refuses a set that rules alone could pass, and refuses any language without a set.

The engine reads `OSRA_AI_RELEASE` (file name), `OSRA_AI_RELEASE_SHA256`, `OSRA_AI_APPROVAL_SHA256` and
`OSRA_AI_RELEASE_BUCKET`. A change to any part is a new release file. Never edit one that has been deployed: a
rollback needs it.

## Approval

The approval is a file of its own, because the record is inside the image and so cannot name the image. It is stored
as `own-model/approvals/<sha256 of the file>.json` in the release store. The engine does not serve without it, and
there is no override.

| Field | Content |
|---|---|
| `schema` | `osra-ai-approval.v1` |
| `subject` | A string that holds the exact JSON text the reviewers approved: `schema` (`osra-ai-subject.v1`), `repository`, `source_commit`, `environment`, `region`, `release_file`, `release_sha256`, `serving_config_sha256`, `image_repository`, `image_digest`, `platform` |
| `subject_sha256` | SHA-256 of that string. Every review names it |
| `reviews` | `independent_verification`, `bureau_review`, `security_review`, `release_authorization`: four different comment links in this repository |

Order: freeze the record, build the image, write the subject, prove it, collect the four reviews, store the approval,
deploy. The engine checks the record and that four different reviews are named.
`scripts/check-ai-approval.mjs` reads the four comments before every production apply, and compares the image that runs.

A review is a comment on #1963, never edited afterwards. It holds this line, outside quotes and code, and ends with the
signer: `AI-release-approved: <role> <subject_sha256>`, then `— <Name>`. The record's author cannot give one, and no
member gives two. `AI-release-withdrawn: <subject_sha256>` stops the release.

**Proof before approval:** run `python -m production_scoring` in a one-off task with the same image, role and
settings. It loads the real models, runs the record's synthetic controls, prints one JSON line and exits. It opens no
port and needs no approval.
