"""The paired preview evaluation (ADR-0076, #1981). No real model is loaded; each test names what it guards."""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

import pytest

from eval.preview_redaction import pack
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


def test_engine_mode_uses_the_engines_own_settings_and_prints_no_text(monkeypatch, capsys):
    monkeypatch.setenv("OSRA_OWN_MODEL_SERVING_CONFIG", SWAP_PREP_V11_CONFIG_PATH.name)
    monkeypatch.setenv("OSRA_OWN_MODEL_SERVING_CONFIG_SHA256", SWAP_PREP_V11_CONFIG_SHA256)
    monkeypatch.setattr(ev, "image_digest", lambda: "sha256:made-up")
    models = {t: LoadedModel(tag=t, model_name=t, model_sha256=t, scorer=lambda _t: probs(grooming=0.6)) for t in ("v11", "v9b")}
    assert ev.run_with_engine_settings(lambda: OwnModelRegistry(models=models)) == 0
    lines = capsys.readouterr().out.splitlines()
    rows = [json.loads(x.split(" ", 1)[1]) for x in lines if x.startswith("PREVIEW_EVAL_ROW ")]
    summary = json.loads(lines[-1].removeprefix("PREVIEW_EVAL_SUMMARY "))
    # 0.6 is under the English cut-off of this file and over the Arabic one, so the engine's settings decided.
    assert {(r["lang"], r["original"]["outcome"]) for r in rows} == {("en", "not_flagged"), ("ar", "flagged")}
    assert summary["image"] == "sha256:made-up" and summary["before"] == summary["after"]
    assert summary["before"]["models"] == {"v11": "v11", "v9b": "v9b"}
    assert not any(item["original"] in line or item["redacted"] in line for line in lines for item in ev.load_fixtures())


def test_engine_mode_refuses_a_missing_or_changed_configuration(monkeypatch):
    monkeypatch.delenv("OSRA_OWN_MODEL_SERVING_CONFIG", raising=False)
    with pytest.raises(SystemExit, match="is not set"):
        ev.run_with_engine_settings()
    models = {t: LoadedModel(tag=t, model_name=t, model_sha256=t, scorer=lambda _t: probs()) for t in ("v11", "v9", "v9b")}
    with pytest.raises(SystemExit, match="changed during the run"):
        ev.evaluate(OwnModelRegistry(config=CONFIG, models=models), reread=load_serving_config)


def test_image_digest_is_read_from_the_platform(tmp_path):
    answer = tmp_path / "meta.json"
    answer.write_text(json.dumps({"ImageID": "sha256:abc"}))
    assert ev.image_digest({"ECS_CONTAINER_METADATA_URI_V4": answer.as_uri()}) == "sha256:abc"
    assert ev.image_digest({}) is None


def test_the_packed_command_fits_and_reaches_the_runner():
    # Run for real as the task would: unpacked elsewhere, engine code found in the working folder, and stopped by the
    # missing settings before any model is touched.
    argv = pack.command()
    env = {k: v for k, v in os.environ.items() if not k.startswith("OSRA_")}
    done = subprocess.run([sys.executable, *argv[1:]], cwd=Path(__file__).parents[1], env=env, capture_output=True, text=True, timeout=120)
    assert done.returncode == 1 and "OSRA_OWN_MODEL_SERVING_CONFIG is not set" in done.stderr
