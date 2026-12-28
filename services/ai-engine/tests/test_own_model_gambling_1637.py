"""#1637: a serving config may mix seven-class checkpoints with eight-class ones (gambling last)."""

from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone
from uuid import uuid4

import pytest

import own_model_service as svc
from test_own_model_service import AMBIGUOUS_SHORT_TEXT, APPROVED_TEXT, TURKISH_TEXT, _zero_probs, armed_env  # noqa: F401


def _write_mixed_config(tmp_path, *, en_gambling=0.7, labels_by_tag=None, drop=(), extra=None):
    """The merged v11 routing config with v11 (en/id/ms) declared as an eight-class checkpoint."""
    raw = json.loads(svc.SWAP_PREP_V11_CONFIG_PATH.read_text(encoding="utf-8"))
    raw["labels_by_tag"] = {"v11": list(svc.LABELS_WITH_GAMBLING)} if labels_by_tag is None else labels_by_tag
    for lang, cut in (("en", en_gambling), ("id", 0.8), ("ms", 0.6)):
        if lang not in drop:
            raw["thresholds"][lang]["gambling"] = cut
    for lang, cut in (extra or {}).items():
        raw["thresholds"][lang]["gambling"] = cut
    path = tmp_path / "mixed.json"
    path.write_text(json.dumps(raw), encoding="utf-8")
    return path


def _mixed_registry(tmp_path, *, v11_scores, v9_scores=None):
    cfg = svc.load_serving_config(_write_mixed_config(tmp_path), expected_sha256=None)
    return svc.OwnModelRegistry(config=cfg, models={
        "v11": svc.LoadedModel("v11", "osra-own-v11", "c" * 64, lambda _t: dict(v11_scores)),
        "v9": svc.LoadedModel("v9", "osra-own-v9", "a" * 64, lambda _t: dict(v9_scores or _zero_probs())),
    })


def test_merged_configs_stay_seven_class():
    # Mutant: defaulting a tag without labels_by_tag to eight classes refuses every checkpoint in use today.
    for path in (svc.DEFAULT_SERVING_CONFIG_PATH, svc.SWAP_PREP_V11_CONFIG_PATH):
        cfg = svc.load_serving_config(path, expected_sha256=None)
        assert all(cfg.labels_for_tag(tag) == svc.LABELS for tag in cfg.active_tags)


def test_mixed_config_scores_both_formats(tmp_path):
    # Mutant: one label set for all tags makes either the seven-class or the eight-class language fail.
    registry = _mixed_registry(tmp_path, v11_scores=_zero_probs(gambling=0.75))
    lang, _, probs, flagged, _ = registry.score("anything", "en")
    assert (lang, flagged) == ("en", ("gambling",))
    assert tuple(probs) == svc.LABELS_WITH_GAMBLING
    _, _, probs, flagged, _ = registry.score("anything", "tr")
    assert flagged == () and tuple(probs) == svc.LABELS


def test_each_language_uses_its_own_gambling_cutoff(tmp_path):
    # Mutant: borrowing the English cut-off would flag Indonesian here (0.75 is above 0.7 and below 0.8).
    registry = _mixed_registry(tmp_path, v11_scores=_zero_probs(gambling=0.75))
    assert registry.score("anything", "en")[3] == ("gambling",)
    assert registry.score("anything", "id")[3] == ()
    assert registry.score("anything", "ms")[3] == ("gambling",)


def test_undetermined_latin_text_takes_the_strictest_gambling_cutoff(tmp_path):
    # Mutant: building the fallback from the seven labels drops gambling and the eight-class model answers 502.
    cfg = svc.load_serving_config(_write_mixed_config(tmp_path), expected_sha256=None)
    lang, cuts = svc.strict_latin_fallback(cfg)
    assert lang == "en" and cuts["gambling"] == 0.8
    registry = _mixed_registry(tmp_path, v11_scores=_zero_probs(gambling=0.75))
    assert registry.score(AMBIGUOUS_SHORT_TEXT)[3] == ()


def test_a_checkpoint_that_differs_from_its_declared_format_is_refused(tmp_path):
    # Mutant: accepting either format regardless of the config hides a wrong archive in a slot.
    seven = {str(i): label for i, label in enumerate(svc.LABELS)}
    eight = {str(i): label for i, label in enumerate(svc.LABELS_WITH_GAMBLING)}
    svc.verify_labels(seven)
    svc.verify_labels(eight, svc.LABELS_WITH_GAMBLING)
    for id2label, labels in ((eight, svc.LABELS), (seven, svc.LABELS_WITH_GAMBLING)):
        with pytest.raises(svc.AdapterUnavailable):
            svc.verify_labels(id2label, labels)
    moved = {str(i): label for i, label in enumerate(("gambling", *svc.LABELS))}
    with pytest.raises(svc.AdapterUnavailable):
        svc.verify_labels(moved, svc.LABELS_WITH_GAMBLING)
    for scores in (_zero_probs(), _zero_probs(gambling=float("nan"))):
        with pytest.raises(svc.AdapterUnavailable):
            _mixed_registry(tmp_path, v11_scores=scores).score("anything", "en")


