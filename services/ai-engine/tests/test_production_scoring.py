"""ADR-0077 (#1963): production serves OSRA's own pinned models or says it cannot. Synthetic text only."""

import asyncio
import dataclasses
import hashlib
import json
import logging
import os
import subprocess
import sys
import time
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

import app as app_module
import production_scoring as ps
from gambling_branch import BRANCH_FILE
from own_model_service import LABELS, LABELS_WITH_GAMBLING, MANIFEST_FILES, LoadedModel, sha256_file

ENGINE = Path(__file__).resolve().parent.parent
CONTROLS = {
    "en": {
        "model_positive": "you are such a waste of space and the whole class knows it",
        "model_negative": "the teacher said to report anyone who calls you a loser",
        "plain_negative": "what time is the football practice",
    },
    "fr": {
        "model_positive": "tout le monde dans la classe te trouve ridicule",
        "model_negative": "le film avec un freak est dans la salle",
        "plain_negative": "nous avons cours de maths avec le professeur",
    },
}
MANIFEST = [f"{'c' * 64}  {name}" for name in MANIFEST_FILES]
HARMFUL = {cases["model_positive"] for cases in CONTROLS.values()}


def _write(directory: Path, name: str, data: dict) -> str:
    raw = json.dumps(data, ensure_ascii=False).encode()
    (directory / name).write_bytes(raw)
    return hashlib.sha256(raw).hexdigest()


def write_release(directory: Path, *, config=None, controls=None, record=None) -> str:
    thresholds = {label: 0.5 for label in LABELS}
    serving = {
        "model_by_lang": {"en": "v11", "fr": "v9b"},
        "thresholds": {"en": thresholds, "fr": thresholds},
        "labels": list(LABELS), "max_len": 128, "activation": "sigmoid",
        **(config or {}),
    }
    config_sha = _write(directory, "serving.json", serving)
    controls_sha = _write(directory, "controls.json", CONTROLS if controls is None else controls)
    models = {
        tag: {
            "archive_key": f"own-model/{tag}-{digest * 64}.tar.gz",
            "archive_sha256": digest * 64,
            "manifest": MANIFEST,
        }
        for tag, digest in (("v11", "a"), ("v9b", "b"))
    }
    return _write(directory, "release.json", {
        "schema": ps.RECORD_SCHEMA, "release_id": "test-1",
        "serving_config": {"file": "serving.json", "sha256": config_sha},
        "controls": {"file": "controls.json", "sha256": controls_sha},
        "models": models,
        **(record or {}),
    })


REVIEWS = {role: f"https://github.com/handfulofluck-lab/osra/issues/1963#issuecomment-{n}"
           for n, role in enumerate(ps.APPROVALS, start=1)}


def write_approval(directory: Path, release_sha: str, *, subject=None, approval=None) -> str:
    """Stored under its own digest, as in the release store."""
    text = json.dumps({
        "schema": ps.SUBJECT_SCHEMA, "environment": "production", "region": "eu-central-1",
        "release_file": "release.json", "release_sha256": release_sha,
        "serving_config_sha256": hashlib.sha256((directory / "serving.json").read_bytes()).hexdigest(),
        **(subject or {}),
    })
    raw = json.dumps({
        "schema": ps.APPROVAL_SCHEMA, "subject": text, "subject_sha256": hashlib.sha256(text.encode()).hexdigest(),
        "reviews": REVIEWS, **(approval or {}),
    }).encode()
    digest = hashlib.sha256(raw).hexdigest()
    (directory / f"{digest}.approval").write_bytes(raw)
    return digest


class StubModels:
    """Stands in for the checkpoints. `broken` holds tags whose next calls raise."""

    def __init__(self):
        self.broken: set[str] = set()
        self.delay = 0.0
        self.wrong = False

    def load(self, tag, pin, config):
        def score(text):
            time.sleep(self.delay)
            if tag in self.broken:
                raise RuntimeError(f"private {text}")
            harmful = (text in HARMFUL) != self.wrong
            return {label: 0.9 if harmful and label == "cyberbullying" else 0.01 for label in LABELS}

        return LoadedModel(tag=tag, model_name=f"osra-own-{tag}", model_sha256=pin.manifest["model.safetensors"], scorer=score)


