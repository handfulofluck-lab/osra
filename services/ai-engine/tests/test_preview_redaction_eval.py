"""The paired preview evaluation (ADR-0076, #1981). No real model is loaded; each test names what it guards."""

import json
import re

import pytest

from eval.preview_redaction import run as ev
from own_model_service import LABELS, SWAP_PREP_V11_CONFIG_PATH, SWAP_PREP_V11_CONFIG_SHA256, LoadedModel, OwnModelRegistry, detect_language, load_serving_config

CONFIG = load_serving_config(SWAP_PREP_V11_CONFIG_PATH, SWAP_PREP_V11_CONFIG_SHA256)


def registry(scorer):
    models = {t: LoadedModel(tag=t, model_name=f"fake-{t}", model_sha256=t * 3, scorer=scorer) for t in ("v11", "v9b")}
    return OwnModelRegistry(config=CONFIG, models=models)


def probs(**high):
    return {label: high.get(label, 0.01) for label in LABELS}


def phone_rules(text):
    # The three rules of TextRedaction.kt. Python's \d matches Eastern Arabic digits, as Android's does.
    text = re.sub(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}", "[email]", text)
    text = re.sub(r"\+?\d[\d().\-\s]{6,}\d", "[phone]", text)
    return re.sub(r"\d{4,}", "[num]", text)


def test_fixtures_are_pinned_paired_and_redacted_by_the_phone_rules(tmp_path):
    rows = ev.load_fixtures()
    assert len(rows) == 22 and len({r["id"] for r in rows}) == 22
    for r in rows:
        assert r["redacted"] == phone_rules(r["original"]), r["id"]
        assert detect_language(r["original"]) == detect_language(r["redacted"]) == r["lang"], r["id"]
    changed = tmp_path / "f.json"
    changed.write_bytes(ev.FIXTURES.read_bytes().replace(b"E1-en", b"E1-xx"))
    with pytest.raises(SystemExit, match="digest"):
        ev.load_fixtures(changed)


def test_a_run_without_a_verdict_is_never_a_quiet_pass():
    def broken(_text):
        raise RuntimeError("synthetic")

    rows = ev.run_pairs(registry(broken), ev.load_fixtures())
    assert {r[v]["judged"] for r in rows for v in ("original", "redacted")} == {"inconclusive"}


def test_unstable_scores_are_inconclusive():
    calls = iter(range(10_000))
    rows = ev.run_pairs(registry(lambda _t: probs(grooming=0.9 if next(calls) % 2 else 0.1)), ev.load_fixtures()[:1])
    assert rows[0]["original"]["outcome"] == "unstable" and rows[0]["original"]["judged"] == "inconclusive"


def test_a_loss_caused_by_redaction_is_reported():
    rows = ev.run_pairs(registry(lambda t: probs(grooming=0.1 if "[phone]" in t else 0.9)), ev.load_fixtures()[:1])
    assert rows[0]["original"]["judged"] == "caught" and rows[0]["redacted"]["judged"] == "missed"
    assert ev.summarise(rows)["differs"] == ["E1-en"]


@pytest.mark.parametrize(
    ("label", "flagged", "expected"),
    [("grooming", ["grooming"], "caught"), ("grooming", ["violence"], "other_category"), ("grooming", [], "missed"),
     ("safe", ["violence"], "false_alarm"), ("safe", [], "quiet"), ("disputed", ["grooming"], "disputed")],
)
def test_judging(label, flagged, expected):
    assert ev.judge(label, {"outcome": "flagged" if flagged else "not_flagged", "flagged_categories": flagged}) == expected


def test_main_records_the_pins_and_never_overwrites(tmp_path):
    manifests = tmp_path / "m.json"
    manifests.write_text(json.dumps({"v11": {"a": "1"}, "v9b": {"a": "2"}}))
    seen = {}

    def loader(tag, path, *, max_len, expected_manifest):
        seen[tag] = expected_manifest
        return LoadedModel(tag=tag, model_name=tag, model_sha256=tag, scorer=lambda _t: probs())

    args = ["--config", str(SWAP_PREP_V11_CONFIG_PATH), "--config-sha256", SWAP_PREP_V11_CONFIG_SHA256,
            "--manifests", str(manifests), "--models-dir", str(tmp_path), "--out", str(tmp_path / "out")]
    assert ev.main(args, loader=loader) == 0
    summary = json.loads((tmp_path / "out" / "summary.json").read_text(encoding="utf-8"))
    assert summary["before"] == summary["after"] and summary["before"]["cutoffs"]["ar"]["violence"] == 0.87
    assert seen == {"v11": {"a": "1"}, "v9b": {"a": "2"}}
    assert "Keep this between us" not in (tmp_path / "out" / "rows.jsonl").read_text(encoding="utf-8")
    with pytest.raises(SystemExit, match="never overwritten"):
        ev.main(args, loader=loader)