@pytest.mark.parametrize("change", [
    {"labels_by_tag": {}},  # gambling cut-offs for a seven-class tag
    {"drop": ("ms",)},  # one language of the eight-class tag has no gambling cut-off
    {"extra": {"tr": 0.5}},  # tr runs on a seven-class tag
    {"labels_by_tag": {"v11": [*svc.LABELS, "scam"]}},
    {"labels_by_tag": {"v11": ["gambling", *svc.LABELS]}},
    {"labels_by_tag": {"v11": list(svc.LABELS_WITH_GAMBLING), "v11b": list(svc.LABELS)}},  # unused tag
    {"labels_by_tag": ["v11"]},
    {"labels_by_tag": {"v11": "gambling"}},
])
def test_a_config_whose_cutoffs_and_format_disagree_is_refused(tmp_path, change):
    # Mutant: skipping the per-tag comparison serves a class without a cut-off or a cut-off without a class.
    with pytest.raises(svc.AdapterUnavailable):
        svc.load_serving_config(_write_mixed_config(tmp_path, **change), expected_sha256=None)


def test_gambling_alone_is_never_critical():
    # Mutant: dropping WARNING_ONLY_LABELS turns a confident gambling score into a critical alert.
    probs = {**_zero_probs(), "gambling": 0.99, "self_harm": 0.9, "violence": 0.6}
    assert svc.severity_for_flagged(probs, ("gambling",)) == "warning"
    assert svc.severity_for_flagged(probs, ("violence", "gambling")) == "warning"
    assert svc.severity_for_flagged(probs, ("self_harm", "gambling")) == "critical"


@pytest.mark.parametrize("score,flagged", [(0.75, True), (0.65, False)])
def test_eight_class_reply_passes_the_receipt_check_end_to_end(armed_env, monkeypatch, tmp_path, score, flagged):
    # Mutant: leaving the seven labels in `staging_own_model.score_cpu` drops every eight-class reply.
    # Mutant: answering `parts_read`/`parts_total` as 1/1 in the receipt hides that a long text was read in part.
    import asyncio
    from time import monotonic

    import staging_own_model as own

    cfg = svc.load_serving_config(_write_mixed_config(tmp_path), expected_sha256=None)
    registry = svc.OwnModelRegistry(config=cfg, models={
        "v11": svc.LoadedModel("v11", "osra-own-v11", "c" * 64, lambda _t: svc.PartScores(
            _zero_probs(gambling=score), parts_read=3, parts_total=9)),
        "v9": svc.LoadedModel("v9", "osra-own-v9", "a" * 64, lambda _t: _zero_probs()),
    })
    monkeypatch.setattr(svc, "_registry", registry)
    monkeypatch.setenv("OSRA_OWN_MODEL_REGION", "eu-north-1")
    for tag, digest in (("V9", "a"), ("V9B", "b"), ("V11", "c")):
        monkeypatch.setenv(f"OSRA_STAGING_QA_{tag}_MODEL_SHA256", digest * 64)
        monkeypatch.setenv(f"OSRA_STAGING_QA_{tag}_THRESHOLDS_SHA256", registry.get_config().sha256)

    def run(text):
        return asyncio.run(own.score_cpu(
            text, str(uuid4()), datetime.now(timezone.utc) + timedelta(minutes=2), monotonic() + 5, "eu-north-1"))

    english = run(APPROVED_TEXT)
    assert set(english["categories"]) == set(svc.LABELS_WITH_GAMBLING)
    assert english["flagged_categories"] == (["gambling"] if flagged else [])
    assert (english["parts_read"], english["parts_total"]) == (3, 9)
    turkish = run(TURKISH_TEXT)
    assert turkish["model"] == "v9" and set(turkish["categories"]) == set(svc.LABELS)


def test_gambling_in_a_later_part_of_a_long_text_is_found():
    # Mutant: leaving the seven labels in `score_in_parts` refuses every reply of an eight-class checkpoint.
    def run(parts):
        return [[0.01] * 7 + [0.9 if 200 in part else 0.02] for part in parts]

    whole = list(range(300))
    parts = svc.split_parts(whole, [whole[start:start + 30] for start in range(0, 300, 30)], 126, 40)
    scores = svc.score_in_parts(parts, run, labels=svc.LABELS_WITH_GAMBLING)
    assert tuple(scores) == svc.LABELS_WITH_GAMBLING
    assert (scores["gambling"], scores["hate_speech"]) == (0.9, 0.01)
    with pytest.raises(svc.AdapterUnavailable):
        svc.score_in_parts(parts, run)


def test_a_partly_read_eight_class_text_says_so_and_keeps_gambling(tmp_path):
    # Mutant: losing the part counts or the eighth class when the registry rebuilds the scores.
    cfg = svc.load_serving_config(_write_mixed_config(tmp_path), expected_sha256=None)
    read = svc.PartScores(_zero_probs(gambling=0.75), parts_read=3, parts_total=9)
    registry = svc.OwnModelRegistry(
        config=cfg, models={"v11": svc.LoadedModel("v11", "osra-own-v11", "c" * 64, lambda _t: read)})
    _, _, probs, flagged, _ = registry.score("anything", "en")
    assert flagged == ("gambling",) and tuple(probs) == svc.LABELS_WITH_GAMBLING
    assert (probs.parts_read, probs.parts_total) == (3, 9)


