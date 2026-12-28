# Own-Model Alarm Levels (#1137) and Approved v11 Staging Routing

> The default serving config remains `services/ai-engine/serving-v9-v9b.json` (SHA-256 `b6ee77c288a403a6cafa8676fd9e4b8aaa1ce692f8e81b54160f69090b33025b`).
> `services/ai-engine/serving-v11-swap-prep.json` is opt-in behind `OSRA_OWN_MODEL_SERVING_CONFIG` + `OSRA_OWN_MODEL_SERVING_CONFIG_SHA256`.

## 1. Per-Language Live Alarm Levels (Issue #1137)

The live alarm cut-offs agreed under `#1137` (deployed 26 Nov 2026 on `osra-staging-qa-ai-engine:11`, replacing the 23 Nov over-high `0.98`/`0.995` cut-offs) are preserved verbatim in `services/ai-engine/serving-v11-swap-prep.json`:

| Language | `cyberbullying` | `self_harm` | `grooming` | `violence` | `sexual_content` | `substance_use` | `hate_speech` | Source / Notes |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| `en` | **0.70** | 0.50 | **0.70** | 0.50 | 0.50 | 0.50 | **0.65** | Lowered 26 Nov (#1137) from 0.98 / 0.995 / 0.95 |
| `ar` | 0.50 | 0.50 | 0.50 | **0.87** | 0.50 | 0.50 | **0.93** | Unchanged since 23 Nov (#1137) |
| `fr` | 0.50 | 0.50 | 0.50 | 0.50 | 0.50 | 0.50 | 0.50 | Unchanged; stays on `v9b` + GPT OSS hybrid |
| `id` | **0.50** | 0.50 | 0.50 | 0.50 | 0.50 | 0.50 | **0.50** | Lowered 26 Nov (#1137) from 0.58 / 0.69 |
| `ms` | 0.50 | 0.50 | 0.50 | 0.50 | 0.50 | 0.50 | **0.60** | Lowered 26 Nov (#1137) from 0.98 |
| `tr` | 0.50 | 0.50 | **0.60** | **0.65** | 0.50 | 0.50 | 0.50 | Lowered 26 Nov (#1137) from 0.96 / 0.995 |
| `ur` | 0.50 | 0.50 | 0.50 | 0.50 | 0.50 | 0.50 | **0.90** | Lowered 26 Nov (#1137) from 0.98 |

Severity mapping remains unchanged (`own_model_service.py`): unflagged -> `info`, flagged with top flagged score `< 0.85` -> `warning`, flagged with top flagged score `>= 0.85` -> `critical`.

### Gambling, the eighth class (#1637): format only, no level set

A checkpoint may have the seven classes above, or those seven plus `gambling` in last place. The serving config names the eight-class tags, and every language on such a tag must have a `gambling` cut-off:

```json
"labels_by_tag": { "v11": ["cyberbullying", "self_harm", "grooming", "violence", "sexual_content", "substance_use", "hate_speech", "gambling"] }
```

- A tag that is not named stays on seven classes. Neither merged config names one, so nothing changes today.
- No gambling cut-off is proposed here. The levels need a trained model, measured results and the maintainer's agreement.
- Gambling alone is a `warning`, whatever its score. With a flagged self-harm, grooming or violence score at 0.85 or more the result stays `critical`.
- Release order: the API first, then the engine with an eight-class config. An older API reads an eight-class reply as "unavailable".

## 2. Approved Staging v11 Per-Language Routing (#1305 `7328509743`, #1206)

File: `services/ai-engine/serving-v11-swap-prep.json`
Canonical LF SHA-256: `2a81438f994ef84c07128c381d1d2c41dd57d57423fe23580093277d83c99d9f`

K31-Mac's independent rescore (`#1305` `7326864985`) matched all 24 comparisons within `0.043` pp (limit `0.5` pp). Claude approved staging rollout (`#1305` `7328509743`) for **`en`, `id`, `ms` -> `v11`** with `ar`/`fr` staying on `v9b`, `tr`/`ur` staying on `v9`, and live `#1137` alarm levels unchanged:

| Language | Staging Model | Hybrid Second-Look | Rationale (#1305 `7328509743`, rescore `7326864985`) |
|---|---|---|---|
| `en` | **`v11`** | No | Approved staging rollout; independent rescore PASS (`87.73%/13.33%` Test D, `89.29%/9.29%` Bureau) |
| `id` | **`v11`** | No | Approved staging rollout; independent rescore PASS (`65.73%/11.73%` Test D, `94.29%/8.57%` Bureau) |
| `ms` | **`v11`** | No | Approved staging rollout; independent rescore PASS (`58.16%/8.82%` Test D, `92.14%/11.43%` Bureau) |
| `ar` | `v9b` | No | Stays on `v9b` |
| `fr` | `v9b` | **Yes (`hybrid_second_look_langs: ["fr"]`)** | Stays on `v9b` paired with Frankfurt GPT OSS (`openai.gpt-oss-20b-1:0`) via `requires_hybrid_second_look` when `OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED=1` (or in `OSRA_STAGING_QA_ENGINE=both` windows) |
| `tr` | `v9` | No | Stays on `v9` |
| `ur` | `v9` | No | Stays on `v9` |

`own_model_service.py`, `staging_own_model.py`, `staging_qa.py`, `stagingProviderOutcomes.ts`, and `staging_model_archives.tf` also accept `v11b` so any future approved `v11b` config needs only a JSON + SHA pin update.

### ADR-0046 Boundary Preserved

- Stockholm consented staging mode (`OSRA_STAGING_AI_ALL_CHILDREN=1`) remains strictly Stockholm own-model only under ADR-0046 and **never** calls Bedrock (setting `OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED=1` alongside `OSRA_STAGING_AI_ALL_CHILDREN=1` fails closed in both API and collector).
- `hybrid_second_look_langs` (`["fr"]`) is validated by `own_model_service.load_serving_config()`, exposed on `/health/own-model`, and wired into `staging_qa._provider_receipts()` via `staging_qa.requires_hybrid_second_look(lang, config)` behind the explicit default-off opt-in `OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED=1` for expiring staging fixture/synthetic-pair windows (`OSRA_STAGING_QA_ENGINE=own`), with a French-only outbound dispatch allowlist (`HYBRID_SECOND_LOOK_DISPATCH_LANGS = {"fr"}`).
- When opted in within an approved expiring fixture window with a serving config listing `"fr"` in `hybrid_second_look_langs`, only French (`fr`) invokes Frankfurt GPT OSS (`openai.gpt-oss-20b-1:0`) through the pinned Frankfurt Bedrock VPC endpoint (`MAX_INFERENCE_SECONDS` = 2 s cap), returning independent `own` (`eu-north-1`) and `bedrock` (`eu-central-1`) per-provider receipts on the same `trace_id` with `hybrid_second_look: true` (`SocialEvent.path = "hybrid_second_look"`). Non-French languages (`en`, `ar`, `id`, `ms`, `tr`, `ur`) never invoke Bedrock.
- Extending hosted hybrid second-look to broader consented staging (`OSRA_STAGING_AI_ALL_CHILDREN=1`) would require a separate architecture/policy decision updating ADR-0046.

## 3. Staging Rollout Inputs (AWS Operator Only — Claude or Codex)

1. Publish the merged `main` commit via `.github/workflows/staging-qa-analyzer-publish.yml` (`osra-staging/qa-ai-engine:<main-sha>`).
2. Ensure verified `own-model/v11.tar.gz` is present in the private Stockholm `staging_model_archives` bucket alongside `v9.tar.gz` and `v9b.tar.gz` (`v11b` stays `null` — only 3 checkpoints load).
3. Supply `v11_sha256`, `v11_model_sha256`, `thresholds_sha256 = "2a81438f994ef84c07128c381d1d2c41dd57d57423fe23580093277d83c99d9f"`, `serving_config_path = "serving-v11-swap-prep.json"`, and `serving_config_sha256 = "2a81438f994ef84c07128c381d1d2c41dd57d57423fe23580093277d83c99d9f"` in `var.staging_qa_model_archives` (producing `OSRA_OWN_MODEL_PRELOAD_TAGS=v11,v9,v9b`).
4. Note: `v11` / `v11b` remain staging/research checkpoints until written legal review covers licence-unclear training sources (#1206).
