# Own-Model Alarm Levels (#1137) and v11/v11b Swap-Prep Routing

> **HOLD — DO NOT ENABLE LIVE BEFORE ALL PRE-SWAP GATES PASS.**
> The default live staging config remains `services/ai-engine/serving-v9-v9b.json` (SHA-256 `b6ee77c288a403a6cafa8676fd9e4b8aaa1ce692f8e81b54160f69090b33025b`).
> `services/ai-engine/serving-v11-swap-prep.json` is strictly opt-in behind `OSRA_OWN_MODEL_SERVING_CONFIG` + `OSRA_OWN_MODEL_SERVING_CONFIG_SHA256`.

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

## 2. Candidate v11 / v11b Swap-Prep Per-Language Routing

File: `services/ai-engine/serving-v11-swap-prep.json`
Canonical LF SHA-256: `244f5e0e56a5d2a722bd2712d6179bc645b1c41a0de56eb28b0b6dcc277b3f9c`

| Language | Candidate Model | Hybrid Second-Look | Rationale (27 Nov rescore reports, #1206) |
|---|---|---|---|
| `en` | `v11b` (1-line toggle to `v11`) | No | `v11` / `v11b` improve over `v9`; changing `"en": "v11b"` to `"en": "v11"` + updating SHA-256 toggles cleanly |
| `ar` | `v11b` | No | Best Arabic scores across Test C, H2, and Test D |
| `id` | `v11` | No | Strong gain over `v9` on Test D |
| `ms` | `v11` | No | `v11` gained strongly over `v9`; `v11b` regressed on Malay, so `ms` stays on `v11` |
| `ur` | `v11b` | No | `v11b` dropped the noisy Urdu batch and recovered above `v9` on Test D and pilot |
| `tr` | `v9` | No | Stays on `v9` |
| `fr` | `v9b` | **Yes (`hybrid_second_look_langs: ["fr"]`)** | Stays on `v9b` paired with Frankfurt GPT OSS (`openai.gpt-oss-20b-1:0`) when `OSRA_STAGING_QA_ENGINE=both` |

### ADR-0046 Boundary Preserved

- `OSRA_STAGING_QA_ENGINE=own` and Stockholm consented staging mode (`OSRA_STAGING_AI_ALL_CHILDREN=1`) **never** call Bedrock.
- `hybrid_second_look_langs` (`["fr"]`) is declarative metadata validated by `own_model_service.load_serving_config()`, exposed on `/health/own-model`, and queryable via `staging_qa.requires_hybrid_second_look(lang, config)`.
- French hybrid scoring runs GPT OSS (`openai.gpt-oss-20b-1:0`) strictly in approved `both` windows with the pinned Frankfurt Bedrock VPC endpoint.

## 3. Pre-Swap Gates (Required Before Removing Draft / Enabling Live)

1. **Monday 30 Nov `14:00 UAE` live test completes** with live `v9`/`v9b` untouched.
2. **Independent rescore match (Task 1, Kimi-Mac)** on both `reports/rescore/v11/rescore-v11.tgz` (`555c1c2d...a9a762`) and `reports/rescore/v11b/rescore-v11b.tgz` (`1229ebe5...1186b2eb`) matches within **0.5 pt** per language and per test set.
3. **Legal clearance**: `v11` and `v11b` remain research checkpoints until written legal review covers licence-unclear training sources (#1206).
4. **AWS operator inputs (Claude or Codex only)** once gates 1–3 clear:
   - Upload verified `own-model/v11.tar.gz` and `own-model/v11b.tar.gz` to the private Stockholm `staging_model_archives` bucket.
   - Supply `v11_sha256`, `v11b_sha256`, `v11_model_sha256`, `v11b_model_sha256`, `thresholds_sha256 = "244f5e0e56a5d2a722bd2712d6179bc645b1c41a0de56eb28b0b6dcc277b3f9c"`, `serving_config_path = "serving-v11-swap-prep.json"`, and `serving_config_sha256 = "244f5e0e56a5d2a722bd2712d6179bc645b1c41a0de56eb28b0b6dcc277b3f9c"` in `var.staging_qa_model_archives`.
   - Confirm `OSRA_OWN_MODEL_PRELOAD_TAGS` loads all four checkpoints cleanly within container memory and `startPeriod = 300` s (or adjust task CPU/RAM in a separate approved Terraform change before enabling `allow_read = true`).