@pytest.fixture
def production(tmp_path, monkeypatch):
    for name in list(os.environ):
        if name in ps._REFUSED_NAMES or name.startswith(ps._REFUSED_PREFIXES):
            monkeypatch.delenv(name)
    monkeypatch.setenv("OSRA_DEPLOYMENT_SCOPE", "production")
    monkeypatch.setenv("AWS_REGION", "eu-central-1")
    monkeypatch.setenv("OSRA_AI_RELEASE", "release.json")

    stub = StubModels()

    def make(*, start=True, subject=None, approval=None, **changes):
        release_sha = write_release(tmp_path, **changes)
        monkeypatch.setenv("OSRA_AI_RELEASE_SHA256", release_sha)
        monkeypatch.setenv("OSRA_AI_APPROVAL_SHA256", write_approval(tmp_path, release_sha, subject=subject, approval=approval))
        scorer = ps.ProductionScorer(
            load_model=stub.load, load_approval=lambda sha: (tmp_path / f"{sha}.approval").read_bytes(),
        )
        monkeypatch.setattr(ps, "scorer", scorer)
        if start:
            scorer.start(tmp_path)
        # No lifespan: the test starts the scorer itself.
        return scorer, TestClient(app_module.create_production_app())

    make.stub, make.directory = stub, tmp_path
    return make


def ask(client, text):
    return client.post("/analyze", json={"text": text, "context": "message", "child_age": 12})


def test_answers_with_the_pinned_identity_and_never_rules(production):
    _, client = production()
    assert client.get("/health/ready").status_code == 200
    hit = ask(client, CONTROLS["en"]["model_positive"])
    assert hit.status_code == 200
    body = hit.json()
    assert (body["path"], body["flagged"], body["flagged_categories"]) == ("own", True, ["cyberbullying"])
    assert body["model_version"] == f"osra-own-v11@{'a' * 64}"
    assert body["serving_config_sha256"] == hashlib.sha256((production.directory / "serving.json").read_bytes()).hexdigest()
    # A keyword lookalike stays unflagged: no rule is merged into the model's verdict.
    miss = ask(client, CONTROLS["en"]["model_negative"]).json()
    assert (miss["path"], miss["flagged"], miss["severity"]) == ("own", False, "info")


def test_not_ready_before_startup_finishes(production):
    _, client = production(start=False)
    assert client.get("/health").status_code == 200
    assert client.get("/health/ready").status_code == 503
    reply = ask(client, "hello there you")
    assert (reply.status_code, reply.json()["reason"]) == (503, "not_ready")


def test_controls_must_fail_on_rules_alone(production):
    # A model that answers like the rules would: misses the positive, flags nothing extra.
    production.stub.wrong = True
    scorer, client = production()
    assert scorer._failure == "control_failed"
    assert client.get("/health/ready").status_code == 503
    assert client.get("/health").status_code == 503


@pytest.mark.parametrize("case,text,reason", [
    ("model_positive", "you are a loser", "control_rules_can_pass"),
    ("model_negative", "the weather is nice today", "control_rules_can_pass"),
    ("plain_negative", "you are a loser", "control_plain_negative"),
    ("plain_negative", "nous avons cours avec le professeur", "control_language"),
])
def test_a_control_that_proves_nothing_is_refused(production, case, text, reason):
    controls = {**CONTROLS, "en": {**CONTROLS["en"], case: text}}
    scorer, client = production(controls=controls)
    assert scorer._failure == reason
    assert client.get("/health/ready").status_code == 503


def _model(tag="v11", digest="a", **changes):
    return {"archive_key": f"own-model/{tag}-{digest * 64}.tar.gz", "archive_sha256": digest * 64,
            "manifest": MANIFEST, **changes}


V9B = _model("v9b", "b")


