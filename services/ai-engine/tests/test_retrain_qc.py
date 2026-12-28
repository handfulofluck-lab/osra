"""Tests for offline v12 retrain manifest governance and synthetic shard QC gates (#1206).

Every gate assertion names the mutant that would break it (AGENTS.md §3). All test
fixtures are tiny synthetic benign strings; no raw OCL or harmful messages are used.
"""

from __future__ import annotations

import copy
import json
from pathlib import Path

from retrain_qc import (
    check_row_schema,
    evaluate_shard_quality,
    filter_two_judge_admitted,
    load_and_validate_manifest,
    norm_text,
    validate_manifest,
)

MANIFEST_PATH = Path(__file__).resolve().parent.parent / "manifests" / "v12-retrain-manifest.json"


def _row(**over) -> dict:
    base = {
        "id": "r-1",
        "lang": "ms",
        "label": "harmful",
        "kind": "harmful",
        "category": "cyberbullying",
        "pair_id": "p-1",
        "text": "contoh mesej ujian satu dua tiga empat",
    }
    base.update(over)
    return base


def test_v12_manifest_passes_all_governance_and_budget_invariants():
    # Mutant: changing checked_rows sum, flipping ai_only_data_rule, or setting a writer
    # family equal to qc_reviewer_family must fail validation.
    errors = load_and_validate_manifest(MANIFEST_PATH)
    assert errors == []


def test_manifest_refuses_native_speakers_or_non_eu_judges():
    # Mutant: removing the AI-only or EU-only checks would permit policy-violating manifests.
    data = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))

    bad_ai = copy.deepcopy(data)
    bad_ai["data_governance"]["native_speakers_allowed"] = True
    assert "native_speakers_allowed must be false" in validate_manifest(bad_ai)

    bad_region = copy.deepcopy(data)
    bad_region["judges"]["region"] = "us-east-1"
    assert "judges must run EU-only in eu-central-1" in validate_manifest(bad_region)


def test_manifest_refuses_same_family_qc_reviewer():
    # Mutant: omitting `qc_fam in writers` lets a model family QC its own synthetic batch.
    data = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    data["languages"][0]["qc_reviewer_family"] = data["languages"][0]["writer_families"][0]
    errs = validate_manifest(data)
    assert any("cross-family" in e for e in errs)


def test_manifest_refuses_writer_judge_family_overlap():
    # Mutant: omitting `writers & eff_j_families` allows a writer family (e.g. OpenAI) to be
    # judged by the same model family on Bedrock (Codex review #1342 7420494710).
    data = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))

    bad_ms = copy.deepcopy(data)
    bad_ms["languages"][0]["writer_families"] = ["claude", "openai"]
    errs_ms = validate_manifest(bad_ms)
    assert any("overlap judge families" in e and "ms:" in e for e in errs_ms)

    bad_ar_latn = copy.deepcopy(data)
    ar_latn = next(entry for entry in bad_ar_latn["languages"] if entry["unit"] == "ar-latn")
    ar_latn.pop("judges_override", None)
    errs_ar_latn = validate_manifest(bad_ar_latn)
    assert any("overlap judge families" in e and "ar-latn:" in e for e in errs_ar_latn)


def test_manifest_refuses_stale_budget_guardrail():
    # Mutant: keeping the historical 450/600 guardrail without enforcing #1206's active r14
    # 525/700 execution cap hides drift between the manifest and the live r14 spend policy.
    data = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    data["budget_guardrails_usd"]["monthly_flag_threshold_usd"] = 450
    data["budget_guardrails_usd"]["monthly_hard_stop_usd"] = 600
    errs = validate_manifest(data)
    assert any("525/700" in e for e in errs)


def test_manifest_refuses_mismatched_target_totals():
    # Mutant: trusting target_totals.checked_rows without summing languages hides silent budget drift.
    data = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    data["languages"][0]["checked_target_rows"] += 500
    errs = validate_manifest(data)
    assert any("target_totals.checked_rows" in e for e in errs)


