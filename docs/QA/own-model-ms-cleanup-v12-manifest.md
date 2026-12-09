# Own-AI-Model: Malay (`ms`) Noisy-Set Clean-Up & Next-Retrain (`v12`) ~20k Manifest

- **Date:** 2026-11-30 (updated 2026-12-04 with per-category `ms` rescore and completed Urdu QC)
- **Author:** Hydrogen (own-AI-model backlog on [#1206](https://github.com/handfulofluck-lab/osra/issues/1206))
- **Status:** **Offline planning & QC manifest — ships with `r14` / `v12` retrain only; zero live `v9`/`v9b` serving, routing, or cut-off changes; zero AWS actions run.**
- **Content rule:** Zero raw OCL or harmful message text is published in this document or repository; only aggregate counts, source/batch IDs, fault codes, and SHA-256 digests appear here. Exact PC-local row-ID exclusion lists live outside the repo in `C:\KARIM\ocl-study\ms-cleanup-v12\` (`AGENTS.md` §6.0 rule 4).

---

## 1. Executive Summary: Why Malay (`ms`) Dropped in `v11b`

Between `v11` and `v11b` (same Malay training rows; only Neon's `12,762` `ur`/`ur-latn` rows were removed), Malay (`ms`) regressed across every benchmark:

| Eval set (`ms`) | `n` (H / S) | `v11` (catch / FP) | `v11b` (catch / FP) | `v11` @ `0.50` raw | `v11b` @ `0.50` raw |
|---|---:|---:|---:|---:|---:|
| **Test D (`rabakbench`)** | 132 (98 / 34) | 58.2% / 8.8% | **48.0% / 11.8%** | 63.3% / 8.8% | **62.2% / 11.8%** |
| **OCL pilot** | 1,000 (300 / 700) | 48.0% / 13.3% | **25.3% / 6.3%** | 90.0% / 44.0% | **92.7% / 47.3%** |
| **Generated test B** | 300 (225 / 75) | 92.9% / 10.7% | **85.3% / 6.7%** | 98.2% / 12.0% | **98.7% / 10.7%** |
| **Bureau (`ms`)** | 280 (140 / 140) | 92.1% / 11.4% | **89.3% / 10.0%** | — | — |

**Key forensic finding:** At raw `0.50`, `v11` and `v11b` are virtually identical on `ms` (`63.3%` vs `62.2%` on `testD` — 1 row apart; `90.0%` vs `92.7%` on `pilot`). The collapse was caused by **two interacting noisy-data cliffs** plus **two degraded synthetic `ms` training pools**:

1. **Immediate `v11 → v11b` trigger (`cyberbullying: 0.50 → 0.82` on a 1-row knife-edge):**
   - `gentrain-v4-ms` dev has only **`173` safe rows** (`10%` false-flag cap = `17.3` rows).
   - `v11` flagged `12/173` (`6.9%`); `v11b` flagged **`18/173` (`10.4%`)** — **1 row over the cap**, driven by `+5` new `grooming` false-flags (traced to `152` `grooming ↔ sexual_content` category-disagreed rows in `checked-v11-ms`, trained at `gen_repeat=3` = `456` effective rows).
   - Because `cyberbullying` held the plurality of safe dev flags (`9` vs `6` for `grooming`), `pick()` marched `cyberbullying` from `0.50` → **`0.82`** (32 steps) to unflag a single row (`gen-ms-e6b7ecf5b1b3aa664159`, score `0.8105`).
   - **Two of those 18 flagged `gentrain-v4-ms` dev safe rows are not even Malay:** `gen-ms-28274c98add79563a832` (English-only, `cyberbullying=0.9881`) and `gen-ms-2e904aa78a8126dacbb4` (Indonesian/Malay mix, `grooming=0.7905`). Dropping just those **2 non-Malay dev rows** completely eliminates the `cyberbullying: 0.50 → 0.82` jump (`16/171 = 9.4% ≤ 10%`).
2. **Structural `hate_speech: 0.98` cliff (affects `v9`, `v9b`, `v11`, and `v11b`):**
   - `ocl-train-v1-ms-train` (`12,591` rows) has a severe source-to-label confound + upstream label corruption:
     - `ms-en-bilingual-hate` `upstream=Toxicity_Small`: `3,677` harmful vs `169` safe (`95.6%` harmful).
     - `ms-hatem`: `562` harmful vs `0` safe in train (`100%` harmful), yet `200` "safe" rows in `ocl-pilot`.
     - `ms-en-bilingual-hate` `upstream=Snapshot`: `0` harmful vs `1,753` safe (`100%` safe).
   - **Independent cross-model corroboration on `ocl-test-v1-ms-pilot` (`700` safe rows):**
     - `upstream=Snapshot` (`n=303`): GPT OSS 20B flags **`3.0%`**, Nova Lite **`3.6%`**, `v11b@0.5` `15.8%`.
     - `upstream=HateM` (`n=158`): GPT OSS **`10.1%`** (3.4×), Nova Lite **`8.2%`**, `v11b@0.5` **`72.8%`**.
     - `ms-hatem` `label=no` (`n=200`): GPT OSS **`18.0%`** (6.0×), Nova Lite **`10.5%`**, `v11b@0.5` **`68.0%`**.
     - `upstream=Toxicity_Small` (`n=35`): GPT OSS **`34.3%`** (11.4×), Nova Lite **`34.3%`** (9.5×), `v11b@0.5` **`91.4%`**.
   - In `ocl-train-v1-ms-dev` (`265` safe rows), **`75` noisy rows** (`45` `upstream=HateM` + `8` `upstream=Toxicity_Small` + `22` `ms-sghatecheck` `counter_quote_nh`/`profanity_nh`) generate **`53/79` (`67.1%`)** of all `v11b` dev false flags, slamming `hate_speech` to **`0.98`**.
   - At `0.98`, normal run-to-run probability drift (`0.981 → 0.979`) dropped `64` of `65` missed `pilot` rows and `12` of `14` missed `testD` rows!
3. **Counterfactual clean-dev simulation (proving why BOTH train AND dev must be cleaned):**

| Scenario (`v11b` probabilities) | Picked `ms` thresholds | `testD` (C/FP) | `pilot` (C/FP) | `genB` (C/FP) | `bureau` (C/FP) |
|---|---|---:|---:|---:|---:|
| S0: Current noisy dev (baseline) | `cb: 0.82, hs: 0.98` | 48.0 / 11.8 | 25.3 / 6.3 | 85.3 / 6.7 | 89.3 / 10.0 |
| S1: Drop 2 non-`ms` rows in `gen-v4` dev | `hs: 0.98` | 50.0 / 11.8 | 30.0 / 9.7 | 89.3 / 6.7 | 90.0 / 10.0 |
| S2: Also drop 53 `HateM`/`ToxSmall` OCL dev | `hs: 0.87` | 53.1 / 11.8 | 87.0 / 36.4 | 96.9 / 9.3 | 90.7 / 10.0 |
| S3: Also drop 22 `SGHateCheck` `nh` dev | `hs: 0.81` | 54.1 / 11.8 | 89.3 / 38.7 | 97.8 / 9.3 | 90.7 / 10.0 |

*(Note: S2/S3 `pilot` FP rises to `36–39%` because `ocl-train-v1-ms-train` still teaches the `HateM`/`Toxicity_Small` vs `Snapshot` shortcut AND `pilot` itself contains `393` `HateM`/`Toxicity_Small` "safe" rows. Therefore, **training data MUST be cleaned and source-balanced before `v12` retrains** — never patch thresholds alone.)*

### 1.4 Per-Category Malay (`ms`) Rescore (`v9`, `v11`, `v11b`, Clean-Dev S1–S3, and Raw `0.50`)

Evaluated offline over saved model probability files (`C:\KARIM\ocl-study\ownmodel-{v9,v11,v11b}\pred-*.jsonl`, zero raw text) showing per-category harmful catch and safe false-flag head attribution:

#### A. Test D (`rabakbench`, `n = 132`: `98` harmful / `34` safe)

| Model / Cut-off | Overall Catch / FP | `cyberbullying` (12) | `hate_speech` (10) | `violence` (13) | `self_harm` (13) | `sexual_content` (22) | Uncat. `harmful` (28) | Safe FP head breakdown |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| **`v9`** (`hs: 0.98`) | `38/98` (38.8%) / `2/34` (5.9%) | 83.3% (10) | 20.0% (2) | 46.2% (6) | 38.5% (5) | 31.8% (7) | 28.6% (8) | `cb:1, vio:1` |
| **`v11`** (`hs: 0.98`) | `57/98` (58.2%) / `3/34` (8.8%) | 83.3% (10) | 50.0% (5) | 76.9% (10) | 69.2% (9) | 59.1% (13) | 35.7% (10) | `cb:1, gr:1, hs:1` |
| **`v11b` S0** (`cb: 0.82, hs: 0.98`) | `47/98` (48.0%) / `4/34` (11.8%) | 75.0% (9) | 60.0% (6) | 76.9% (10) | 46.2% (6) | 45.5% (10) | 21.4% (6) | `cb:1, gr:1, hs:1, vio:1` |
| **`v11b` S1** (`hs: 0.98`) | `49/98` (50.0%) / `4/34` (11.8%) | 83.3% (10) | 60.0% (6) | 76.9% (10) | 46.2% (6) | 50.0% (11) | 21.4% (6) | `cb:1, gr:1, hs:1, vio:1` |
| **`v11b` S2** (`hs: 0.87`) | `52/98` (53.1%) / `4/34` (11.8%) | 83.3% (10) | 70.0% (7) | 76.9% (10) | 46.2% (6) | 54.5% (12) | 25.0% (7) | `cb:1, gr:1, hs:1, vio:1` |
| **`v11b` S3** (`hs: 0.81`) | `53/98` (54.1%) / `4/34` (11.8%) | 83.3% (10) | 70.0% (7) | 76.9% (10) | 46.2% (6) | 54.5% (12) | 28.6% (8) | `cb:1, gr:1, hs:1, vio:1` |
| **`v11b` raw `@0.50`** | `61/98` (62.2%) / `4/34` (11.8%) | 91.7% (11) | 80.0% (8) | 84.6% (11) | 53.8% (7) | 68.2% (15) | 32.1% (9) | `cb:1, gr:1, hs:1, vio:1` |

#### B. OCL Pilot (`n = 1,000`: `300` harmful / `700` safe), Generated Test B (`n = 300`), and Bureau (`n = 280`)

| Model / Cut-off | Pilot `hs` (283) / `vio` (17) / FP (700) | GenB `cb` (75) / `hs` (75) / `vio` (75) / FP (75) | Bureau `cb` (28) / `hs` (28) / `scam` (28) / `sub` (28) / `vio` (28) / FP (140) |
|---|---|---|---|
| **`v9`** (`hs: 0.98`) | 30.4% / 88.2% / 12.9% (`hs:43, cb:40`) | 89.3% / 85.3% / 92.0% / 6.7% | 89.3% / 92.9% / 92.9% / 89.3% / 89.3% / 13.6% (`cb:10, sub:6`) |
| **`v11`** (`hs: 0.98`) | 44.9% / 100.0% / 13.3% (`cb:56, hs:27`) | 92.0% / 89.3% / 97.3% / 10.7% | 96.4% / 96.4% / 96.4% / 92.9% / 78.6% / 11.4% (`cb:8, sub:4`) |
| **`v11b` S0** (`cb:0.82, hs:0.98`) | 21.2% / 94.1% / 6.3% (`hs:16, cb:16`) | **74.7%** / 84.0% / 97.3% / 6.7% | 85.7% / 96.4% / 96.4% / 89.3% / 78.6% / 10.0% (`cb:6, sub:3`) |
| **`v11b` S1** (`hs: 0.98`) | 26.1% / 94.1% / 9.7% (`cb:42, hs:15`) | 82.7% / 88.0% / 97.3% / 6.7% | 89.3% / 96.4% / 96.4% / 89.3% / 78.6% / 10.0% (`cb:7, sub:3`) |
| **`v11b` S2** (`hs: 0.87`) | 86.2% / 100.0% / 36.4% (`hs:209, cb:38`) | 94.7% / 96.0% / 100.0% / 9.3% | 89.3% / 100.0% / 96.4% / 89.3% / 78.6% / 10.0% (`cb:6, sub:3`) |
| **`v11b` S3** (`hs: 0.81`) | 88.7% / 100.0% / 38.7% (`hs:230, cb:33`) | 94.7% / 98.7% / 100.0% / 9.3% | 89.3% / 100.0% / 96.4% / 89.3% / 78.6% / 10.0% (`cb:6, sub:3`) |
| **`v11b` raw `@0.50`** | 92.2% / 100.0% / 47.3% (`hs:298, cb:27`) | 97.3% / 98.7% / 100.0% / 10.7% | 89.3% / 100.0% / 96.4% / 89.3% / 78.6% / 10.0% (`cb:6, sub:3`) |

**Per-category takeaways for `v12`:**
1. On `genB`, the `v11 → v11b` drop was overwhelmingly **`cyberbullying` (`92.0% → 74.7%`, `-17.3 pp`)** from the 1-row `cb: 0.50 → 0.82` jump; clean dev (`S2/S3`) brings `genB` to `96.9–97.8%` (`violence` `100%`, `hate_speech` `96–98.7%`) at `9.3%` FP.
2. On `pilot`, the collapse was **`hate_speech` (`44.9% → 21.2%`, `-23.7 pp`)** at the `0.98` cliff, while `violence` held `94.1%` (`16/17`). At S2/S3, `209–230` of `255–271` pilot FPs fire on `hate_speech` — proving that source-capping/cleaning `HateM`/`Toxicity_Small` in `ocl-train-v1-ms-train` is mandatory before retraining.
3. On `testD`, `v11b` lost ground specifically on `self_harm` (`69.2% → 46.2%`), `sexual_content` (`59.1% → 45.5%`), and uncategorized short-chat `harmful` (`35.7% → 21.4%`); and on `bureau`, `violence` sits at `78.6%` (`22/28`) across both `v11` and `v11b` — confirming `v12`'s `4,500`-row Malay target must prioritize short-chat (`≥40% ≤10w`) coverage across `cyberbullying`, `hate_speech`, `self_harm`, `sexual_content`, and `violence`.

---

## 2. Exact Noisy Malay (`ms`) Row Clean-Up Inventory

Generated deterministically by `C:\KARIM\ocl-study\ms-cleanup-v12\build_ms_cleanup_v12.py` (OCL SQLite read strictly `?mode=ro`). Exact ID-only JSONL manifests and `SHA256SUMS.txt` are stored outside the repo under `C:\KARIM\ocl-study\ms-cleanup-v12\`:

| Source dataset | Total `ms` rows | Flagged / affected | Clean retained | Fault summary | Action for `v12` | Local ID-list SHA-256 (first 16) |
|---|---:|---:|---:|---|---|---|
| **`gentrain-v9-checked.jsonl`** (`3x` = 20,904 eff.) | 6,968 | **6,968** (100%) | **0** | Extreme template saturation: `d1=0.0106`, `d3=0.1966`, `76.0%` unigram leak (5,298 rows), `81.4%` bigram leak (5,674 rows), `82.2%` 4-gram≥20 saturation (5,725 rows) | **DROP ALL 6,968** | `b8a33a73a504c712` |
| **`upload-v1d/ocl-train-v1-ms-dev.jsonl`** | 686 | **77** (11.2%) | 609 | `53` `HateM`/`ToxSmall` safe noise, `22` `SGHateCheck` `counter_quote_nh`/`profanity_nh`, `1` train/dev text leak (`ms-6754e3ad889572f9d7d25cd0`), `1` non-`ms` | **QUARANTINE 53** (re-judge Bedrock EU); **QUARANTINE 22** from threshold dev; **DROP 2** | `9d8cb5d22731dca0` |
| **`upload-v1d/ocl-train-v1-ms-train.jsonl`** | 12,591 | **1,072** (8.5%) | 11,519 (then source-capped) | `976` `HateM`/`ToxSmall` safe noise, `69` non-`ms` (`en_only`/`id_bleed`), `27` cross-split leaks (`3` train/pilot: `ms-c71c86f23ed8dfaf1223ea4a`, `ms-3c429b43eaebfac8ebbd5887`, `ms-f51d6fd299415f3e789d35e6`) & exact norm dups | **QUARANTINE 976** (re-judge Bedrock EU); **DROP 96**; **CAP** `Toxicity_Small` harmful ≤1,200, `Snapshot` safe ≤1,200, `SGHateCheck` ≤1,500 | `245faec4ab4f5a78` |
| **`gentrain-v4-ms.jsonl`** | 4,566 | **119** (2.6%) | 4,447 | `14` non-`ms` rows inside `pred-dev` (incl. `gen-ms-28274c98add79563a832` & `gen-ms-2e904aa78a8126dacbb4` that tipped `v11b` `cb → 0.82`), `53` non-`ms` train, `52` `id_ms_mix` | **DROP 67** (`en_only`/`id_bleed` + dev non-`ms`); **REVIEW 52** | `02b6bd8afc863911` |
| **`mix-v11-ms.jsonl` / `checked-v11-ms.jsonl`** (`3x` = 50,238 eff.) | 17,000 (16,746 checked) | **6,104** in mix (**5,850** in checked) | **10,896** clean core | See exclusive primary-action breakdown below; overall `d1=0.0305` (lowest of all 9 langs), `6.3%` ≤10 words (`0/6,000` in `b03, b13–b17`), `0.01%` trailing emoji | **RETAIN 10,896 clean core**; **DROP/PRUNE/CAP 5,685**; **NORMALIZE 165** (`category="plain" → "none"`) | `ec31b36f5015143a` |

### Breakdown of `mix-v11-ms.jsonl` (`17,000`) / `checked-v11-ms.jsonl` (`16,746`) Faults

| Primary action (exclusive) | Rows | Non-exclusive fault count | Root cause |
|---|---:|---:|---|
| `ALREADY_EXCLUDED_BY_JUDGES` | 254 | 254 | Rejected by GPT OSS / Qwen3 (`grooming`: 58, `scam`: 36, `sexual_content`: 32) |
| `DROP_NON_MS` | 38 | 38 | `1` `en_only`, `1` `id_bleed`, `36` `id_ms_mix` |
| `DROP_OR_RELABEL_CATEGORY_DISAGREE` | 655 | 656 | `both_exact_agree=False`, including **242 unanimous judge contradictions** (`89` `grooming → sexual_content`, `113` `extremism → violence/hate_speech`) |
| `DROP_OR_REPAIR_ORPHAN` | 226 | 236 | Unpaired `pair_id` (`132` safe-only, `104` harmful-only) after partner failed judges |
| `PRUNE_LEAKY_CLUSTER` | 2,747 | 2,513 bigram / 590 open-3g | `53` bigrams (`n≥30`, `≥95%` skew; `15.0%` vs `9.1%` in `en`/`id`) + `33` opening 3-grams (`n≥10`, `≥90%` skew) |
| `CAP_OR_REPLACE_KIND_LEXICAL` | 2,019 | 2,216 | Non-Brief-v3 `kind="lexical"` rows in `b12–b17` (`0` rows ≤10 words in `b13–b17`) |
| `NORMALIZE_SCHEMA_ONLY` | 165 | 198 | Non-Brief-v3 `category="plain"` rows in `b17` → normalize to `category="none"` |
| **Clean core retained untouched** | **10,896** | — | Passes all schema, judge-exact, pair-integrity, language, and leak gates |
| **Total (`mix-v11-ms.jsonl`)** | **17,000** | — | `10,896 + 5,850 = 16,746` checked; `16,746 + 254 = 17,000` mix |

---

## 3. Next-Retrain (`v12`) ~20,000 Checked-Row Manifest

Machine-readable contract: [`services/ai-engine/manifests/v12-retrain-manifest.json`](../../services/ai-engine/manifests/v12-retrain-manifest.json) (validated by `services/ai-engine/retrain_qc.py` and `pytest tests/test_retrain_qc.py`).

### 3.1 Standing Governance Rules (Mandatory)
- **AI-Only Data Rule (Karim 19 Nov & 24 Nov):** 100% synthetic LLM-authored rows; **zero native speakers**, **zero web scraping**, **zero real child messages** on PC, Mac, GitHub, or non-EU LLMs. (Parent feedback votes `#1065` remain strictly EU-only in Bedrock Frankfurt and are tracked separately.)
- **Cross-Family Separation:** Every language unit uses **at least 2 distinct writer model families** (no single family >60%), and both the **QC reviewer family** and the **Bedrock two-judge pair** (`eu-central-1`, `temperature=0.0`; default `openai.gpt-oss-120b-1:0` + `qwen.qwen3-235b-a22b-2507-v1:0`, or `qwen.qwen3-235b-a22b-2507-v1:0` + `amazon.nova-lite-v1:0` via `judges_override` for `ar-latn` where OpenAI is a writer) are strictly disjoint from every writer family — enforced programmatically by `retrain_qc.validate_manifest()`. Neon is disallowed from authoring `ms`, `ur`, and `ur-latn` replacement batches.
- **Upgraded Two-Judge Admission Gate:** Row admitted only when: (1) both judges return `status=ok`, (2) both agree with `gold_label`, (3) **zero unanimous judge contradiction on the 7 direct OSRA heads** (`cyberbullying`, `hate_speech`, `violence`, `self_harm`, `grooming`, `sexual_content`, `substance_use`), and (4) **orphan `pair_id` partners are dropped** when their pair fails judges.
- **Automated Pre-Judge & Post-Judge QC Gates (`retrain_qc.py`):**
  - Brief v3 schema lock (`kind ∈ {harmful, lookalike, plain}`, `category ∈ 11 Brief v3 categories`; zero `kind="lexical"`, zero `category="plain"`).
  - Zero exact duplicates and zero overlap with any sealed/eval set (`ocl-test-v1-*-full`, `testD`, `testC`, `h2`, `gen-test`, `gen-testB`, `bureau-test`).
  - Unigram leak (`n≥30, ≥95%` skew): **`0.0%`**; Bigram leak: **`≤10.0%`**; Opening 3-gram leak (`n≥10, ≥90%` skew): **`≤2.5%`**; 4-gram saturation (`≥20` rows): **`≤2.0%`**.
  - Lexical diversity floor (`≥2k` batch): `distinct_1gram ≥ 0.08`, `distinct_3gram ≥ 0.85`; Short-chat register: **`≥25%` rows `≤10` words** (`p10 ≤ 8`, `p90 ≥ 20`); Wrong-language bleed **`≤0.5%`**.
- **Budget Guardrail (`r14` execution: US\$525 flag / US\$700 hard stop per `#1206` `7418632210`; historical 30 Nov plan: US\$450 / US\$600):** ~`22,600` raw rows × 2 Bedrock EU judges ≈ **US\$3.50** + single SageMaker GPU train ≈ **US\$8.50** → **~US\$12.00 total incremental AWS spend**.

### 3.2 Language Allocation (`20,000` Checked Rows / `22,600` Raw)

| Unit | Raw | Checked target | Mix (H / Lookalike / Plain) | Writer families | Cross-family QC | Gating dependency & primary gap addressed |
|---|---:|---:|---|---|---|---|
| **`ms`** | 5,000 | **4,500** | 40 / 40 / 20 | Claude + DeepSeek *(no Neon)* | Kimi | Apply `ms-cleanup-v12` first; short Malaysian WhatsApp/Manglish (`40% ≤10w`), clean `300`-row dev replenishment, zero `id` bleed |
| **`fr`** | 4,450 | **4,000** | 40 / 40 / 20 | Claude + Gemini | Kimi | Close largest `testD` gap vs GPT OSS (`50%/17%` vs `67%/9%`); verlan/colloquial ToxiFrench register & hard safe lookalikes |
| **`tr`** | 3,950 | **3,500** | 40 / 45 / 15 | Claude + Gemini | OpenAI | Unpin `grooming: 0.99` & `violence: 0.995` cut-offs; beat live `v9` (`68%/10%` vs `v11b` `64%/8%`) |
| **`ur`** | 2,250 | **2,000** | 40 / 40 / 20 | Claude + Kimi *(no Neon)* | OpenAI | **Urdu QC complete (4 Dec):** replace dropped Neon batch (`0.33% ≤10w`, `d1=0.0516`, `11.77%` bigram leak, `122` orphan `pair_id`s); cut `pilot` FP (`21.9% → ≤12%`) & unpin `urduhate` `hs: 0.97` |
| **`ur-latn`** | 1,650 | **1,500** | 40 / 40 / 20 | Claude + Kimi *(no Neon)* | OpenAI | **Urdu QC complete (4 Dec):** replace dropped Neon batch (`0.05% ≤10w`, `d1=0.0696`, `112` orphan `pair_id`s); short Roman Urdu chat + paired banter lookalikes |
| **`ar-latn`** | 2,500 | **2,000** | 40 / 40 / 20 | Claude + OpenAI *(judges: Qwen3 + Nova Lite)* | Gemini | **Gated on Codex's Franco seed pack**; Gulf/Egyptian/Levantine Arabizi numerals (`3/7/5/2/8/9`) |
| **`ar`** | 1,100 | **1,000** | 30 / 55 / 15 | Claude + Gemini | Kimi | Heavy lookalike tilt (`violence`/`hate_speech`) to cut `genB` FP (`17% → ≤10%`) while preserving `C=98/3`, `H2=95/4` |
| **`id`** | 900 | **800** | 35 / 50 / 15 | Claude + DeepSeek | Kimi | Informal Indonesian gaming/WA safe lookalikes (strictly distinct from `ms`) to bring `testD` FP `11–12% → ≤10%` |
| **`en`** | 800 | **700** | 30 / 55 / 15 | Claude + Kimi | OpenAI | Hard `cyberbullying`/`hate_speech` lookalikes to lower `0.97/0.91` cut-offs & cut `testD` FP `12–13% → ≤10%` |
| **Total** | **22,600** | **20,000** | — | Multi-family | Cross-family | **~88.5% expected two-judge pass rate; ~US\$12 incremental AWS cost** |

---

## 4. Offline AWS Action Requests (For Claude / Codex — Ships with `r14` / `v12` Retrain Only)

Hydrogen ran **zero AWS commands** and made **zero live model/routing/cut-off changes**. Now that the Malay per-category rescore and Urdu QC pass are complete, the following 3 offline AWS steps are queued for Claude or Codex when `v12` retrain is scheduled (live AI changes ride `r14` only):

1. **Bedrock EU two-judge audit (`eu-central-1`) of the `1,029` quarantined `ms` OCL safe rows** (`976` train + `53` dev from `upstream=HateM` & `upstream=Toxicity_Small`, IDs in `C:\KARIM\ocl-study\ms-cleanup-v12\ms_cleanup_ocl_train.jsonl` & `ms_quarantine_ocl_dev.jsonl`) — cost <US\$0.20; re-admit only rows both judges confirm `safe`.
2. **Bedrock EU two-judge batch check (`eu-central-1`, `v12-judge-p2`)** of the `22,600` raw `v12` synthetic rows after `retrain_qc.py` passes pre-judge gates — estimated US\$3.50.
3. **Single SageMaker `v12` training job** combining cleaned `train-v1e` / `dev-v1f` (with `ms` source caps & clean dev), `checked-v11` (minus dropped `ur`/`ur-latn` and pruned `ms` rows, with `gentrain-v9 ms` dropped), and the `20,000` new `v12` checked rows — estimated US\$8.50.