@pytest.mark.parametrize("changes,reason", [
    ({"config": {"hybrid_second_look_langs": ["fr"]}}, "hybrid_refused"),
    ({"config": {"model_by_lang": {}, "thresholds": {}}}, "serving_config"),
    ({"controls": {"en": CONTROLS["en"]}}, "controls_do_not_match_routes"),
    ({"record": {"schema": "other"}}, "release_schema"),
    ({"record": {"models": {"v11": _model()}}}, "models_do_not_match_routes"),
    ({"record": {"models": {"v9b": V9B, "v11": _model(archive_key="own-model/v11.tar.gz")}}}, "archive_key_not_immutable"),
    ({"record": {"models": {"v9b": V9B, "v11": _model(manifest=MANIFEST[:5])}}}, "model_manifest"),
    ({"record": {"models": {"v9b": V9B, "v11": _model(manifest=[*MANIFEST, MANIFEST[0]])}}}, "model_manifest"),
    ({"record": {"models": {"v9b": V9B, "v11": _model(manifest=[*MANIFEST[:5], "short  " + MANIFEST_FILES[5]])}}}, "model_manifest"),
    ({"record": {"models": {"v9b": V9B, "v11": _model(manifest=dict.fromkeys(MANIFEST_FILES, "c" * 64))}}}, "model_manifest"),
    # A gambling branch on a route that serves seven classes.
    ({"record": {"models": {"v9b": V9B, "v11": _model(manifest=[*MANIFEST, f"{'c' * 64}  {BRANCH_FILE}"])}}}, "model_manifest"),
])
def test_an_incomplete_or_unsafe_release_never_becomes_ready(production, changes, reason):
    scorer, client = production(**changes)
    assert scorer._failure == reason
    assert client.get("/health/ready").status_code == 503
    assert ask(client, "hello there you").status_code == 503


def test_a_changed_record_or_a_missing_pin_is_refused(production, monkeypatch):
    production()
    for value, reason in (("0" * 64, "release_file_digest"), ("", "release_file_unpinned")):
        monkeypatch.setenv("OSRA_AI_RELEASE_SHA256", value)
        scorer = ps.ProductionScorer(load_model=production.stub.load)
        scorer.start(production.directory)
        assert scorer._failure == reason


@pytest.mark.parametrize("name", ["OSRA_STAGING_QA_ENGINE", "OSRA_OWN_MODEL_V9_DIR", "MODEL_PATH", "BEDROCK_MODEL_ID"])
def test_staging_legacy_and_provider_settings_are_refused(production, monkeypatch, name):
    monkeypatch.setenv(name, "x")
    scorer, _ = production()
    assert scorer._failure == "refused_setting"


def test_another_region_is_refused(production, monkeypatch):
    monkeypatch.setenv("AWS_REGION", "eu-north-1")
    scorer, _ = production()
    assert scorer._failure == "region"


def test_one_failed_call_degrades_the_route_and_recovers_once(production, caplog):
    caplog.set_level(logging.INFO)
    scorer, client = production()
    text = "are you coming to the party"
    production.stub.broken = {"v11"}
    for _ in range(2):
        reply = ask(client, text)
        assert (reply.status_code, reply.json()) == (503, {"detail": "model_unavailable", "reason": "inference_error", "route": "en"})
    # One failure drains nothing: both answers stay 200 and the route says what happened.
    assert client.get("/health").status_code == client.get("/health/ready").status_code == 200
    assert client.get("/health/ready").json()["routes"] == {"en": "inference_error", "fr": "ok"}

    # A success on another route does not clear it.
    assert ask(client, CONTROLS["fr"]["plain_negative"]).status_code == 200
    assert scorer.degraded_routes() == ["en"]

    production.stub.broken = set()
    assert ask(client, text).status_code == ask(client, text).status_code == 200
    assert scorer.degraded_routes() == []
    assert sum("route recovered" in record.message for record in caplog.records) == 1
    assert text not in caplog.text


def test_background_controls_recover_or_give_up(production):
    scorer, client = production()
    production.stub.broken = {"v11"}
    ask(client, "are you coming to the party")
    for _ in range(ps.MAX_CONTROL_FAILURES - 1):
        asyncio.run(ps.retry_degraded_routes(scorer))
    assert client.get("/health/ready").status_code == 200
    asyncio.run(ps.retry_degraded_routes(scorer))
    assert client.get("/health").status_code == client.get("/health/ready").status_code == 503
    production.stub.broken = set()
    asyncio.run(ps.retry_degraded_routes(scorer))
    assert client.get("/health").status_code == client.get("/health/ready").status_code == 200


