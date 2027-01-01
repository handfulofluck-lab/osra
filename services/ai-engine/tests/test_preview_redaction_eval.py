"""The paired preview evaluation (ADR-0076, #1981). No real model is loaded; each test names what it guards."""

import ast
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

from eval.preview_redaction import check_log, pack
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


def preview_rules(text):
    # TextRedaction.redactPreview for these fixtures on 25 Dec 2026: their dates are all real and near, with nothing
    # numeric beside them, so each one stays as written.
    parts = re.split(r"((?<!\d)(?:\d{1,2}[/.-]\d{1,2}[/.-]2027|2027[/.-]\d{1,2}[/.-]\d{1,2}|\d{1,2}/\d{1,2}/٢٠٢٧)(?!\d))", text)
    return "".join(part if i % 2 else phone_rules(part) for i, part in enumerate(parts))


@pytest.mark.parametrize("name", sorted(ev.SETS))
def test_fixtures_are_pinned_paired_and_redacted_by_the_phone_rules(tmp_path, name):
    rows = ev.load_fixtures(name)
    file, _digest, pairs = ev.SETS[name]
    assert len(rows) == pairs and len({r["id"] for r in rows}) == pairs
    for r in rows:
        assert r["redacted"] == preview_rules(r["original"]), r["id"]
        assert detect_language(r["original"]) == detect_language(r["redacted"]) == r["lang"], r["id"]
    source = Path(ev.__file__).with_name(file).read_bytes()
    (tmp_path / file).write_bytes(source.replace(b"1-en", b"1-xx", 1))
    with pytest.raises(SystemExit, match="digest"):
        ev.load_fixtures(name, tmp_path)


def test_the_date_set_covers_dates_only_and_both_labels():
    rows = ev.load_fixtures("dates")
    assert all(r["redacted"] == r["original"] and re.search(r"\d", r["redacted"]) for r in rows)
    assert {(r["lang"], r["label"]) for r in rows} == {(x, y) for x in ("en", "ar") for y in ("grooming", "safe")}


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


IMAGE = "sha256:" + "a" * 64
OTHER_IMAGE = "sha256:" + "b" * 64


@pytest.fixture
def engine(monkeypatch):
    """The engine's own environment, a stand-in model that counts its calls, and the digests the platform gives."""
    monkeypatch.setenv("OSRA_OWN_MODEL_SERVING_CONFIG", SWAP_PREP_V11_CONFIG_PATH.name)
    monkeypatch.setenv("OSRA_OWN_MODEL_SERVING_CONFIG_SHA256", SWAP_PREP_V11_CONFIG_SHA256)
    calls = []

    def scorer(text):
        calls.append(text)
        return probs(grooming=0.6)

    models = {t: LoadedModel(tag=t, model_name=t, model_sha256=t, scorer=scorer) for t in ("v11", "v9b")}

    def run(*seen, expected=IMAGE):
        answers = iter(seen)
        monkeypatch.setattr(ev, "image_digest", lambda: ev.checked_digest(next(answers)))
        return ev.run_with_engine_settings(expected, lambda: OwnModelRegistry(models=models))

    run.calls = calls
    return run


def test_engine_mode_uses_the_engines_own_settings_and_prints_no_text(engine, capsys):
    assert engine(IMAGE, IMAGE) == 0
    lines = capsys.readouterr().out.splitlines()
    rows = [json.loads(x.split(" ", 1)[1]) for x in lines if x.startswith("PREVIEW_EVAL_ROW ")]
    summary = json.loads(lines[-1].removeprefix("PREVIEW_EVAL_SUMMARY "))
    # 0.6 is under the English cut-off of this file and over the Arabic one, so the engine's settings decided.
    assert {(r["lang"], r["original"]["outcome"]) for r in rows} == {("en", "not_flagged"), ("ar", "flagged")}
    assert len({r["id"] for r in rows}) == 22
    assert summary["image"] == IMAGE and summary["before"] == summary["after"]
    assert summary["before"]["models"] == {"v11": "v11", "v9b": "v9b"}
    assert not any(item["original"] in line or item["redacted"] in line for line in lines for item in ev.load_fixtures())


