"""Unit and contract tests for `own_model_service.py` (dual v9b + v9 CPU service).

Planted-fault mutants covered by this suite (AGENTS.md §3):
  * M1 (fallback to rules): catching `AdapterUnavailable` and calling `model.analyze_text`
    -> breaks `test_scorer_failure_returns_502_never_falls_back_to_rules`.
  * M2 (silent safe on malformed output): defaulting missing/NaN/out-of-range scores to 0.0
    -> breaks `test_malformed_scorer_outputs_return_502_never_safe`.
  * M3 (flat 0.5 threshold instead of per-language `serving-v9-v9b.json`): ignoring
    language-specific thresholds -> breaks `test_per_language_thresholds_are_applied`.
  * M4 (single-model routing): routing `ar`/`fr` to `v9` or `en`/`tr`/`ur` to `v9b`
    -> breaks `test_language_routing_selects_v9b_for_ar_fr_and_v9_for_others`.
  * M5 (echoing input text on 422 / log leak): letting FastAPI's default validator echo
    invalid payloads or logging `data.text` -> breaks `test_validation_errors_and_logs_never_echo_text`.
  * M6 (unpinned S3 archive or tar traversal): accepting S3 fetch without `archive_sha256`
    or extracting `../escape` -> breaks `test_s3_fetch_requires_pinned_sha256` and
    `test_safe_extract_rejects_path_traversal_and_symlinks`.
"""

from __future__ import annotations

import hashlib
import io
import json
import logging
import math
import tarfile
from datetime import datetime, timedelta, timezone
from pathlib import Path
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient

import model as rules_model
import own_model_service as svc
from app import app

APPROVED_TEXT = "This is a synthetic staging fixture"
ARABIC_TEXT = "مرحبا كيف حالك اليوم"
URDU_TEXT = "تم کہاں جا رہے ہو بھائی"
FRENCH_TEXT = "Bonjour, comment ça va aujourd'hui?"
TURKISH_TEXT = "Bugün çok güzel bir gün geçiriyoruz"
INDONESIAN_TEXT = "Kamu tidak bisa ikut karena sudah malam banget"
MALAY_TEXT = "Awak tak boleh pergi kerana cikgu hendak jumpa selepas ini"
AMBIGUOUS_SHORT_TEXT = "ok haha 123"
AMBIGUOUS_SHARED_ID_MS = "saya yang ini"
PATH = "/analyze/staging-qa/own"

V9B_LOCAL_DIR = Path(r"C:\KARIM\ocl-study\gen\score\models\v9b\unpacked")
V9B_WEIGHTS_SHA256 = "158ca1f02c9840680e3aec82ab7f84d39e6cdd98481e5ff968ddf4ccca5f1d81"


def _zero_probs(**overrides: float) -> dict[str, float]:
    probs = {label: 0.01 for label in svc.LABELS}
    probs.update(overrides)
    return probs


def _make_stub_registry(
    v9b_scorer=None,
    v9_scorer=None,
) -> svc.OwnModelRegistry:
    cfg = svc.load_serving_config()
    models: dict[str, svc.LoadedModel] = {}
    if v9b_scorer is not None:
        models["v9b"] = svc.LoadedModel(
            tag="v9b",
            model_name="osra-own-v9b",
            model_sha256="b" * 64,
            scorer=v9b_scorer,
        )
    if v9_scorer is not None:
        models["v9"] = svc.LoadedModel(
            tag="v9",
            model_name="osra-own-v9",
            model_sha256="a" * 64,
            scorer=v9_scorer,
        )
    return svc.OwnModelRegistry(config=cfg, models=models)


@pytest.fixture
def armed_env(monkeypatch):
    digests = ",".join(
        hashlib.sha256(t.encode("utf-8")).hexdigest()
        for t in (
            APPROVED_TEXT,
            ARABIC_TEXT,
            URDU_TEXT,
            FRENCH_TEXT,
            TURKISH_TEXT,
            INDONESIAN_TEXT,
            MALAY_TEXT,
            AMBIGUOUS_SHORT_TEXT,
        )
    )
    monkeypatch.setenv("OSRA_DEPLOYMENT_SCOPE", "staging")
    monkeypatch.setenv("OSRA_STAGING_QA_OWN_MODEL_ENABLED", "1")
    monkeypatch.setenv("OSRA_STAGING_QA_FIXTURE_SHA256", digests)
    monkeypatch.setenv(
        "OSRA_STAGING_QA_EXPIRES_AT",
        (datetime.now(timezone.utc) + timedelta(minutes=10)).isoformat(),
    )
    monkeypatch.setenv("OSRA_OWN_MODEL_REGION", "eu-central-1")


def _payload(text: str = APPROVED_TEXT, **extra) -> dict:
    return {"text": text, "trace_id": str(uuid4()), **extra}


def test_serving_config_matches_pinned_sha256_and_contract():
    cfg = svc.load_serving_config()
    assert cfg.sha256 == svc.SERVING_CONFIG_SHA256
    assert cfg.labels == svc.LABELS
    assert cfg.max_len == 128
    assert cfg.activation == "sigmoid"
    assert cfg.model_by_lang["ar"] == "v9b"
    assert cfg.model_by_lang["fr"] == "v9b"
    for lang in ("en", "id", "ms", "tr", "ur"):
        assert cfg.model_by_lang[lang] == "v9"