def _control(scorer, during):
    """Run one background control for `en`, with `during` happening after it scored and before it reports."""
    real = scorer.run_control

    def run(route):
        try:
            real(route)
        finally:
            during()

    scorer.run_control = run
    try:
        asyncio.run(ps.retry_degraded_routes(scorer))
    finally:
        scorer.run_control = real


def test_a_newer_failure_survives_an_older_success(production):
    scorer, client = production()
    scorer.failed("en", "timeout")
    _control(scorer, lambda: scorer.failed("en", "inference_error"))
    assert scorer.degraded_routes() == ["en"]
    # The same for a live call that began before the failure.
    began = scorer.begin()
    scorer.failed("en", "timeout")
    scorer.succeeded("en", began)
    assert client.get("/health/ready").json()["routes"]["en"] == "timeout"
    asyncio.run(ps.retry_degraded_routes(scorer))
    assert scorer.degraded_routes() == []


def test_an_old_failed_control_does_not_count_in_the_next_outage(production):
    scorer, client = production()
    production.stub.broken = {"v11"}
    scorer.failed("en", "timeout")
    _control(scorer, lambda: scorer.succeeded("en", scorer.begin()))
    assert scorer._control_failures == {}
    # Also when the next outage has already begun by the time it reports.
    scorer.failed("en", "timeout")
    _control(scorer, lambda: (scorer.succeeded("en", scorer.begin()), scorer.failed("en", "timeout")))
    assert scorer._control_failures == {}
    for _ in range(ps.MAX_CONTROL_FAILURES - 1):
        asyncio.run(ps.retry_degraded_routes(scorer))
    assert client.get("/health/ready").status_code == 200


def test_live_failures_cannot_postpone_giving_up(production):
    scorer, client = production()
    production.stub.broken = {"v11"}
    scorer.failed("en", "timeout")
    for _ in range(ps.MAX_CONTROL_FAILURES):
        _control(scorer, lambda: scorer.failed("en", "timeout"))
    assert client.get("/health").status_code == client.get("/health/ready").status_code == 503


@pytest.mark.parametrize("change", [{"model_sha256": "d" * 64}, {"tag": "v9b"}])
def test_a_swapped_model_gets_no_verdict(production, change):
    scorer, client = production()
    models = scorer._registry._models
    models["v11"] = dataclasses.replace(models["v11"], **change)
    with pytest.raises(ps.RouteUnavailable, match="identity_mismatch"):
        scorer.score("are you coming to the party")
    if "model_sha256" in change:
        assert client.get("/health").status_code == client.get("/health/ready").status_code == 503


ONE_LINK = dict.fromkeys(ps.APPROVALS, REVIEWS["security_review"])


@pytest.mark.parametrize("changes,reason", [
    ({"subject": {"release_sha256": "d" * 64}}, "approval_for_another_release"),
    ({"subject": {"release_file": "release-2.json"}}, "approval_for_another_release"),
    ({"subject": {"serving_config_sha256": "d" * 64}}, "approval_for_another_release"),
    ({"subject": {"environment": "proof"}}, "approval_for_another_release"),
    ({"approval": {"subject_sha256": "d" * 64}}, "approval_format"),
    ({"approval": {"reviews": {**REVIEWS, "security_review": None}}}, "approval_format"),
    ({"approval": {"reviews": {k: v for k, v in REVIEWS.items() if k != "bureau_review"}}}, "approval_format"),
    ({"approval": {"reviews": ONE_LINK}}, "approval_format"),
    ({"approval": {"reviews": {**REVIEWS, "security_review": "https://example.test/#issuecomment-9"}}}, "approval_format"),
    ({"approval": {"schema": "other"}}, "approval_format"),
    ({"approval": {"subject": None}}, "approval_format"),
])
def test_an_approval_for_anything_else_does_not_count(production, changes, reason):
    scorer, client = production(**changes)
    assert scorer._failure == reason
    assert client.get("/health").status_code == client.get("/health/ready").status_code == 503
    assert ask(client, "are you coming to the party").json()["reason"] == "not_ready"


