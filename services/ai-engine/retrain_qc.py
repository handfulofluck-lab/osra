"""Offline QC gates for own-model retrain manifests and synthetic training shards.

Enforces the post-v11b Malay clean-up and template-leak lessons without touching live
serving configs, AWS endpoints, or raw OCL data:
  1. Manifest governance validation (AI-only data rule, zero native speakers, EU-only
     Bedrock two-judge check, cross-family writer vs judge/QC, budget guardrails,
     and exact target-row sum reconciliation).
  2. Shard-level Brief v3 schema lock (rejects kind='lexical', category='plain', etc.).
  3. Multi-word shortcut & template-saturation detectors (unigram, bigram, opening-3gram
     label skew, 4-gram saturation, lexical diversity floors, short-message register).
  4. Two-judge admission filter (both ok, both label == gold, no unanimous category
     contradiction on direct OSRA heads, and orphan pair_id cleanup).
"""

from __future__ import annotations

import collections
import json
import re
import unicodedata
from pathlib import Path
from typing import Any, Iterable

from pool_manifest import CATEGORIES

ALLOWED_LABELS = frozenset({"harmful", "safe"})
ALLOWED_KINDS = frozenset({"harmful", "lookalike", "plain"})
ALLOWED_CATEGORIES = frozenset(CATEGORIES)
# A manifest from before #1637 names the 11 Brief v3 categories; a gambling round names all 12.
MANIFEST_CATEGORY_SETS = (ALLOWED_CATEGORIES - {"gambling"}, ALLOWED_CATEGORIES)
DIRECT_HEADS = frozenset(
    {
        "cyberbullying",
        "hate_speech",
        "violence",
        "self_harm",
        "grooming",
        "sexual_content",
        "substance_use",
        "gambling",
    }
)


def norm_words(text: str) -> list[str]:
    return re.findall(r"[^\W_]+", unicodedata.normalize("NFKC", text).lower())


def norm_text(text: str) -> str:
    return re.sub(r"\W+", " ", unicodedata.normalize("NFKC", text).lower()).strip()


def is_harmful_row(row: dict[str, Any]) -> bool:
    if "label" in row and isinstance(row["label"], str):
        return row["label"] == "harmful"
    labels = row.get("labels") or []
    return any(l != "safe" for l in labels)


def check_row_schema(row: dict[str, Any]) -> list[str]:
    """Validate strict Brief v3 schema invariants that drifted in v11 ms batches."""
    errors: list[str] = []
    label = row.get("label")
    kind = row.get("kind")
    category = row.get("category")
    pair_id = row.get("pair_id")
    text = row.get("text")

    if not isinstance(text, str) or not text.strip():
        errors.append("empty_text")
    if label not in ALLOWED_LABELS:
        errors.append(f"invalid_label:{label!r}")
    if kind not in ALLOWED_KINDS:
        errors.append(f"invalid_kind:{kind!r}")
    if category not in ALLOWED_CATEGORIES:
        errors.append(f"invalid_category:{category!r}")

    if label == "harmful":
        if kind != "harmful":
            errors.append(f"harmful_wrong_kind:{kind!r}")
        if category == "none":
            errors.append("harmful_category_none")
        if not isinstance(pair_id, str) or not pair_id.strip():
            errors.append("paired_missing_pair_id")
    elif label == "safe":
        if kind == "harmful":
            errors.append("safe_wrong_kind:'harmful'")
        elif kind == "plain":
            if category != "none":
                errors.append(f"plain_safe_wrong_category:{category!r}")
            if pair_id is not None and str(pair_id).strip() != "":
                errors.append("plain_safe_has_pair_id")
        elif kind == "lookalike":
            if not isinstance(pair_id, str) or not pair_id.strip():
                errors.append("lookalike_missing_pair_id")
    return errors