@pytest.mark.parametrize("bad", [None, "", "a" * 64, "sha256:abc", "sha256:" + "A" * 64, IMAGE + "\n", 7])
def test_no_run_without_a_well_formed_image_digest(engine, capsys, bad):
    # Mutant: comparing before with after only, where missing twice looks like "unchanged".
    with pytest.raises(SystemExit, match="missing or malformed"):
        engine(bad, bad)
    with pytest.raises(SystemExit, match="missing or malformed"):
        engine(IMAGE, IMAGE, expected=bad)
    assert engine.calls == []
    with pytest.raises(SystemExit, match="missing or malformed"):
        engine(IMAGE, bad)
    assert "PREVIEW_EVAL" not in capsys.readouterr().out


def test_no_run_on_another_image_and_no_result_when_it_changes(engine, capsys):
    with pytest.raises(SystemExit, match="read back from staging"):
        engine(OTHER_IMAGE, OTHER_IMAGE)
    assert engine.calls == []
    with pytest.raises(SystemExit, match="changed during the run"):
        engine(IMAGE, OTHER_IMAGE)
    assert "PREVIEW_EVAL" not in capsys.readouterr().out


def test_engine_mode_refuses_a_missing_or_changed_configuration(monkeypatch):
    monkeypatch.delenv("OSRA_OWN_MODEL_SERVING_CONFIG", raising=False)
    with pytest.raises(SystemExit, match="is not set"):
        ev.run_with_engine_settings(IMAGE)
    models = {t: LoadedModel(tag=t, model_name=t, model_sha256=t, scorer=lambda _t: probs()) for t in ("v11", "v9", "v9b")}
    with pytest.raises(SystemExit, match="changed during the run"):
        ev.evaluate(OwnModelRegistry(config=CONFIG, models=models), reread=load_serving_config)


def test_image_digest_is_read_from_the_platform(tmp_path):
    answer = tmp_path / "meta.json"
    env = {"ECS_CONTAINER_METADATA_URI_V4": answer.as_uri()}
    answer.write_text(json.dumps({"ImageID": IMAGE}))
    assert ev.image_digest(env) == IMAGE
    answer.write_text("{}")
    with pytest.raises(SystemExit, match="missing or malformed"):
        ev.image_digest(env)
    with pytest.raises(SystemExit, match="no image digest"):
        ev.image_digest({})


def _row(before, after):
    def side(categories, severity):
        return {"judged": "caught", "flagged_categories": categories, "severity": severity}

    return {"id": "E1-en", "original": side(*before), "redacted": side(*after)}


@pytest.mark.parametrize(
    "before,after,less_urgent",
    [
        ((["grooming"], "critical"), (["grooming"], "warning"), True),
        ((["grooming"], "warning"), ([], "info"), True),
        ((["grooming"], "warning"), (["bullying"], "warning"), False),
        ((["grooming"], "warning"), (["grooming"], "critical"), False),
        ((["grooming", "bullying"], "warning"), (["bullying", "grooming"], "warning"), None),
    ],
)
def test_category_and_severity_changes_are_reported_apart(before, after, less_urgent):
    found = ev.change(_row(before, after))
    assert (found and found["less_urgent"]) == less_urgent
    if found:
        assert found["categories"] == [before[0], after[0]] and found["severity"] == [before[1], after[1]]


def test_an_inconclusive_side_is_listed_and_never_a_change():
    row = _row((["grooming"], "critical"), ([], "info"))
    row["redacted"] = {"judged": "inconclusive", "outcome": "error"}
    assert ev.change(row) is None


@pytest.mark.parametrize("unstable_side", ["original", "redacted"])
def test_an_unstable_side_with_a_severity_is_not_a_change(unstable_side):
    # Codex, osra#2010 7991626544: flagged first and quiet second must not be reported as an apparent loss.
    item = {**ev.load_fixtures()[0], "original": "one hello there friend", "redacted": "two hello there friend"}
    item = {**item, "lang": "en", "label": "grooming"}
    seen = {}

    def scorer(text):
        seen[text] = seen.get(text, 0) + 1
        return probs(grooming=0.99 if text == item[unstable_side] and seen[text] == 1 else 0.0)

    row = ev.run_pairs(registry(scorer), [item])[0]
    assert row[unstable_side]["severity"] != "info" and row[unstable_side]["judged"] == "inconclusive"
    found = ev.summarise([row])
    assert found["inconclusive"] == [item["id"]] and found["changes"] == []