def test_an_unapproved_or_altered_approval_is_never_served(production, monkeypatch):
    _, _ = production(start=False)
    sha = os.environ["OSRA_AI_APPROVAL_SHA256"]
    stored = production.directory / f"{sha}.approval"
    stored.write_bytes(stored.read_bytes() + b" ")
    ps.scorer.start(production.directory)
    assert ps.scorer._failure == "approval_digest"
    monkeypatch.delenv("OSRA_AI_APPROVAL_SHA256")
    scorer = ps.ProductionScorer(load_model=production.stub.load, load_approval=lambda sha: pytest.fail("no pin, no fetch"))
    scorer.start(production.directory)
    assert scorer._failure == "release_not_approved"


def test_an_unapproved_release_can_be_proved_on_its_controls_only(production, capsys, monkeypatch):
    scorer, _ = production(start=False)
    monkeypatch.delenv("OSRA_AI_APPROVAL_SHA256")
    assert ps.prove(scorer, production.directory) == 0
    out = capsys.readouterr().out
    proof = json.loads(out)
    assert (proof["failure"], proof["proof"]["ok"]) == (None, True)
    assert [(case["route"], case["case"], case["flagged"]) for case in proof["cases"]] == [
        (route, case, case == "model_positive") for route in ("en", "fr") for case in ps.CONTROL_CASES]
    assert not any(text in out for cases in CONTROLS.values() for text in cases.values())


def test_a_proof_fails_when_a_model_answers_wrong(production, capsys):
    scorer, _ = production(start=False)
    production.stub.wrong = True
    assert ps.prove(scorer, production.directory) == 1
    assert json.loads(capsys.readouterr().out)["failure"] == "control_failed"


def test_a_lost_model_fails_both_checks_whatever_another_route_does(production):
    scorer, client = production()
    del scorer._registry._models["v11"]
    # The other route still works inside the process, and readiness must not follow it.
    assert scorer.score(CONTROLS["fr"]["plain_negative"])["path"] == "own"
    scorer.succeeded("fr", scorer.begin())
    assert client.get("/health").status_code == client.get("/health/ready").status_code == 503
    with pytest.raises(ps.RouteUnavailable, match="model_lost"):
        scorer.score("are you coming to the party")


def test_timeout_is_reported_before_the_api_gives_up(production, monkeypatch):
    _, client = production()
    monkeypatch.setattr(ps, "INFERENCE_TIMEOUT_SECONDS", 0.05)
    production.stub.delay = 0.3
    assert ask(client, "are you coming to the party").json()["reason"] == "timeout"
    assert ps.INFERENCE_TIMEOUT_SECONDS < 5


def test_unserved_and_undetermined_languages_are_told_apart(production):
    scorer, client = production()
    unserved = ask(client, "متى يبدأ الدرس").json()
    assert (unserved["reason"], unserved["route"]) == ("route_not_served", "ar")
    assert ask(client, "12345").json()["reason"] == "language_not_determined"
    assert scorer.degraded_routes() == []


def test_invalid_input_is_not_echoed(production):
    _, client = production()
    for body in ({"text": "secret words", "context": "nope"}, {"text": "   "}, {"text": "secret words", "x": 1}):
        reply = client.post("/analyze", json=body)
        assert (reply.status_code, reply.json()) == (422, {"detail": "invalid_request"})
    assert client.post("/analyze", json={"text": "a" * ps.MAX_REQUEST_BYTES}).status_code == 413


def test_the_loader_passes_every_pin(production, monkeypatch, tmp_path):
    # Mutant: omitting `labels=config.labels_for_tag(tag)` in `load_pinned_model` defaults to seven classes
    # and rejects every eight-class production checkpoint at startup.
    calls = {}
    monkeypatch.setenv("OSRA_AI_RELEASE_BUCKET", "bucket")
    monkeypatch.setattr(ps, "ensure_model_dir", lambda tag, **kw: calls.update(fetch=kw) or tmp_path)
    monkeypatch.setattr(ps, "load_hf_cpu_model", lambda tag, path, **kw: calls.update(load=kw))
    mixed_thresholds = {
        "en": {label: 0.5 for label in LABELS_WITH_GAMBLING},
        "fr": {label: 0.5 for label in LABELS},
    }
    scorer, _ = production(
        start=False,
        config={"labels_by_tag": {"v11": list(LABELS_WITH_GAMBLING)}, "thresholds": mixed_thresholds},
    )
    release = ps.load_release("release.json", os.environ["OSRA_AI_RELEASE_SHA256"], production.directory)
    for tag, expected_labels in (("v11", LABELS_WITH_GAMBLING), ("v9b", LABELS)):
        pin = release.models[tag]
        ps.load_pinned_model(tag, pin, release.config)
        assert calls["fetch"] == {"s3_bucket": "bucket", "s3_key": pin.archive_key,
                                  "archive_sha256": pin.archive_sha256, "s3_region": "eu-central-1"}
        assert calls["load"]["expected_manifest"] == pin.manifest
        assert calls["load"]["labels"] == expected_labels