def test_the_loader_hands_its_eight_classes_to_the_part_reader(tmp_path, monkeypatch):
    # Mutant: calling `score_in_parts` without `labels` in `load_hf_cpu_model` makes every eight-class answer fail.
    import contextlib
    import sys
    import types

    class Rows(list):
        cpu = lambda self: self  # noqa: E731
        tolist = lambda self: list(self)  # noqa: E731

    class Tokenizer:
        pad_token_id = 1
        num_special_tokens_to_add = staticmethod(lambda pair: 2)
        build_inputs_with_special_tokens = staticmethod(lambda part: [0, *part, 2])

        def __call__(self, text, **_):
            return {"input_ids": [10 + len(word) for word in text.split()]}

    class Model:
        eval = staticmethod(lambda: None)

        def __call__(self, input_ids, attention_mask):
            return types.SimpleNamespace(logits=[[0.01] * 7 + [0.9 if 19 in row else 0.02] for row in input_ids])

    torch = types.SimpleNamespace(
        set_num_threads=lambda _n: None, no_grad=contextlib.nullcontext, long=None, sigmoid=Rows,
        tensor=lambda rows, dtype: rows)
    monkeypatch.setitem(sys.modules, "torch", torch)
    monkeypatch.setitem(sys.modules, "transformers", types.SimpleNamespace(
        AutoTokenizer=types.SimpleNamespace(from_pretrained=lambda *_a, **_k: Tokenizer()),
        AutoModelForSequenceClassification=types.SimpleNamespace(from_pretrained=lambda *_a, **_k: Model())))
    (tmp_path / "config.json").write_text(
        json.dumps({"id2label": dict(enumerate(svc.LABELS_WITH_GAMBLING))}), encoding="utf-8")
    monkeypatch.setattr(svc, "manifest_of", lambda _dir: {"model.safetensors": "c" * 64})

    loaded = svc.load_hf_cpu_model("v11", tmp_path, labels=svc.LABELS_WITH_GAMBLING)
    scores = loaded.scorer("one two " * 200 + "\nblackjack")
    assert tuple(scores) == svc.LABELS_WITH_GAMBLING and scores["gambling"] == 0.9


def test_shared_serving_config_accepts_eight_class_default_and_refuses_unknown_labels(tmp_path):
    # Mutant: comparing `raw["labels"]` only to the seven `LABELS` refuses an eight-class serving config;
    # hardcoding `LABELS` when building thresholds or `ServingConfig` drops gambling for tags not in `labels_by_tag`;
    # dropping `SUPPORTED_LABEL_SETS` admits unknown or reordered labels.
    base = json.loads(svc.SWAP_PREP_V11_CONFIG_PATH.read_text(encoding="utf-8"))

    all_eight = json.loads(json.dumps(base))
    all_eight["labels"] = list(svc.LABELS_WITH_GAMBLING)
    for lang in all_eight["thresholds"]:
        all_eight["thresholds"][lang]["gambling"] = 0.7
    all_eight_path = tmp_path / "all-eight.json"
    all_eight_path.write_text(json.dumps(all_eight), encoding="utf-8")
    cfg_eight = svc.load_serving_config(all_eight_path, expected_sha256=None)
    assert cfg_eight.labels == svc.LABELS_WITH_GAMBLING
    assert all(cfg_eight.labels_for_tag(tag) == svc.LABELS_WITH_GAMBLING for tag in cfg_eight.active_tags)

    eight_default_mixed = json.loads(json.dumps(all_eight))
    eight_default_mixed["labels_by_tag"] = {"v9": list(svc.LABELS)}
    for lang, tag in eight_default_mixed["model_by_lang"].items():
        if tag == "v9":
            eight_default_mixed["thresholds"][lang].pop("gambling", None)
    mixed_path = tmp_path / "eight-default-mixed.json"
    mixed_path.write_text(json.dumps(eight_default_mixed), encoding="utf-8")
    cfg_mixed = svc.load_serving_config(mixed_path, expected_sha256=None)
    assert cfg_mixed.labels == svc.LABELS_WITH_GAMBLING
    assert cfg_mixed.labels_for_tag("v11") == svc.LABELS_WITH_GAMBLING
    assert cfg_mixed.labels_for_tag("v9b") == svc.LABELS_WITH_GAMBLING
    assert cfg_mixed.labels_for_tag("v9") == svc.LABELS

    for bad_labels in (
        [*svc.LABELS, "scam"],
        ["gambling", *svc.LABELS],
        list(svc.LABELS[:-1]),
        ["cyberbullying", 1],
        "gambling",
    ):
        bad = json.loads(json.dumps(base))
        bad["labels"] = bad_labels
        bad_path = tmp_path / "bad.json"
        bad_path.write_text(json.dumps(bad), encoding="utf-8")
        with pytest.raises(svc.AdapterUnavailable):
            svc.load_serving_config(bad_path, expected_sha256=None)