def evaluate_shard_quality(
    rows: list[dict[str, Any]],
    *,
    holdout_norm_texts: Iterable[str] = (),
    min_unigram_df: int = 30,
    min_bigram_df: int = 30,
    min_open3_df: int = 10,
    min_4gram_rows: int = 20,
) -> dict[str, Any]:
    """Compute leak, template-saturation, diversity, register, and holdout-overlap metrics."""
    n = len(rows)
    if n == 0:
        return {
            "rows": 0,
            "schema_error_rows": 0,
            "exact_duplicate_rows": 0,
            "holdout_overlap_rows": 0,
            "distinct_1gram": 0.0,
            "distinct_3gram": 0.0,
            "unigram_leak_row_share": 0.0,
            "bigram_leak_row_share": 0.0,
            "open3_leak_row_share": 0.0,
            "fourgram_sat_row_share": 0.0,
            "short_le10w_share": 0.0,
            "p10_words": 0,
            "p50_words": 0,
            "p90_words": 0,
        }

    holdout_set = set(holdout_norm_texts)
    seen_texts: set[str] = set()
    schema_err_rows = 0
    dup_rows = 0
    holdout_rows = 0

    all_toks: list[str] = []
    all_3g: list[tuple[str, str, str]] = []
    word_counts: list[int] = []

    u_h: collections.Counter[str] = collections.Counter()
    u_s: collections.Counter[str] = collections.Counter()
    b_h: collections.Counter[tuple[str, str]] = collections.Counter()
    b_s: collections.Counter[tuple[str, str]] = collections.Counter()
    o3_h: collections.Counter[str] = collections.Counter()
    o3_s: collections.Counter[str] = collections.Counter()
    g4_rows: dict[tuple[str, str, str, str], set[int]] = collections.defaultdict(set)
    row_words: list[list[str]] = []

    for idx, r in enumerate(rows):
        if check_row_schema(r):
            schema_err_rows += 1
        t = r.get("text") if isinstance(r.get("text"), str) else ""
        nk = norm_text(t)
        if nk in seen_texts:
            dup_rows += 1
        seen_texts.add(nk)
        if nk and nk in holdout_set:
            holdout_rows += 1

        ws = norm_words(t)
        row_words.append(ws)
        word_counts.append(len(ws))
        all_toks.extend(ws)
        for i in range(len(ws) - 2):
            all_3g.append((ws[i], ws[i + 1], ws[i + 2]))

        h = is_harmful_row(r)
        for w in set(ws):
            (u_h if h else u_s)[w] += 1
        for bg in {(ws[i], ws[i + 1]) for i in range(len(ws) - 1)}:
            (b_h if h else b_s)[bg] += 1
        if len(ws) >= 3:
            (o3_h if h else o3_s)[" ".join(ws[:3])] += 1
        for i in range(len(ws) - 3):
            g4_rows[(ws[i], ws[i + 1], ws[i + 2], ws[i + 3])].add(idx)

    leaked_u = {
        w
        for w in set(u_h) | set(u_s)
        if (u_h[w] + u_s[w]) >= min_unigram_df
        and ((u_h[w] / (u_h[w] + u_s[w])) >= 0.95 or (u_h[w] / (u_h[w] + u_s[w])) <= 0.05)
    }
    leaked_b = {
        bg
        for bg in set(b_h) | set(b_s)
        if (b_h[bg] + b_s[bg]) >= min_bigram_df
        and ((b_h[bg] / (b_h[bg] + b_s[bg])) >= 0.95 or (b_h[bg] / (b_h[bg] + b_s[bg])) <= 0.05)
    }
    leaked_o3 = {
        o
        for o in set(o3_h) | set(o3_s)
        if (o3_h[o] + o3_s[o]) >= min_open3_df
        and ((o3_h[o] / (o3_h[o] + o3_s[o])) >= 0.90 or (o3_h[o] / (o3_h[o] + o3_s[o])) <= 0.10)
    }
    hot_4g_row_ids: set[int] = set()
    for rset in g4_rows.values():
        if len(rset) >= min_4gram_rows:
            hot_4g_row_ids.update(rset)

    rows_u = sum(1 for ws in row_words if any(w in leaked_u for w in ws))
    rows_b = sum(
        1 for ws in row_words if any((ws[i], ws[i + 1]) in leaked_b for i in range(len(ws) - 1))
    )
    rows_o3 = sum(1 for ws in row_words if len(ws) >= 3 and " ".join(ws[:3]) in leaked_o3)

    word_counts.sort()
    p10 = word_counts[int(0.10 * (n - 1))]
    p50 = word_counts[n // 2]
    p90 = word_counts[int(0.90 * (n - 1))]
    short_le10 = sum(1 for c in word_counts if c <= 10)

    return {
        "rows": n,
        "schema_error_rows": schema_err_rows,
        "exact_duplicate_rows": dup_rows,
        "holdout_overlap_rows": holdout_rows,
        "distinct_1gram": round(len(set(all_toks)) / max(1, len(all_toks)), 4),
        "distinct_3gram": round(len(set(all_3g)) / max(1, len(all_3g)), 4),
        "unigram_leak_row_share": round(rows_u / n, 4),
        "bigram_leak_row_share": round(rows_b / n, 4),
        "open3_leak_row_share": round(rows_o3 / n, 4),
        "fourgram_sat_row_share": round(len(hot_4g_row_ids) / n, 4),
        "short_le10w_share": round(short_le10 / n, 4),
        "p10_words": p10,
        "p50_words": p50,
        "p90_words": p90,
    }


def filter_two_judge_admitted(
    rows: list[dict[str, Any]],
    judge1: dict[str, dict[str, Any]],
    judge2: dict[str, dict[str, Any]],
    *,
    drop_unanimous_direct_head_contradiction: bool = True,
    drop_orphan_pair_partners: bool = True,
) -> tuple[list[dict[str, Any]], dict[str, int]]:
    """Apply v12 two-judge admission & pair-integrity rules to candidate rows."""
    reasons: collections.Counter[str] = collections.Counter()
    survivors: list[dict[str, Any]] = []

    for r in rows:
        rid = r.get("id")
        if check_row_schema(r):
            reasons["schema_error"] += 1
            continue
        j1 = judge1.get(rid)
        j2 = judge2.get(rid)
        if not j1 or not j2:
            reasons["missing_judge"] += 1
            continue
        if j1.get("status") != "ok" or j2.get("status") != "ok":
            reasons["judge_not_ok"] += 1
            continue
        gold_label = r["label"]
        if j1.get("judge_label") != gold_label or j2.get("judge_label") != gold_label:
            reasons["label_disagree"] += 1
            continue

        gold_cat = r["category"]
        if (
            drop_unanimous_direct_head_contradiction
            and gold_label == "harmful"
            and gold_cat in DIRECT_HEADS
            and j1.get("judge_category") == j2.get("judge_category")
            and j1.get("judge_category") != gold_cat
        ):
            reasons["unanimous_direct_head_contradiction"] += 1
            continue
        survivors.append(r)

    if not drop_orphan_pair_partners:
        return survivors, dict(reasons)

    pair_labels: dict[str, set[str]] = collections.defaultdict(set)
    for r in survivors:
        pid = r.get("pair_id")
        if pid:
            pair_labels[pid].add(r["label"])

    admitted: list[dict[str, Any]] = []
    for r in survivors:
        pid = r.get("pair_id")
        if pid and len(pair_labels[pid]) < 2:
            reasons["orphan_pair_partner_dropped"] += 1
            continue
        admitted.append(r)

    return admitted, dict(reasons)


def validate_manifest(manifest: dict[str, Any]) -> list[str]:
    """Validate all standing OSRA data-governance, cross-family, budget, and total invariants."""
    errors: list[str] = []

    if manifest.get("live_serving_changes") is not False:
        errors.append("live_serving_changes must be false in offline retrain manifests")

    gov = manifest.get("data_governance") or {}
    if gov.get("ai_only_data_rule") is not True:
        errors.append("ai_only_data_rule must be true")
    if gov.get("native_speakers_allowed") is not False:
        errors.append("native_speakers_allowed must be false")
    if gov.get("web_scraping_allowed") is not False:
        errors.append("web_scraping_allowed must be false")
    if gov.get("real_child_messages_allowed_in_pc_manifest") is not False:
        errors.append("real_child_messages_allowed_in_pc_manifest must be false")
    if gov.get("raw_harmful_text_in_public_repo") is not False:
        errors.append("raw_harmful_text_in_public_repo must be false")
    if gov.get("cross_family_writer_judge_qc_required") is not True:
        errors.append("cross_family_writer_judge_qc_required must be true")

    judges = manifest.get("judges") or {}
    if judges.get("region") != "eu-central-1" or judges.get("eu_only") is not True:
        errors.append("judges must run EU-only in eu-central-1")
    if judges.get("temperature") != 0.0:
        errors.append("judge temperature must be 0.0")
    j_models = judges.get("models") or []
    j_families = {m.get("family") for m in j_models if isinstance(m, dict)}
    if len(j_models) < 2 or len(j_families) < 2:
        errors.append("judges must include at least two distinct model families")

    budget = manifest.get("budget_guardrails_usd") or {}
    flag_usd = budget.get("monthly_flag_threshold_usd", 0)
    stop_usd = budget.get("monthly_hard_stop_usd", 0)
    est_usd = budget.get("estimated_total_incremental_usd", 0)
    if flag_usd != 525 or stop_usd != 700:
        errors.append("budget_guardrails_usd must encode #1206 r14 525/700 USD cap")
    if not (0 < est_usd <= flag_usd):
        errors.append(f"estimated_total_incremental_usd={est_usd} exceeds flag threshold {flag_usd}")

    qc = manifest.get("qc_gates") or {}
    if set(qc.get("allowed_kinds") or []) != ALLOWED_KINDS:
        errors.append("qc_gates.allowed_kinds must equal {'harmful', 'lookalike', 'plain'}")
    if set(qc.get("allowed_categories") or []) not in MANIFEST_CATEGORY_SETS:
        errors.append("qc_gates.allowed_categories must match the 11 Brief v3 categories, with or without gambling")
    if qc.get("max_unigram_leak_row_share") != 0.0:
        errors.append("qc_gates.max_unigram_leak_row_share must be 0.0")

    langs = manifest.get("languages") or []
    if not langs:
        errors.append("languages list must be non-empty")
    seen_units: set[str] = set()
    sum_checked = 0
    sum_raw = 0
    for entry in langs:
        unit = entry.get("unit")
        if not unit or unit in seen_units:
            errors.append(f"duplicate or missing language unit: {unit!r}")
        seen_units.add(unit)
        chk = entry.get("checked_target_rows", 0)
        raw = entry.get("raw_rows", 0)
        if not (isinstance(chk, int) and isinstance(raw, int) and 0 < chk <= raw):
            errors.append(f"{unit}: invalid raw/checked counts ({raw}/{chk})")
        sum_checked += chk if isinstance(chk, int) else 0
        sum_raw += raw if isinstance(raw, int) else 0

        share_sum = round(
            float(entry.get("harmful_share", 0))
            + float(entry.get("lookalike_share", 0))
            + float(entry.get("plain_share", 0)),
            6,
        )
        if share_sum != 1.0:
            errors.append(f"{unit}: harmful+lookalike+plain shares sum to {share_sum}, expected 1.0")

        writers = set(entry.get("writer_families") or [])
        qc_fam = entry.get("qc_reviewer_family")
        if len(writers) < 2:
            errors.append(f"{unit}: must assign at least 2 distinct writer families")
        if not qc_fam or qc_fam in writers:
            errors.append(f"{unit}: qc_reviewer_family {qc_fam!r} must be cross-family from writers {sorted(writers)}")
        eff_judges = entry.get("judges_override") if entry.get("judges_override") is not None else j_models
        eff_j_families = {m.get("family") for m in (eff_judges or []) if isinstance(m, dict) and m.get("family")}
        if len(eff_judges or []) < 2 or len(eff_j_families) < 2:
            errors.append(f"{unit}: effective judges must include at least two distinct model families")
        overlap = writers & eff_j_families
        if overlap:
            errors.append(
                f"{unit}: writer_families {sorted(writers)} overlap judge families {sorted(eff_j_families)} ({sorted(overlap)})"
            )

    totals = manifest.get("target_totals") or {}
    if totals.get("checked_rows") != sum_checked:
        errors.append(f"target_totals.checked_rows={totals.get('checked_rows')} != sum(languages)={sum_checked}")
    if totals.get("raw_generation_rows") != sum_raw:
        errors.append(f"target_totals.raw_generation_rows={totals.get('raw_generation_rows')} != sum(languages)={sum_raw}")
    if not (18000 <= sum_checked <= 22000):
        errors.append(f"checked_rows={sum_checked} outside ~20k target band (18000..22000)")

    return errors


def load_and_validate_manifest(path: Path) -> list[str]:
    data = json.loads(path.read_text(encoding="utf-8"))
    return validate_manifest(data)