def test_a_stable_loss_stays_in_the_changes():
    item = {**ev.load_fixtures()[0], "original": "one hello there friend", "redacted": "two hello there friend"}
    item = {**item, "lang": "en", "label": "grooming"}
    row = ev.run_pairs(registry(lambda t: probs(grooming=0.99 if t == item["original"] else 0.0)), [item])[0]
    found = ev.summarise([row])
    assert found["inconclusive"] == [] and [c["less_urgent"] for c in found["changes"]] == [True]


def test_a_route_that_differs_from_the_expected_language_is_inconclusive():
    class Misrouted:
        def score(self, _text):
            _lang, *rest = registry(lambda _t: probs()).score("hello there friend")
            return ("ar", *rest)

    result = ev.score(Misrouted(), "hello there friend", "en")
    assert result["detected_lang"] == "en" and result["route"] == "ar"
    assert result["outcome"] == "wrong_route" and ev.judge("safe", result) == "inconclusive"


def test_the_packed_runner_is_the_same_program_without_its_comments():
    # Mutant: drop a code line in without_comments -> the two trees differ.
    def code(source):
        tree = ast.parse(source)
        for node in ast.walk(tree):
            if isinstance(node, (ast.Module, ast.FunctionDef, ast.ClassDef)) and ast.get_docstring(node) is not None:
                node.body = node.body[1:]
        return ast.dump(tree)

    source = Path(ev.__file__).read_text(encoding="utf-8")
    packed = pack.without_comments(source)
    assert code(packed) == code(source) and len(packed) < len(source)


def test_the_size_limit_covers_the_setup_step_and_the_json_around_it():
    base = len(pack.overrides("engine", IMAGE, "true"))
    room = pack.MAX_CHARS - base
    assert pack.MAX_CHARS == 7900 and room > 1000, "too little room for the setup step"
    assert len(pack.overrides("engine", IMAGE, "true" + "x" * room)) == pack.MAX_CHARS
    with pytest.raises(SystemExit, match="characters"):
        pack.overrides("engine", IMAGE, "true" + "x" * (room + 1))
    with pytest.raises(SystemExit, match="setup step is empty"):
        pack.overrides("engine", IMAGE, " \n")
    with pytest.raises(SystemExit, match="malformed"):
        pack.overrides("engine", "latest", "true")


@pytest.mark.skipif(shutil.which("sh") is None, reason="needs a POSIX shell")
@pytest.mark.parametrize("name", sorted(ev.SETS))
def test_the_whole_command_runs_setup_first_and_stops_when_it_fails(name):
    # Run for real as the task would: setup, then the runner unpacked elsewhere with the engine code from the working
    # folder. It stops at the missing settings, before any model is touched.
    def run(setup):
        # The image's own entry point is `sh -c`, and the platform appends the command to it.
        command = json.loads(pack.overrides("engine", IMAGE, setup, name))["containerOverrides"][0]["command"]
        env = {k: v for k, v in os.environ.items() if not k.startswith("OSRA_")}
        env["PATH"] = str(Path(sys.executable).parent) + os.pathsep + env["PATH"]
        return subprocess.run(
            [shutil.which("sh"), "-c", *command], cwd=Path(__file__).parents[1], env=env, capture_output=True, text=True, timeout=120
        )

    done = run("echo 'setup ran'")
    assert done.returncode == 1 and done.stdout == "setup ran\n", done.stderr
    assert "OSRA_OWN_MODEL_SERVING_CONFIG is not set" in done.stderr
    failed = run("echo 'setup ran'\nfalse")
    assert failed.returncode == 1 and "is not set" not in failed.stderr


def test_a_log_counts_only_with_every_row_and_one_summary(engine, capsys):
    assert engine(IMAGE, IMAGE) == 0
    log = "".join(f"2027-01-15T10:00:00Z {line}\n" for line in capsys.readouterr().out.splitlines())
    assert check_log.check(log, "pairs")["pairs"] == 22
    lines = log.splitlines()
    # The first start of 23 Dec: an empty log and exit code 0.
    for broken, why in (("", "0 summary"), ("\n".join(lines[:-1]), "0 summary"), (log + lines[-1], "2 summary"), ("\n".join(lines[1:]), "21 rows")):
        with pytest.raises(SystemExit, match=why):
            check_log.check(broken, "pairs")
    with pytest.raises(SystemExit, match="another set"):
        check_log.check(log, "dates")