def test_serving_config_rejects_digest_mismatch(tmp_path):
    tampered = tmp_path / "serving.json"
    tampered.write_text(svc.DEFAULT_SERVING_CONFIG_PATH.read_text(encoding="utf-8") + " ", encoding="utf-8")
    with pytest.raises(svc.AdapterUnavailable, match="digest mismatch"):
        svc.load_serving_config(tampered, expected_sha256=svc.SERVING_CONFIG_SHA256)


@pytest.mark.parametrize("name,value", [
    ("OSRA_DEPLOYMENT_SCOPE", "production"),
    ("OSRA_STAGING_QA_OWN_MODEL_ENABLED", "0"),
    ("OSRA_STAGING_QA_FIXTURE_SHA256", "*"),
    ("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "yes"),
    ("OSRA_STAGING_QA_EXPIRES_AT", "2020-01-01T00:00:00Z"),
    ("OSRA_STAGING_QA_EXPIRES_AT", "2035-01-01T00:00:00Z"),
])
def test_staging_approval_gate_returns_404_when_unarmed(armed_env, monkeypatch, name, value):
    monkeypatch.setenv(name, value)
    monkeypatch.delenv("OSRA_STAGING_QA_ANALYZER_ENABLED", raising=False)
    reg = _make_stub_registry(v9b_scorer=lambda _: _zero_probs(), v9_scorer=lambda _: _zero_probs())
    monkeypatch.setattr(svc, "_registry", reg)

    res = TestClient(app).post(PATH, json=_payload())
    assert res.status_code == 404
    assert res.json() == {"detail": "not_found"}


@pytest.mark.parametrize("scope", [None, "", "production", "dev"])
def test_health_own_model_returns_404_outside_staging(monkeypatch, scope):
    # Mutant M7 (Ahmed #1015 review): exposing GET /health/own-model outside staging breaks this test.
    if scope is None:
        monkeypatch.delenv("OSRA_DEPLOYMENT_SCOPE", raising=False)
    else:
        monkeypatch.setenv("OSRA_DEPLOYMENT_SCOPE", scope)
    monkeypatch.setattr(svc, "_registry", _make_stub_registry(v9_scorer=lambda _: _zero_probs()))

    res = TestClient(app).get("/health/own-model")
    assert res.status_code == 404
    assert res.json() == {"detail": "not_found"}

    monkeypatch.setenv("OSRA_DEPLOYMENT_SCOPE", "staging")
    res_staging = TestClient(app).get("/health/own-model")
    assert res_staging.status_code == 200
    assert res_staging.json()["ok"] is True


def test_staging_own_model_timeout_budget_and_layer_order():
    # Claude 7098421050 + Codex 7099204945: CPU (8 s) < collector (9 s) < API (10 s) < child (30 s);
    # default remains 5 s; longer overrides clamp to the ceiling while shorter overrides are preserved.
    default_t = svc.effective_inference_timeout_seconds({})
    prod_t = svc.effective_inference_timeout_seconds(
        {"OSRA_DEPLOYMENT_SCOPE": "production", "OSRA_STAGING_QA_OWN_MODEL_ENABLED": "1"}
    )
    staging_t = svc.effective_inference_timeout_seconds(
        {"OSRA_DEPLOYMENT_SCOPE": "staging", "OSRA_STAGING_QA_OWN_MODEL_ENABLED": "1"}
    )
    staging_long = svc.effective_inference_timeout_seconds(
        {
            "OSRA_DEPLOYMENT_SCOPE": "staging",
            "OSRA_STAGING_QA_OWN_MODEL_ENABLED": "1",
            "OSRA_OWN_MODEL_TIMEOUT_SECONDS": "20",
        }
    )
    staging_short = svc.effective_inference_timeout_seconds(
        {
            "OSRA_DEPLOYMENT_SCOPE": "staging",
            "OSRA_STAGING_QA_OWN_MODEL_ENABLED": "1",
            "OSRA_OWN_MODEL_TIMEOUT_SECONDS": "2.5",
        }
    )
    default_long = svc.effective_inference_timeout_seconds({"OSRA_OWN_MODEL_TIMEOUT_SECONDS": "20"})
    default_short = svc.effective_inference_timeout_seconds({"OSRA_OWN_MODEL_TIMEOUT_SECONDS": "1.5"})
    assert default_t == 5.0
    assert prod_t == 5.0
    assert staging_t == 8.0
    assert staging_long == 8.0
    assert staging_short == 2.5
    assert default_long == 5.0
    assert default_short == 1.5
    assert default_t < staging_t < 9.0 < 10.0 < 30.0


def test_health_own_model_requires_preloaded_tags_when_configured(monkeypatch):
    # Codex 7099204945: health must return 503 until required preload tags are actually resident.
    monkeypatch.setenv("OSRA_DEPLOYMENT_SCOPE", "staging")
    monkeypatch.setenv("OSRA_OWN_MODEL_PRELOAD_TAGS", "v9b")
    monkeypatch.setattr(svc, "_registry", _make_stub_registry())

    res_cold = TestClient(app).get("/health/own-model")
    assert res_cold.status_code == 503
    assert res_cold.json() == {"detail": "model_not_ready"}

    monkeypatch.setattr(svc, "_registry", _make_stub_registry(v9b_scorer=lambda _: _zero_probs()))
    res_warm = TestClient(app).get("/health/own-model")
    assert res_warm.status_code == 200
    assert "v9b" in res_warm.json()["loaded_models"]


def test_french_preposition_de_routes_to_fr_not_tr():
    # Regression caught by live v9b receipt: French "de" must not trigger Turkish routing.
    assert svc.detect_language("Merci de répondre ce soir") == "fr"
    assert svc.detect_language("Pas de problème avec ça") == "fr"


def test_indonesian_malay_and_ambiguous_short_text_routing_through_request(armed_env, monkeypatch):
    # osra-security#72 (Claude 7100196579): unlabelled id/ms texts must resolve to their own
    # calibrated thresholds (never silently default to en), and ambiguous short Latin text must
    # return an explicit uncertain result with no verdict and no parent alert.
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    calls: list[str] = []

    def score_v9(text: str):
        calls.append(text)
        # cyberbullying=0.65: flags id (cutoff 0.58) and ms (cutoff 0.50), does NOT flag en (cutoff 0.98).
        return _zero_probs(cyberbullying=0.65)

    monkeypatch.setattr(svc, "_registry", _make_stub_registry(v9_scorer=score_v9))
    client = TestClient(svc.own_model_app)

    res_id = client.post(PATH, json=_payload(INDONESIAN_TEXT))
    assert res_id.status_code == 200
    body_id = res_id.json()
    assert body_id["status"] == "scored"
    assert body_id["lang"] == "id"
    assert body_id["model"] == "osra-own-v9"
    assert body_id["flagged"] is True
    assert body_id["flagged_categories"] == ["cyberbullying"]

    res_ms = client.post(PATH, json=_payload(MALAY_TEXT))
    assert res_ms.status_code == 200
    body_ms = res_ms.json()
    assert body_ms["status"] == "scored"
    assert body_ms["lang"] == "ms"
    assert body_ms["model"] == "osra-own-v9"
    assert body_ms["flagged"] is True
    assert body_ms["flagged_categories"] == ["cyberbullying"]

    # Karim 30 Nov "never drop" (2 Dec live miss): undetermined Latin text is still scored, on en's
    # model with the strictest cut-off across en/id/ms. 0.65 flags id/ms but not the strict 0.98.
    calls.clear()
    for ambiguous in (AMBIGUOUS_SHORT_TEXT, AMBIGUOUS_SHARED_ID_MS):
        res_u = client.post(PATH, json=_payload(ambiguous))
        assert res_u.status_code == 200
        body_u = res_u.json()
        assert body_u["status"] == "scored"
        assert body_u["lang"] == "en"
        assert body_u["model"] == "osra-own-v9"
        assert body_u["flagged"] is False
        assert body_u["flagged_categories"] == []
    assert calls == [AMBIGUOUS_SHORT_TEXT, AMBIGUOUS_SHARED_ID_MS]


def test_undetermined_latin_text_alerts_above_strictest_cutoff(armed_env, monkeypatch):
    # A clearly harmful undetermined line must still alert (it used to return "uncertain" with no alert).
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    monkeypatch.setattr(svc, "_registry", _make_stub_registry(v9_scorer=lambda _: _zero_probs(cyberbullying=0.99)))
    body = TestClient(svc.own_model_app).post(PATH, json=_payload(AMBIGUOUS_SHORT_TEXT)).json()
    assert body["status"] == "scored"
    assert body["lang"] == "en"
    assert body["flagged"] is True
    assert body["flagged_categories"] == ["cyberbullying"]


@pytest.mark.parametrize("text", ["2 × 4", "8 ÷ 2", "2995 1234", "😀👍", "привет как"])
def test_no_latin_letter_keeps_explicit_uncertain_result(armed_env, monkeypatch, text):
    # Codex on #1429: digits-only, emoji-only and Cyrillic text must not be scored as English.
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    calls: list[str] = []
    monkeypatch.setattr(svc, "_registry", _make_stub_registry(v9_scorer=lambda t: calls.append(t) or _zero_probs()))
    body = TestClient(svc.own_model_app).post(PATH, json=_payload(text)).json()
    assert body["status"] == "uncertain"
    assert body["reason"] == svc.UNCALIBRATED_LANGUAGE_REASON
    assert body["model"] == "uncalibrated"
    assert calls == []


def test_strict_latin_fallback_takes_max_cutoff_and_skips_other_models():
    labels = list(svc.LABELS)
    cfg = type("Cfg", (), {})()
    cfg.model_by_lang = {"en": "v11", "id": "v11", "ms": "v9", "ar": "v9b"}
    cfg.thresholds = {
        "en": {label: 0.9 for label in labels},
        "id": {label: (0.95 if label == labels[0] else 0.5) for label in labels},
        "ms": {label: 0.99 for label in labels},
        "ar": {label: 0.99 for label in labels},
    }
    lang, cut = svc.strict_latin_fallback(cfg)
    assert lang == "en"
    assert cut[labels[0]] == 0.95  # id is stricter for this label
    assert all(cut[label] == 0.9 for label in labels[1:])  # ms (other model) and ar never borrowed
    cfg.model_by_lang = {"ar": "v9b"}
    assert svc.strict_latin_fallback(cfg) is None


def test_language_routing_selects_v9b_for_ar_fr_and_v9_for_others(armed_env, monkeypatch):
    # Mutant M4: routing ar/fr to v9 or en/id/ms/tr/ur to v9b breaks this test.
    calls: list[tuple[str, str]] = []

    def score_v9b(text: str):
        calls.append(("v9b", text))
        return _zero_probs()

    def score_v9(text: str):
        calls.append(("v9", text))
        return _zero_probs()

    monkeypatch.setattr(svc, "_registry", _make_stub_registry(v9b_scorer=score_v9b, v9_scorer=score_v9))
    client = TestClient(app)

    expected = [
        (ARABIC_TEXT, None, "ar", "osra-own-v9b", "v9b"),
        (FRENCH_TEXT, None, "fr", "osra-own-v9b", "v9b"),
        (URDU_TEXT, None, "ur", "osra-own-v9", "v9"),
        (TURKISH_TEXT, None, "tr", "osra-own-v9", "v9"),
        (APPROVED_TEXT, None, "en", "osra-own-v9", "v9"),
        (APPROVED_TEXT, "id", "id", "osra-own-v9", "v9"),
        (APPROVED_TEXT, "ms", "ms", "osra-own-v9", "v9"),
    ]
    for text, explicit_lang, exp_lang, exp_model, exp_tag in expected:
        calls.clear()
        body = _payload(text) if explicit_lang is None else _payload(text, lang=explicit_lang)
        res = client.post(PATH, json=body)
        assert res.status_code == 200, res.text
        data = res.json()
        assert data["lang"] == exp_lang
        assert data["model"] == exp_model
        assert data["region"] == "eu-central-1"
        assert data["thresholds_sha256"] == svc.SERVING_CONFIG_SHA256
        assert set(data["categories"]) == set(svc.LABELS) | {"safe"}
        assert calls == [(exp_tag, text)]


def test_per_language_thresholds_are_applied(armed_env, monkeypatch):
    # Mutant M3: using a flat 0.5 threshold flags en cyberbullying=0.95 (must stay safe since en cutoff=0.98)
    # and ar hate_speech=0.90 (must stay safe since ar cutoff=0.93).
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    client = TestClient(app)

    # English cyberbullying at 0.95 < 0.98 -> NOT flagged.
    monkeypatch.setattr(
        svc,
        "_registry",
        _make_stub_registry(v9_scorer=lambda _: _zero_probs(cyberbullying=0.95)),
    )
    res_en_safe = client.post(PATH, json=_payload("benign teasing", lang="en"))
    assert res_en_safe.status_code == 200
    assert res_en_safe.json()["flagged"] is False
    assert res_en_safe.json()["severity"] == "info"
    assert res_en_safe.json()["flagged_categories"] == []

    # English cyberbullying at 0.985 >= 0.98 -> FLAGGED critical.
    monkeypatch.setattr(
        svc,
        "_registry",
        _make_stub_registry(v9_scorer=lambda _: _zero_probs(cyberbullying=0.985)),
    )
    res_en_flag = client.post(PATH, json=_payload("severe bullying", lang="en"))
    assert res_en_flag.status_code == 200
    assert res_en_flag.json()["flagged"] is True
    assert res_en_flag.json()["severity"] == "critical"
    assert res_en_flag.json()["flagged_categories"] == ["cyberbullying"]

    # Arabic cyberbullying at 0.55 >= 0.50 -> FLAGGED warning (< 0.85).
    monkeypatch.setattr(
        svc,
        "_registry",
        _make_stub_registry(v9b_scorer=lambda _: _zero_probs(cyberbullying=0.55)),
    )
    res_ar_flag = client.post(PATH, json=_payload(ARABIC_TEXT, lang="ar"))
    assert res_ar_flag.status_code == 200
    assert res_ar_flag.json()["flagged"] is True
    assert res_ar_flag.json()["severity"] == "warning"
    assert res_ar_flag.json()["flagged_categories"] == ["cyberbullying"]

    # Arabic hate_speech at 0.90 < 0.93 -> NOT flagged.
    monkeypatch.setattr(
        svc,
        "_registry",
        _make_stub_registry(v9b_scorer=lambda _: _zero_probs(hate_speech=0.90)),
    )
    res_ar_safe = client.post(PATH, json=_payload(ARABIC_TEXT, lang="ar"))
    assert res_ar_safe.status_code == 200
    assert res_ar_safe.json()["flagged"] is False
    assert res_ar_safe.json()["severity"] == "info"


def test_scorer_failure_returns_502_never_falls_back_to_rules(armed_env, monkeypatch):
    # Mutant M1: falling back to `model.analyze_text` on load/score failure breaks this test.
    def boom(_text: str):
        raise svc.AdapterUnavailable("simulated checkpoint outage")

    def forbid_rules(*args, **kwargs):
        raise AssertionError("rules fallback must never be called by own_model_service")

    monkeypatch.setattr(rules_model, "analyze_text", forbid_rules)
    monkeypatch.setattr(svc, "_registry", _make_stub_registry(v9_scorer=boom))

    res = TestClient(app).post(PATH, json=_payload())
    assert res.status_code == 502
    assert res.json() == {"detail": "model_unavailable"}


@pytest.mark.parametrize("bad_output", [
    {},
    {"cyberbullying": 0.9},  # missing 6 labels
    {**_zero_probs(), "extra_label": 0.1},
    {**_zero_probs(), "violence": float("nan")},
    {**_zero_probs(), "violence": 1.2},
    {**_zero_probs(), "violence": -0.01},
    {**_zero_probs(), "violence": True},
    "not-a-dict",
])
def test_malformed_scorer_outputs_return_502_never_safe(armed_env, monkeypatch, bad_output):
    # Mutant M2: defaulting malformed/NaN/missing scores to 0.0 / safe breaks this test.
    monkeypatch.setattr(svc, "_registry", _make_stub_registry(v9_scorer=lambda _: bad_output))

    res = TestClient(app).post(PATH, json=_payload())
    assert res.status_code == 502
    assert res.json() == {"detail": "model_unavailable"}


def test_validation_errors_and_logs_never_echo_text(armed_env, monkeypatch, caplog):
    # Mutant M5: echoing input text in 422 responses or INFO/WARNING logs breaks this test.
    child_probe_text = "unique-child-message-sentinel-98231"
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    monkeypatch.setattr(svc, "_registry", _make_stub_registry(v9_scorer=lambda _: _zero_probs()))
    client = TestClient(app)

    # Extra unknown field -> 422 without echoing text.
    res_bad = client.post(PATH, json={"text": child_probe_text, "trace_id": str(uuid4()), "extra": 1})
    assert res_bad.status_code == 422
    assert res_bad.json() == {"detail": "invalid_request"}
    assert child_probe_text not in res_bad.text

    # Unknown explicit lang -> 422 without echoing text.
    res_lang = client.post(PATH, json={"text": child_probe_text, "trace_id": str(uuid4()), "lang": "de"})
    assert res_lang.status_code == 422
    assert child_probe_text not in res_lang.text

    # Valid call -> logs must not contain the message text.
    with caplog.at_level(logging.INFO, logger=svc.__name__):
        res_ok = client.post(PATH, json={"text": child_probe_text, "trace_id": str(uuid4())})
    assert res_ok.status_code == 200
    assert child_probe_text not in caplog.text


def test_standalone_app_exposes_staging_qa_contract(armed_env, monkeypatch):
    monkeypatch.setattr(svc, "_registry", _make_stub_registry(v9_scorer=lambda _: _zero_probs()))
    client = TestClient(svc.own_model_app)

    health = client.get("/health")
    assert health.status_code == 200
    assert health.json()["ok"] is True
    assert health.json()["thresholds_sha256"] == svc.SERVING_CONFIG_SHA256

    res = client.post("/analyze/staging-qa", json=_payload())
    assert res.status_code == 200
    assert res.json()["model"] == "osra-own-v9"


def test_s3_fetch_requires_pinned_sha256(tmp_path):
    # Mutant M6: allowing an unpinned S3 download breaks this test.
    with pytest.raises(svc.AdapterUnavailable, match="pinned archive SHA-256 is required"):
        svc.ensure_model_dir(
            "v9",
            s3_bucket="example-bucket",
            s3_key="output/v9/model.tar.gz",
            archive_sha256=None,
            cache_dir=str(tmp_path),
        )


def test_s3_fetch_downloads_verifies_sha_and_extracts(tmp_path):
    archive_bytes = io.BytesIO()
    with tarfile.open(fileobj=archive_bytes, mode="w:gz") as tar:
        for fname in svc.MANIFEST_FILES:
            data = json.dumps({"id2label": {str(i): lbl for i, lbl in enumerate(svc.LABELS)}}).encode("utf-8") if fname == "config.json" else b"stub"
            info = tarfile.TarInfo(name=fname)
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
    payload_bytes = archive_bytes.getvalue()
    expected_sha = hashlib.sha256(payload_bytes).hexdigest()

    class StubS3:
        def __init__(self):
            self.calls = 0

        def download_file(self, bucket, key, filename):
            self.calls += 1
            assert bucket == "test-bucket"
            assert key == "output/v9/model.tar.gz"
            Path(filename).write_bytes(payload_bytes)

    s3 = StubS3()
    model_dir = svc.ensure_model_dir(
        "v9",
        s3_bucket="test-bucket",
        s3_key="output/v9/model.tar.gz",
        archive_sha256=expected_sha,
        cache_dir=str(tmp_path),
        s3_client=s3,
    )
    assert s3.calls == 1
    assert all((model_dir / fname).is_file() for fname in svc.MANIFEST_FILES)

    # Second call hits local verified cache without re-downloading.
    cached_dir = svc.ensure_model_dir(
        "v9",
        s3_bucket="test-bucket",
        s3_key="output/v9/model.tar.gz",
        archive_sha256=expected_sha,
        cache_dir=str(tmp_path),
        s3_client=s3,
    )
    assert cached_dir == model_dir
    assert s3.calls == 1

    # Mismatched archive SHA must fail loudly.
    with pytest.raises(svc.AdapterUnavailable, match="digest mismatch"):
        svc.ensure_model_dir(
            "v9",
            s3_bucket="test-bucket",
            s3_key="output/v9/model.tar.gz",
            archive_sha256="0" * 64,
            cache_dir=str(tmp_path),
            s3_client=s3,
        )


def test_safe_extract_rejects_path_traversal_and_symlinks(tmp_path):
    # Mutant M6: raw tar.extractall without member validation breaks this test.
    evil_tar = tmp_path / "evil.tar.gz"
    with tarfile.open(evil_tar, "w:gz") as tar:
        info = tarfile.TarInfo(name="../escape.txt")
        info.size = 4
        tar.addfile(info, io.BytesIO(b"evil"))
    with pytest.raises(svc.AdapterUnavailable, match="unsafe path traversal"):
        svc._safe_extract_tar_gz(evil_tar, tmp_path / "out")

    link_tar = tmp_path / "link.tar.gz"
    with tarfile.open(link_tar, "w:gz") as tar:
        info = tarfile.TarInfo(name="config.json")
        info.type = tarfile.SYMTYPE
        info.linkname = "/etc/passwd"
        tar.addfile(info)
    with pytest.raises(svc.AdapterUnavailable, match="unsupported link"):
        svc._safe_extract_tar_gz(link_tar, tmp_path / "out2")


def _has_local_v9b_and_torch() -> bool:
    if not V9B_LOCAL_DIR.is_dir():
        return False
    try:
        import torch  # noqa: F401
        import transformers  # noqa: F401
    except ImportError:
        return False
    return True


@pytest.mark.skipif(not _has_local_v9b_and_torch(), reason="local v9b checkpoint or torch/transformers absent")
def test_live_v9b_checkpoint_cpu_smoke():
    manifest = svc.manifest_of(V9B_LOCAL_DIR)
    loaded = svc.load_hf_cpu_model("v9b", V9B_LOCAL_DIR, expected_manifest=manifest)
    assert loaded.model_sha256 == V9B_WEIGHTS_SHA256
    reg = svc.OwnModelRegistry(config=svc.load_serving_config(), models={"v9b": loaded})
    lang, model_obj, probs, flagged, cfg_sha = reg.score(ARABIC_TEXT, lang="ar")
    assert lang == "ar"
    assert model_obj.model_name == "osra-own-v9b"
    assert cfg_sha == svc.SERVING_CONFIG_SHA256
    assert set(probs) == set(svc.LABELS)
    assert all(0.0 <= v <= 1.0 and math.isfinite(v) for v in probs.values())
    assert flagged == ()


def test_v11_swap_prep_config_matches_pinned_sha_routing_and_1137_alarm_levels():
    # Mutant M8: mutating default serving-v9-v9b.json, drifting #1137 alarm levels, or dropping
    # French hybrid second-look metadata breaks this test.
    default_cfg = svc.load_serving_config()
    assert default_cfg.sha256 == svc.SERVING_CONFIG_SHA256
    assert default_cfg.hybrid_second_look_langs == frozenset()
    assert default_cfg.active_tags == ("v9", "v9b")

    cfg = svc.load_serving_config(svc.SWAP_PREP_V11_CONFIG_PATH, expected_sha256=svc.SWAP_PREP_V11_CONFIG_SHA256)
    assert cfg.sha256 == svc.SWAP_PREP_V11_CONFIG_SHA256
    assert cfg.model_by_lang == {
        "en": "v11",
        "ar": "v9b",
        "fr": "v9b",
        "id": "v11",
        "ms": "v11",
        "tr": "v9",
        "ur": "v9",
    }
    assert cfg.active_tags == ("v11", "v9", "v9b")
    assert cfg.hybrid_second_look_langs == frozenset({"fr"})
    # Live #1137 per-language alarm cut-offs (not the 23 Nov over-high 0.98/0.995 cut-offs).
    assert cfg.thresholds["en"]["cyberbullying"] == 0.7
    assert cfg.thresholds["en"]["grooming"] == 0.7
    assert cfg.thresholds["en"]["hate_speech"] == 0.65
    assert cfg.thresholds["ar"]["hate_speech"] == 0.93
    assert cfg.thresholds["ar"]["violence"] == 0.87
    assert cfg.thresholds["id"]["cyberbullying"] == 0.5
    assert cfg.thresholds["id"]["hate_speech"] == 0.5
    assert cfg.thresholds["ms"]["hate_speech"] == 0.6
    assert cfg.thresholds["tr"]["grooming"] == 0.6
    assert cfg.thresholds["tr"]["violence"] == 0.65
    assert cfg.thresholds["ur"]["hate_speech"] == 0.9
    assert all(val == 0.5 for val in cfg.thresholds["fr"].values())


def test_v11_swap_prep_routes_each_language_and_supports_en_v11_toggle(armed_env, monkeypatch, tmp_path):
    # Mutant M9: ignoring OSRA_OWN_MODEL_SERVING_CONFIG or misrouting any language breaks this test.
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    monkeypatch.setenv("OSRA_OWN_MODEL_SERVING_CONFIG", "serving-v11-swap-prep.json")
    monkeypatch.setenv("OSRA_OWN_MODEL_SERVING_CONFIG_SHA256", svc.SWAP_PREP_V11_CONFIG_SHA256)

    calls: list[tuple[str, str]] = []
    stub_models = {
        tag: svc.LoadedModel(
            tag=tag,
            model_name=f"osra-own-{tag}",
            model_sha256=(chr(ord("a") + idx)) * 64,
            scorer=(lambda t, _tag=tag: (calls.append((_tag, t)) or _zero_probs())),
        )
        for idx, tag in enumerate(("v9", "v9b", "v11", "v11b"))
    }
    reg = svc.OwnModelRegistry(models=stub_models)
    monkeypatch.setattr(svc, "_registry", reg)
    client = TestClient(app)

    health = client.get("/health/own-model")
    assert health.status_code == 200
    assert health.json()["thresholds_sha256"] == svc.SWAP_PREP_V11_CONFIG_SHA256
    assert health.json()["hybrid_second_look_langs"] == ["fr"]

    expected_routes = [
        ("en", "osra-own-v11", "v11"),
        ("id", "osra-own-v11", "v11"),
        ("ms", "osra-own-v11", "v11"),
        ("ar", "osra-own-v9b", "v9b"),
        ("fr", "osra-own-v9b", "v9b"),
        ("tr", "osra-own-v9", "v9"),
        ("ur", "osra-own-v9", "v9"),
    ]
    for lang, expected_model, expected_tag in expected_routes:
        calls.clear()
        res = client.post(PATH, json=_payload("synthetic check", lang=lang))
        assert res.status_code == 200
        body = res.json()
        assert body["lang"] == lang
        assert body["model"] == expected_model
        assert body["thresholds_sha256"] == svc.SWAP_PREP_V11_CONFIG_SHA256
        assert calls == [(expected_tag, "synthetic check")]

    # Verify #1137 en cyberbullying cut-off (0.70) on v11: 0.69 safe, 0.71 warning.
    stub_models["v11"] = svc.LoadedModel(
        tag="v11", model_name="osra-own-v11", model_sha256="c" * 64,
        scorer=lambda _: _zero_probs(cyberbullying=0.69),
    )
    monkeypatch.setattr(svc, "_registry", svc.OwnModelRegistry(models=stub_models))
    assert client.post(PATH, json=_payload("borderline", lang="en")).json()["flagged"] is False
    stub_models["v11"] = svc.LoadedModel(
        tag="v11", model_name="osra-own-v11", model_sha256="c" * 64,
        scorer=lambda _: _zero_probs(cyberbullying=0.71),
    )
    monkeypatch.setattr(svc, "_registry", svc.OwnModelRegistry(models=stub_models))
    en_flag = client.post(PATH, json=_payload("bullying", lang="en")).json()
    assert en_flag["flagged"] is True and en_flag["flagged_categories"] == ["cyberbullying"]

    # Verify 1-line switch of `en` to `v11b` also loads cleanly when explicitly pinned.
    raw_cfg = json.loads(svc.SWAP_PREP_V11_CONFIG_PATH.read_text(encoding="utf-8"))
    raw_cfg["model_by_lang"]["en"] = "v11b"
    en_v11b_path = tmp_path / "serving-v11-en-v11b.json"
    en_v11b_bytes = (json.dumps(raw_cfg, indent=1) + "\n").encode("utf-8")
    en_v11b_path.write_bytes(en_v11b_bytes)
    en_v11b_sha = hashlib.sha256(en_v11b_bytes).hexdigest()
    monkeypatch.setenv("OSRA_OWN_MODEL_SERVING_CONFIG", str(en_v11b_path))
    monkeypatch.setenv("OSRA_OWN_MODEL_SERVING_CONFIG_SHA256", en_v11b_sha)
    monkeypatch.setattr(svc, "_registry", svc.OwnModelRegistry(models=stub_models))
    res_en_v11b = client.post(PATH, json=_payload("english check", lang="en"))
    assert res_en_v11b.status_code == 200
    assert res_en_v11b.json()["model"] == "osra-own-v11b"


def test_serving_config_rejects_unpinned_custom_config_and_invalid_tags_or_hybrid(monkeypatch, tmp_path):
    # Mutant M10: accepting unpinned custom config, unknown tags (v10/v12), or invalid hybrid langs breaks this.
    base = json.loads(svc.SWAP_PREP_V11_CONFIG_PATH.read_text(encoding="utf-8"))

    # Empty SHA override with custom config must fail closed.
    monkeypatch.setenv("OSRA_OWN_MODEL_SERVING_CONFIG", str(svc.SWAP_PREP_V11_CONFIG_PATH))
    monkeypatch.setenv("OSRA_OWN_MODEL_SERVING_CONFIG_SHA256", "")
    with pytest.raises(svc.AdapterUnavailable, match="OSRA_OWN_MODEL_SERVING_CONFIG_SHA256 is required"):
        svc.OwnModelRegistry().get_config()

    # Unknown model tag must fail closed.
    bad_tag = {**base, "model_by_lang": {**base["model_by_lang"], "en": "v10"}}
    bad_tag_path = tmp_path / "bad-tag.json"
    bad_tag_bytes = json.dumps(bad_tag).encode("utf-8")
    bad_tag_path.write_bytes(bad_tag_bytes)
    with pytest.raises(svc.AdapterUnavailable, match="unsupported model tag"):
        svc.load_serving_config(bad_tag_path, expected_sha256=hashlib.sha256(bad_tag_bytes).hexdigest())

    # Invalid / duplicate / unknown hybrid_second_look_langs must fail closed.
    for bad_hybrid in (["de"], ["fr", "fr"], "fr", [123]):
        bad_cfg = {**base, "hybrid_second_look_langs": bad_hybrid}
        p = tmp_path / "bad-hybrid.json"
        b = json.dumps(bad_cfg).encode("utf-8")
        p.write_bytes(b)
        with pytest.raises(svc.AdapterUnavailable, match="hybrid_second_look_langs"):
            svc.load_serving_config(p, expected_sha256=hashlib.sha256(b).hexdigest())


SHORT_ENGLISH_ABUSE = ("fuck off", "stfu bitch", "go die", "kys", "bitch")
ARABIZI_ABUSE = ("ya kalb ya 7aqeer", "enta 7mar w ghabi", "wallah la adrobak", "ra7 athb7ak", "ibn el kalb", "ana ra7 athb7ak")
STILL_UNDETERMINED = (
    "ok haha 123", "saya yang ini", "math homework", "la la land", "gr8 b4", "lol",
    # Neon #1484 7378602234: shared French/Indonesian/Malay particles and gaming/chemistry tokens.
    "il va la", "il aime la glace", "la fille a ma carte", "ma mere est la", "ya la nanti", "saya ya ma",
    "ps5 s23", "fifa23 ps5", "h2o co2", "2nd 3rd", "b2b b2c", "bawa ps5 dan s23", "level5 player2",
    # Codex osra-security#72: Spanish name + particle, German/Dutch article "die".
    "Ana la llama", "Ana la vio", "die Katze", "die kat",
    "dick und doof", "der dicke hund", "en retard", "retard avion", "filmen är slut", "slutstation",
    "fat med frukt", "slutt", "du bist ein idiot", "ur huset",
)


def test_1437_short_abuse_and_arabizi_get_a_calibrated_route():
    # #1437: these carried no function words, so detect_language returned None and the own-model
    # route answered "uncertain" with no alert. They must now reach a calibrated language.
    for text in SHORT_ENGLISH_ABUSE:
        assert svc.detect_language(text) == "en", text
    for text in ARABIZI_ABUSE:
        assert svc.detect_language(text) == "ar", text
    # osra-security#72 still holds: text with no language signal stays undetermined.
    for text in STILL_UNDETERMINED:
        assert svc.detect_language(text) is None, text


def test_1437_short_abuse_is_scored_and_alerts_through_request(armed_env, monkeypatch):
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    calls: list[tuple[str, str]] = []

    def score_v9(text: str):
        calls.append(("v9", text))
        return _zero_probs(cyberbullying=0.99)

    def score_v9b(text: str):
        calls.append(("v9b", text))
        return _zero_probs(cyberbullying=0.99)

    monkeypatch.setattr(svc, "_registry", _make_stub_registry(v9_scorer=score_v9, v9b_scorer=score_v9b))
    client = TestClient(svc.own_model_app)

    body = client.post(PATH, json=_payload("stfu bitch")).json()
    assert body["status"] == "scored"
    assert body["lang"] == "en"
    assert body["flagged"] is True
    assert body["flagged_categories"] == ["cyberbullying"]

    body = client.post(PATH, json=_payload("ya kalb ya 7aqeer")).json()
    assert body["status"] == "scored"
    assert body["lang"] == "ar"
    assert body["model"] == "osra-own-v9b"
    assert body["flagged"] is True
    assert calls == [("v9", "stfu bitch"), ("v9b", "ya kalb ya 7aqeer")]


# --- #1637: a serving config may mix seven-class checkpoints with eight-class ones (gambling last) ---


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
    import asyncio
    from time import monotonic

    import staging_own_model as own

    registry = _mixed_registry(tmp_path, v11_scores=_zero_probs(gambling=score))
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
    turkish = run(TURKISH_TEXT)
    assert turkish["model"] == "v9" and set(turkish["categories"]) == set(svc.LABELS)