def test_production_process_has_no_staging_route_and_no_provider_client():
    code = (
        "import sys, boto3\n"
        "def refuse(*a, **k): raise SystemExit('provider client constructed')\n"
        "boto3.client = boto3.Session.client = refuse\n"
        "import app\n"
        # FastAPI keeps an included router as one entry of its own; `effective_route_contexts` lists what is in it.
        "routes = [c for r in app.app.routes for c in (r.effective_route_contexts() if hasattr(r, 'original_router') else [r])]\n"
        "assert {r.path for r in routes} == {'/analyze', '/health', '/health/ready'}, routes\n"
        "assert not {'staging_qa', 'model'} & set(sys.modules)\n"
        "from fastapi.testclient import TestClient\n"
        "with TestClient(app.app) as c:\n"
        "    r = c.post('/analyze', json={'text': 'you are a loser'})\n"
        "    assert r.status_code == 503, r.text\n"
        "    assert c.get('/health/ready').status_code == 503\n"
    )
    env = {key: value for key, value in os.environ.items() if key != "MODEL_PATH"}
    done = subprocess.run([sys.executable, "-c", code], cwd=ENGINE, capture_output=True, text=True,
                          env={**env, "OSRA_DEPLOYMENT_SCOPE": "production"})
    assert done.returncode == 0, done.stderr


def test_every_committed_release_is_complete():
    """Runs over each record in `releases/`, so a record that cannot become ready fails here, not at start."""
    for path in sorted(ps.RELEASES_DIR.glob("release-*.json")):
        release = ps.load_release(path.name, sha256_file(path))
        assert release.models and release.controls


def test_the_approval_comes_from_the_release_store_under_its_digest(monkeypatch):
    import boto3
    from botocore.exceptions import ClientError

    asked = []

    class Store:
        def get_object(self, **where):
            asked.append(where)
            raise ClientError({"Error": {"Code": "NoSuchKey"}}, "GetObject")

    monkeypatch.setattr(boto3, "client", lambda service, region_name: Store())
    monkeypatch.setenv("OSRA_AI_RELEASE_BUCKET", "store")
    with pytest.raises(ps.ReleaseError, match="approval_missing"):
        ps.fetch_approval("e" * 64)
    assert asked == [{"Bucket": "store", "Key": f"own-model/approvals/{'e' * 64}.json"}]