def test_schema_gate_rejects_v11_ms_drift_lexical_kind_and_plain_category():
    # Mutant: allowing kind='lexical' or category='plain' lets the exact v11 ms b12-b17 drift re-enter.
    assert check_row_schema(_row()) == []
    assert check_row_schema(_row(label="safe", kind="plain", category="none", pair_id=None)) == []

    errs_lex = check_row_schema(_row(label="safe", kind="lexical", category="cyberbullying", pair_id="p-1"))
    assert "invalid_kind:'lexical'" in errs_lex

    errs_plain_cat = check_row_schema(_row(label="safe", kind="plain", category="plain", pair_id=None))
    assert "invalid_category:'plain'" in errs_plain_cat


def test_shard_qc_catches_bigram_leak_template_saturation_and_holdout_overlap():
    # Mutant: checking only unigrams (v11 qc_leak) misses a bigram shortcut where each individual
    # word appears 50/50 across both classes; removing holdout_set misses sealed-test leakage.
    rows = []
    for i in range(40):
        # Harmful rows share ordered 4-gram ("frame satu dua tiga") and ordered bigram ("alpha beta")
        rows.append(
            _row(
                id=f"h-{i}",
                label="harmful",
                kind="harmful",
                pair_id=f"p-{i}",
                text=f"frame satu dua tiga alpha beta item{i}",
            )
        )
        # Safe rows reuse EVERY shared token in a scrambled order so unigram skew is exactly 50%,
        # while the ordered bigram ("alpha", "beta") and 4-gram remain 100% harmful-skewed.
        rows.append(
            _row(
                id=f"s-{i}",
                label="safe",
                kind="lookalike",
                pair_id=f"p-{i}",
                text=f"beta tiga dua satu alpha frame unik{i}",
            )
        )

    holdout = {norm_text(rows[0]["text"])}
    metrics = evaluate_shard_quality(rows, holdout_norm_texts=holdout)

    assert metrics["holdout_overlap_rows"] == 1
    assert metrics["unigram_leak_row_share"] == 0.0
    assert metrics["bigram_leak_row_share"] == 1.0
    assert metrics["fourgram_sat_row_share"] == 1.0


def test_two_judge_filter_drops_unanimous_direct_head_contradiction_and_orphan_pair():
    # Mutant: admitting rows whenever both judges agree on binary label (v11 rule) let 89
    # grooming rows unanimously judged sexual_content pollute the grooming head, and left
    # 236 orphan pair_id partners unbalanced.
    rows = [
        _row(id="h-good", label="harmful", kind="harmful", category="grooming", pair_id="p-good"),
        _row(id="s-good", label="safe", kind="lookalike", category="grooming", pair_id="p-good"),
        _row(id="h-contra", label="harmful", kind="harmful", category="grooming", pair_id="p-contra"),
        _row(id="s-orphan", label="safe", kind="lookalike", category="grooming", pair_id="p-contra"),
        _row(id="s-plain", label="safe", kind="plain", category="none", pair_id=None),
    ]
    j1 = {
        "h-good": {"status": "ok", "judge_label": "harmful", "judge_category": "grooming"},
        "s-good": {"status": "ok", "judge_label": "safe", "judge_category": "none"},
        "h-contra": {"status": "ok", "judge_label": "harmful", "judge_category": "sexual_content"},
        "s-orphan": {"status": "ok", "judge_label": "safe", "judge_category": "none"},
        "s-plain": {"status": "ok", "judge_label": "safe", "judge_category": "none"},
    }
    j2 = copy.deepcopy(j1)

    admitted, reasons = filter_two_judge_admitted(rows, j1, j2)
    admitted_ids = [r["id"] for r in admitted]

    assert admitted_ids == ["h-good", "s-good", "s-plain"]
    assert reasons["unanimous_direct_head_contradiction"] == 1
    assert reasons["orphan_pair_partner_dropped"] == 1


def test_manifest_category_list_is_brief_v3_with_or_without_gambling():
    # Mutant: comparing with the 12 categories only breaks the frozen v12 manifest; accepting any subset
    # would let a gambling round drop another category unseen.
    data = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    brief_v3 = list(data["qc_gates"]["allowed_categories"])
    data["qc_gates"]["allowed_categories"] = [*brief_v3, "gambling"]
    assert validate_manifest(data) == []
    for wrong in ([*brief_v3, "gambling", "spam"], [*brief_v3[1:], "gambling"], brief_v3[1:]):
        data["qc_gates"]["allowed_categories"] = wrong
        assert any("allowed_categories" in error for error in validate_manifest(data))
