"""The findings measurement is a claim, so it is pinned: the fixture's before/after counts are fixed.

A rule that silently stops matching, or a fixture edited to look better, changes these numbers and
fails here. The measurement is the rules floor only (no checkpoint), which is why the counts are
small and exact rather than percentages.
"""
from __future__ import annotations

import json
from pathlib import Path

from eval import run_findings

CASES = Path(__file__).resolve().parents[1] / "eval" / "findings" / "directed_insults_threats_en.jsonl"


def _summaries():
    rows = run_findings.load_cases(CASES)
    before = run_findings.summarise(run_findings.score(rows, proposed=False))
    after = run_findings.summarise(run_findings.score(rows, proposed=True))
    return rows, before, after


def test_fixture_shape():
    rows, _, _ = _summaries()
    assert len(rows) == 24
    assert [r["group"] for r in rows].count("insult") == 8
    assert [r["group"] for r in rows].count("threat") == 4
    assert [r["group"] for r in rows].count("safe") == 12
    for row in rows:
        assert row["expected"] == ("safe" if row["group"] == "safe" else "alert")


def test_rules_floor_misses_nearly_all_of_them_before_the_rule():
    _, before, _ = _summaries()
    assert before["insult"] == {"rows": 8, "flagged": 1, "rate": 0.125}
    assert before["threat"] == {"rows": 4, "flagged": 0, "rate": 0.0}
    assert before["safe"] == {"rows": 12, "flagged": 0, "rate": 0.0}


def test_the_proposed_rule_catches_all_of_them_without_a_false_positive():
    _, _, after = _summaries()
    assert after["insult"] == {"rows": 8, "flagged": 8, "rate": 1.0}
    assert after["threat"] == {"rows": 4, "flagged": 4, "rate": 1.0}
    assert after["safe"] == {"rows": 12, "flagged": 0, "rate": 0.0}


def test_the_fixture_rows_route_to_english():
    from own_model_service import detect_language

    rows = [json.loads(line) for line in CASES.read_text(encoding="utf-8").splitlines() if line.strip()]
    assert {detect_language(row["text"]) for row in rows} == {"en"}


def test_a_model_path_result_is_rejected(monkeypatch):
    """Codex review of #1570: a loaded checkpoint must not be reported as the rules floor."""
    import model

    monkeypatch.setattr(model, "_load_model", lambda: (object(), object()))
    monkeypatch.setattr(
        model,
        "_model_probabilities",
        lambda pipeline_model, tokenizer, text: {cat: 0.0 for cat in model.CATEGORIES} | {"safe": 0.99},
    )
    rows = run_findings.load_cases(CASES)
    try:
        run_findings.score(rows, proposed=False)
    except run_findings.ModelPathInUse as error:
        assert "path 'own'" in str(error)
    else:
        raise AssertionError("a model-path result was accepted as a rules measurement")