@pytest.mark.parametrize("config_labels", [
    {"labels": list(LABELS), "labels_by_tag": {"v11": list(LABELS_WITH_GAMBLING)}},
    {"labels": list(LABELS_WITH_GAMBLING), "labels_by_tag": {"v9b": list(LABELS)}},
])
def test_mixed_seven_and_eight_class_routes_score_and_prove_their_own_labels(
    production, capsys, monkeypatch, config_labels
):
    # Mutant: keeping `LABELS` in `ProductionScorer.score` drops `gambling` from the eight-class response;
    # keeping `LABELS` in `prove()` records `0.01` instead of `0.92` when gambling alone is highest;
    # returning `gambling` on the seven-class route leaks an absent head; dropping warning-only turns
    # gambling into critical.
    mixed_thresholds = {
        "en": {**{label: 0.5 for label in LABELS}, "gambling": 0.7},
        "fr": {label: 0.5 for label in LABELS},
    }

    def load_mixed(tag, pin, config):
        route_labels = config.labels_for_tag(tag)

        def score(text):
            harmful = text in HARMFUL
            if tag == "v11":
                assert route_labels == LABELS_WITH_GAMBLING
                return {label: 0.92 if harmful and label == "gambling" else 0.01 for label in route_labels}
            assert route_labels == LABELS
            return {label: 0.9 if harmful and label == "cyberbullying" else 0.01 for label in route_labels}

        return LoadedModel(
            tag=tag,
            model_name=f"osra-own-{tag}",
            model_sha256=pin.manifest["model.safetensors"],
            scorer=score,
        )

    _, client = production(start=False, config={**config_labels, "thresholds": mixed_thresholds})
    scorer = ps.ProductionScorer(
        load_model=load_mixed,
        load_approval=lambda sha: (production.directory / f"{sha}.approval").read_bytes(),
    )
    monkeypatch.setattr(ps, "scorer", scorer)
    scorer.start(production.directory)
    assert client.get("/health/ready").status_code == 200

    # Seven-class route (`fr` on `v9b`): never includes `gambling`.
    fr_hit = ask(client, CONTROLS["fr"]["model_positive"])
    assert fr_hit.status_code == 200
    fr_body = fr_hit.json()
    assert set(fr_body["categories"]) == set(LABELS) | {"safe"}
    assert "gambling" not in fr_body["categories"]
    assert (fr_body["flagged"], fr_body["flagged_categories"], fr_body["severity"]) == (True, ["cyberbullying"], "warning")

    # Eight-class route (`en` on `v11`): gambling alone is highest (0.92), included, and warning-only.
    en_hit = ask(client, CONTROLS["en"]["model_positive"])
    assert en_hit.status_code == 200
    en_body = en_hit.json()
    assert set(en_body["categories"]) == set(LABELS_WITH_GAMBLING) | {"safe"}
    assert en_body["categories"]["gambling"] == 0.92
    assert en_body["categories"]["safe"] == 0.08
    assert (en_body["flagged"], en_body["flagged_categories"], en_body["severity"]) == (True, ["gambling"], "warning")

    # Proof records the gambling top_score (0.92) on the eight-class route and never counts `safe`.
    monkeypatch.delenv("OSRA_AI_APPROVAL_SHA256")
    proof_scorer = ps.ProductionScorer(load_model=load_mixed)
    assert ps.prove(proof_scorer, production.directory) == 0
    out = capsys.readouterr().out
    proof = json.loads(out)
    assert (proof["failure"], proof["proof"]["ok"]) == (None, True)
    by_case = {(row["route"], row["case"]): row for row in proof["cases"]}
    assert (by_case[("en", "model_positive")]["flagged"], by_case[("en", "model_positive")]["top_score"]) == (True, 0.92)
    assert (by_case[("fr", "model_positive")]["flagged"], by_case[("fr", "model_positive")]["top_score"]) == (True, 0.9)
    for route in ("en", "fr"):
        for neg_case in ("model_negative", "plain_negative"):
            assert (by_case[(route, neg_case)]["flagged"], by_case[(route, neg_case)]["top_score"]) == (False, 0.01)
    assert not any(text in out for cases in CONTROLS.values() for text in cases.values())


@pytest.mark.parametrize("bad_config", [
    {"labels": [*LABELS, "scam"]},
    {"labels": ["gambling", *LABELS]},
    {"labels_by_tag": {"v11": [*LABELS, "scam"]}},
    {"labels_by_tag": {"v11": ["gambling", *LABELS]}},
])
def test_production_refuses_unknown_or_reordered_labels(production, bad_config):
    # Mutant: relaxing label validation in `load_serving_config` lets unapproved classes into production.
    scorer, client = production(config=bad_config)
    assert scorer._failure == "serving_config"
    assert client.get("/health/ready").status_code == 503


def test_a_release_may_pin_a_gambling_branch_where_the_route_serves_eight_classes(tmp_path):
    # Mutant: comparing the pinned names only with MANIFEST_FILES refuses every release with a branch.
    eight = {"labels_by_tag": {"v11": list(LABELS_WITH_GAMBLING)}, "thresholds": {
        "en": {label: 0.5 for label in LABELS_WITH_GAMBLING}, "fr": {label: 0.5 for label in LABELS}}}
    pinned = [*MANIFEST, f"{'d' * 64}  {BRANCH_FILE}"]
    for manifest, count in ((MANIFEST, 6), (pinned, 7)):
        sha = write_release(tmp_path, config=eight, record={"models": {"v9b": V9B, "v11": _model(manifest=manifest)}})
        assert len(ps.load_release("release.json", sha, tmp_path).models["v11"].manifest) == count
