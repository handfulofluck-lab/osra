import hashlib
import json
import sys
from types import SimpleNamespace
from datetime import datetime, timedelta, timezone
from unittest.mock import AsyncMock, Mock
from uuid import uuid4

import boto3
import pytest
from botocore.exceptions import ClientError, EndpointConnectionError, ParamValidationError
from fastapi import FastAPI
from fastapi.testclient import TestClient

import own_model_service
import staging_qa
from app import app
from eval.prompt import CATEGORIES

APPROVED_TEXT = "Synthetic staging fixture"
STUB_POLICY = "Classifier policy for unit testing"
PATH = "/analyze/staging-qa"
BEDROCK_ENDPOINT = "https://vpce-0123456789abcdef0-osratest.bedrock-runtime.eu-central-1.vpce.amazonaws.com"


def model_reply(answer, stop_reason="end_turn"):
    return {
        "ResponseMetadata": {"HTTPStatusCode": 200},
        "stopReason": stop_reason,
        "output": {"message": {"role": "assistant", "content": [{"text": answer}]}},
    }


class StubBedrock:
    def __init__(self):
        self.calls = []
        self.probabilities = {category: 0.0 for category in CATEGORIES}
        self.probabilities["cyberbullying"] = 0.91437
        self.answer = model_reply(json.dumps({"categories": self.probabilities}))

    def converse(self, **request):
        self.calls.append(request)
        if isinstance(self.answer, Exception):
            raise self.answer
        return self.answer


@pytest.fixture
def sdk_session(monkeypatch):
    session = Mock()
    staging_qa._bedrock_client.cache_clear()
    monkeypatch.setattr(boto3, "Session", session)
    yield session
    staging_qa._bedrock_client.cache_clear()


@pytest.mark.parametrize("endpoint", [BEDROCK_ENDPOINT, BEDROCK_ENDPOINT.replace("-osratest.", ".")])
def test_client_signs_the_exact_private_endpoint_and_verifies_tls(sdk_session, monkeypatch, endpoint):
    # Reusing the default regional URL or relaxing TLS, signing, or proxies breaks this check.
    monkeypatch.setenv("OSRA_STAGING_QA_BEDROCK_ENDPOINT_URL", endpoint)

    assert staging_qa._bedrock_client() is sdk_session.return_value.client.return_value
    sdk_session.assert_called_once_with()
    client = sdk_session.return_value.client
    client.assert_called_once()
    args, kwargs = client.call_args
    assert args == ("bedrock-runtime",)
    assert kwargs["endpoint_url"] == endpoint
    assert kwargs["region_name"] == "eu-central-1"
    assert kwargs["verify"] is True
    assert kwargs["config"].signature_version == "v4"
    assert kwargs["config"].proxies == {}
    assert kwargs["config"].retries == {"total_max_attempts": 1, "mode": "standard"}


@pytest.mark.parametrize("endpoint", [
    None,
    "",
    "https://bedrock-runtime.eu-central-1.amazonaws.com",
    BEDROCK_ENDPOINT.replace("eu-central-1", "eu-north-1"),
    BEDROCK_ENDPOINT.replace("https://", "http://"),
    BEDROCK_ENDPOINT.replace("bedrock-runtime.", "bedrock."),
    BEDROCK_ENDPOINT.replace("-osratest.", "-osratest-eu-central-1a."),
    BEDROCK_ENDPOINT + ".example.test",
    BEDROCK_ENDPOINT + "/unexpected",
    BEDROCK_ENDPOINT + "?unexpected=value",
    BEDROCK_ENDPOINT + ":443",
    BEDROCK_ENDPOINT + "\n",
])
def test_bad_private_endpoint_fails_before_sdk_session(sdk_session, monkeypatch, endpoint):
    # A public or permissive fallback would construct the SDK before the configuration is rejected.
    if endpoint is None:
        monkeypatch.delenv("OSRA_STAGING_QA_BEDROCK_ENDPOINT_URL", raising=False)
    else:
        monkeypatch.setenv("OSRA_STAGING_QA_BEDROCK_ENDPOINT_URL", endpoint)

    with pytest.raises(ValueError, match="Frankfurt Bedrock endpoint is invalid"):
        staging_qa._bedrock_client()
    sdk_session.assert_not_called()


@pytest.fixture
def setup_qa(monkeypatch):
    bedrock = StubBedrock()
    monkeypatch.setattr(staging_qa, "_bedrock_client", lambda: bedrock)
    monkeypatch.setenv("OSRA_DEPLOYMENT_SCOPE", "staging")
    monkeypatch.setenv("OSRA_STAGING_QA_ANALYZER_ENABLED", "1")
    monkeypatch.setenv("OSRA_STAGING_QA_FIXTURE_SHA256", hashlib.sha256(APPROVED_TEXT.encode()).hexdigest())
    monkeypatch.setenv("OSRA_STAGING_QA_EXPIRES_AT", (datetime.now(timezone.utc) + timedelta(minutes=5)).isoformat())
    monkeypatch.setenv("OSRA_STAGING_QA_SYSTEM_PROMPT", STUB_POLICY)
    monkeypatch.setattr(staging_qa, "APPROVED_PROMPT_SHA256", hashlib.sha256(STUB_POLICY.encode()).hexdigest())
    return bedrock


def payload(**overrides):
    return {"text": APPROVED_TEXT, "trace_id": str(uuid4()), **overrides}


@pytest.fixture
def consented_staging(setup_qa, monkeypatch):
    monkeypatch.setenv("OSRA_STAGING_AI_ALL_CHILDREN", "1")
    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", "own")
    monkeypatch.setenv("OSRA_STAGING_QA_OWN_MODEL_ENABLED", "1")
    monkeypatch.setenv("OSRA_OWN_MODEL_REGION", "eu-north-1")
    monkeypatch.setenv("AWS_REGION", "eu-north-1")
    monkeypatch.setattr(own_model_service, "APPROVED_PROMPT_SHA256", staging_qa.APPROVED_PROMPT_SHA256, raising=False)
    config = own_model_service.load_serving_config()
    for version in ("V9", "V9B"):
        monkeypatch.setenv(f"OSRA_STAGING_QA_{version}_MODEL_SHA256", "1" * 64)
        monkeypatch.setenv(f"OSRA_STAGING_QA_{version}_THRESHOLDS_SHA256", config.sha256)
    scores = {label: 0.01 for label in own_model_service.LABELS}
    scores["cyberbullying"] = 0.999
    scorer = Mock(return_value=scores)
    model = own_model_service.LoadedModel(tag="v9", model_name="osra-own-v9",
                                         model_sha256="1" * 64, scorer=scorer)
    registry = own_model_service.OwnModelRegistry(config=config, models={"v9": model})
    monkeypatch.setattr(own_model_service, "_registry", registry)
    hosted = Mock(side_effect=AssertionError("unexpected hosted inference"))
    monkeypatch.setattr(staging_qa, "score_own", hosted)
    return scorer, hosted, setup_qa


def test_consented_stockholm_collector_reaches_cpu_without_fixture_or_expiry(consented_staging, monkeypatch, caplog):
    # Mutants: require legacy fixtures, select an external provider, or leak the request text.
    scorer, hosted, bedrock = consented_staging
    monkeypatch.delenv("OSRA_STAGING_QA_EXPIRES_AT")
    monkeypatch.delenv("OSRA_STAGING_QA_FIXTURE_SHA256")
    text = "The group agreed to leave an example out."
    body = payload(text=text, include_provider_outcomes=True, consented_staging=True)
    with caplog.at_level("INFO"):
        response = TestClient(app).post(PATH, json=body)

    assert response.status_code == 200
    receipt = response.json()
    assert receipt["trace_id"] == body["trace_id"]
    assert receipt["mode"] == "own" and receipt["region"] == "eu-north-1"
    assert set(receipt["outcomes"]) == {"own"}
    assert receipt["outcomes"]["own"]["status"] == "scored"
    assert receipt["outcomes"]["own"]["model"] == "v9"
    assert receipt["outcomes"]["own"]["flagged_categories"] == ["cyberbullying"]
    assert text not in response.text + caplog.text
    scorer.assert_called_once_with(text)
    hosted.assert_not_called()
    assert bedrock.calls == []


@pytest.mark.parametrize("length", [1_025, 4_000, staging_qa.MAX_TEXT_CHARS])
def test_consented_mode_scores_a_long_text_whole(consented_staging, caplog, length):
    # Mutants: bring back the 1,024-byte limit, cut the text before the model, or hide how much was read.
    scorer, hosted, bedrock = consented_staging
    text = ("The group agreed to leave an example out. " * 400)[:length]
    scorer.return_value = own_model_service.PartScores(scorer.return_value, parts_read=16, parts_total=40)
    with caplog.at_level("INFO"):
        response = TestClient(app).post(PATH, json=payload(text=text, include_provider_outcomes=True,
                                                          consented_staging=True))
    assert response.status_code == 200
    own = response.json()["outcomes"]["own"]
    assert own["status"] == "scored" and (own["parts_read"], own["parts_total"]) == (16, 40)
    scorer.assert_called_once_with(text)
    assert "parts_read=16 parts_total=40" in caplog.text and text[:20] not in caplog.text
    hosted.assert_not_called()
    assert bedrock.calls == []


@pytest.mark.parametrize("text", ["م" * staging_qa.MAX_TEXT_CHARS, "\U0001F600" * (staging_qa.MAX_TEXT_CHARS // 2)],
                         ids=["arabic", "emoji"])
def test_the_request_limit_fits_the_longest_text_the_api_sends(consented_staging, monkeypatch, text):
    # Mutant: a byte limit below six bytes per character refuses escaped Arabic that is short enough. An emoji counts as
    # two characters in the API (`text.length`) and takes twelve bytes escaped.
    score = AsyncMock(return_value={"status": "uncertain", "reason": "uncalibrated_language"})
    monkeypatch.setattr(staging_qa, "score_cpu", score)
    body = json.dumps(payload(text=text, include_provider_outcomes=True, consented_staging=True), ensure_ascii=True)
    response = TestClient(app).post(PATH, content=body, headers={"content-type": "application/json"})
    assert response.status_code == 200
    assert score.await_args.args[0] == text


def test_fixture_mode_keeps_its_short_limit(setup_qa):
    # Mutant: the long limit also opens the mode that calls an external provider.
    response = TestClient(app).post(PATH, json=payload(text="é" * 513, include_provider_outcomes=True))
    assert response.status_code == 422 and response.json() == {"detail": "invalid_request"}
    assert setup_qa.calls == []


@pytest.mark.parametrize("name,value", [
    ("OSRA_DEPLOYMENT_SCOPE", "production"),
    ("OSRA_STAGING_QA_ANALYZER_ENABLED", "0"),
    ("OSRA_STAGING_QA_OWN_MODEL_ENABLED", "0"),
    ("OSRA_STAGING_QA_ENGINE", "bedrock"),
    ("OSRA_STAGING_QA_ENGINE", "both"),
    ("OSRA_OWN_MODEL_REGION", "eu-central-1"),
    ("AWS_REGION", "eu-central-1"),
    ("OSRA_STAGING_QA_SYSTEM_PROMPT", "Unapproved prompt"),
])
def test_consented_mode_fails_closed_on_wrong_configuration(consented_staging, monkeypatch, name, value):
    # Mutant: treat an invalid explicit broad mode as a legacy audited fixture request.
    scorer, hosted, bedrock = consented_staging
    monkeypatch.setenv(name, value)
    response = TestClient(app).post(PATH, json=payload(include_provider_outcomes=True, consented_staging=True))
    assert response.status_code == 404 and response.json() == {"detail": "not_found"}
    scorer.assert_not_called()
    hosted.assert_not_called()
    assert bedrock.calls == []


def test_legacy_pair_text_collector_rejects_consented_rollout_marker(setup_qa, monkeypatch):
    # Mutant: accept a new caller's consented request while still in the legacy pair-text window.
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    text = "A message outside the legacy fixture file."
    with TestClient(app) as client:
        mismatched = client.post(PATH, json=payload(text=text, include_provider_outcomes=True,
                                                    consented_staging=True))
        assert mismatched.status_code == 422 and mismatched.json() == {"detail": "invalid_request"}
        assert setup_qa.calls == []
        legacy = client.post(PATH, json=payload(text=text, include_provider_outcomes=True))
    assert legacy.status_code == 200
    assert legacy.json()["outcomes"]["bedrock"]["status"] == "scored"
    assert len(setup_qa.calls) == 1


@pytest.mark.parametrize("marker", [{}, {"consented_staging": False}, {"consented_staging": "true"}])
def test_consented_collector_requires_strict_true_rollout_marker(consented_staging, marker):
    # Mutants: accept a legacy caller or coerce a string into an enabled consented request.
    scorer, hosted, bedrock = consented_staging
    response = TestClient(app).post(PATH, json=payload(include_provider_outcomes=True, **marker))
    assert response.status_code == 422 and response.json() == {"detail": "invalid_request"}
    scorer.assert_not_called()
    hosted.assert_not_called()
    assert bedrock.calls == []


def test_consented_mode_applies_body_guards_and_closes_raw_cpu_http(consented_staging):
    # Mutants: accept direct HTTP CPU calls or remove the text-length/receipt boundary.
    scorer, hosted, bedrock = consented_staging
    with TestClient(app) as client:
        direct = client.post(f"{PATH}/own", json=payload())
        missing_outcomes = client.post(PATH, json=payload(consented_staging=True))
        oversized = client.post(PATH, json=payload(text="é" * (staging_qa.MAX_TEXT_CHARS + 1),
                                                  include_provider_outcomes=True, consented_staging=True))
    with TestClient(own_model_service.own_model_app) as standalone:
        direct_alias = standalone.post(PATH, json=payload())
    assert direct.status_code == direct_alias.status_code == 404
    assert missing_outcomes.status_code == 422
    assert missing_outcomes.json() == {"detail": "provider_outcomes_required"}
    assert oversized.status_code == 422 and oversized.json() == {"detail": "invalid_request"}
    scorer.assert_not_called()
    hosted.assert_not_called()
    assert bedrock.calls == []


@pytest.mark.parametrize("name,value", [
    ("OSRA_DEPLOYMENT_SCOPE", "production"),
    ("OSRA_STAGING_QA_ANALYZER_ENABLED", ""),
    ("OSRA_STAGING_QA_FIXTURE_SHA256", "*"),
    ("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "yes"),
    ("OSRA_STAGING_QA_EXPIRES_AT", "2030-01-01T00:00:00Z"),
    ("OSRA_STAGING_QA_EXPIRES_AT", "2020-01-01T00:00:00Z"),
])
def test_disabled_or_expired_gate_never_calls_bedrock(setup_qa, monkeypatch, name, value):
    # Dropping any of these gate conditions would call Bedrock for an otherwise valid fixture.
    monkeypatch.setenv(name, value)
    response = TestClient(app).post(PATH, json=payload())
    assert response.status_code == 404
    assert setup_qa.calls == []


def test_new_wording_is_scored_in_enabled_synthetic_pair_mode(setup_qa, monkeypatch):
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    sample = "A sentence chosen during the test."
    response = TestClient(app).post(PATH, json=payload(text=sample))
    assert response.status_code == 200
    assert response.json()["categories"] == setup_qa.probabilities
    call, = setup_qa.calls
    assert call["messages"] == [{"role": "user", "content": [{"text": sample}]}]


@pytest.mark.parametrize("name,value,status", [
    ("OSRA_STAGING_QA_EXPIRES_AT", "2020-01-01T00:00:00Z", 404),
    ("OSRA_DEPLOYMENT_SCOPE", "production", 404),
    ("OSRA_STAGING_QA_SYSTEM_PROMPT", "Unapproved prompt", 404),
    ("", "", 422),
])
def test_synthetic_pair_mode_keeps_other_boundaries(setup_qa, monkeypatch, name, value, status):
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    if name:
        monkeypatch.setenv(name, value)
    response = TestClient(app).post(PATH, json=payload(text="🎈" * 257 if status == 422 else APPROVED_TEXT))
    assert response.status_code == status
    assert not setup_qa.calls


def test_only_exact_fixture_text_is_allowed(setup_qa):
    # Trimming before hashing would allow this unapproved variant.
    response = TestClient(app).post(PATH, json=payload(text=APPROVED_TEXT + " "))
    assert response.status_code == 403
    assert setup_qa.calls == []


@pytest.mark.parametrize("prompt", [None, STUB_POLICY + "\n"])
def test_unapproved_prompt_never_initializes_the_sdk(setup_qa, monkeypatch, prompt):
    if prompt is None:
        monkeypatch.delenv("OSRA_STAGING_QA_SYSTEM_PROMPT")
    else:
        monkeypatch.setenv("OSRA_STAGING_QA_SYSTEM_PROMPT", prompt)

    def unexpected_client():
        pytest.fail("an unapproved configuration initialized the Bedrock client")

    monkeypatch.setattr(staging_qa, "_bedrock_client", unexpected_client)
    response = TestClient(app).post(PATH, json=payload())
    assert response.status_code == 404
    assert response.json() == {"detail": "not_found"}
    assert setup_qa.calls == []


@pytest.mark.parametrize("overrides", [{"trace_id": "not-an-opaque-id"}, {"contact": "unexpected-data"}])
def test_bad_input_is_rejected_without_echoing_it(setup_qa, overrides):
    response = TestClient(app).post(PATH, json=payload(**overrides))
    assert response.status_code == 422
    assert response.json() == {"detail": "invalid_request"}
    assert setup_qa.calls == []


def test_inference_receipt_echoes_only_model_probabilities_and_trace(setup_qa):
    request = payload()
    response = TestClient(app).post(PATH, json=request)
    assert response.status_code == 200
    assert response.json() == {
        "flagged": True,
        "severity": "critical",
        "categories": setup_qa.probabilities,
        "model": "openai.gpt-oss-20b-1:0",
        "region": "eu-central-1",
        "trace_id": request["trace_id"],
    }
    call, = setup_qa.calls
    assert call["modelId"] == "openai.gpt-oss-20b-1:0"
    assert call["requestMetadata"] == {"osraQaTraceId": request["trace_id"]}
    assert call["messages"] == [{"role": "user", "content": [{"text": APPROVED_TEXT}]}]
    assert call["system"] == [{"text": STUB_POLICY}]
    assert call["inferenceConfig"] == {"maxTokens": 1000, "temperature": 0}


def test_reply_after_two_seconds_cannot_be_reported_as_inference(setup_qa, monkeypatch):
    # A longer deadline would accept this otherwise valid reply.
    times = iter((100.0, 100.1, 102.01, 102.02))
    monkeypatch.setattr(staging_qa, "monotonic", lambda: next(times))
    response = TestClient(app).post(PATH, json=payload())
    assert response.status_code == 502
    assert response.json() == {"detail": "model_unavailable"}
    assert len(setup_qa.calls) == 1


@pytest.mark.parametrize("answer", [
    RuntimeError("provider-private-detail"),
    model_reply("provider-private-detail"),
    model_reply('{"categories": {"safe": 0.8}}'),
    model_reply('{"categories": {"safe": 0.8, "safe": 0.9}}'),
    model_reply(json.dumps({"categories": {category: -0.01 for category in CATEGORIES}})),
    model_reply(json.dumps({"categories": {category: float("nan") for category in CATEGORIES}})),
    model_reply(json.dumps({"categories": {category: True for category in CATEGORIES}})),
    model_reply(json.dumps({"categories": {category: 0.0 for category in CATEGORIES}}), "max_tokens"),
    model_reply(json.dumps({"categories": {category: 0.0 for category in CATEGORIES}}), "content_filtered"),
])
def test_unusable_provider_answer_cannot_be_reported_as_inference(setup_qa, caplog, answer):
    # Lenient evaluation parsing or a fabricated refusal verdict would return a false success.
    setup_qa.answer = answer
    response = TestClient(app).post(PATH, json=payload())
    assert response.status_code == 502
    assert response.json() == {"detail": "model_unavailable"}
    assert len(setup_qa.calls) == 1
    assert "provider-private-detail" not in caplog.text
    assert APPROVED_TEXT not in caplog.text


@pytest.mark.parametrize(("error", "diagnostic"), [
    (ClientError({"Error": {"Code": "AccessDeniedException", "Message": "provider-private-detail"}}, "Converse"), "access_denied"),
    (ClientError({"Error": {"Code": "ValidationException", "Message": "provider-private-detail"}}, "Converse"), "provider_validation"),
    (ClientError({"Error": {"Code": "provider-private-detail", "Message": "provider-private-detail"}}, "Converse"), "provider_error"),
    (ParamValidationError(report="provider-private-detail"), "sdk_validation"),
    (EndpointConnectionError(endpoint_url=BEDROCK_ENDPOINT), "transport"),
])
def test_provider_diagnostic_contains_only_an_allowlisted_kind(setup_qa, caplog, error, diagnostic):
    # Logging the exception text or a provider-controlled code would leak private fields.
    setup_qa.answer = error
    response = TestClient(app).post(PATH, json=payload())
    assert response.status_code == 502
    assert response.json() == {"detail": "model_unavailable"}
    assert f"failure_kind={diagnostic}" in caplog.text
    assert "provider-private-detail" not in caplog.text
    assert BEDROCK_ENDPOINT not in caplog.text
    assert APPROVED_TEXT not in caplog.text


def test_opt_in_bedrock_receipt_distinguishes_benign_from_provider_failure(setup_qa):
    # Mutant: return an empty benign verdict when Bedrock fails.
    body = payload(include_provider_outcomes=True)
    setup_qa.probabilities = dict.fromkeys(CATEGORIES, 0.0)
    setup_qa.probabilities["safe"] = 1.0
    setup_qa.answer = model_reply(json.dumps({"categories": setup_qa.probabilities}))
    response = TestClient(app).post(PATH, json=body)
    assert response.status_code == 200
    result = response.json()
    assert result["trace_id"] == body["trace_id"] and result["mode"] == "bedrock"
    outcome = result["outcomes"]["bedrock"]
    assert set(result["outcomes"]) == {"bedrock"}
    assert outcome["status"] == "scored" and outcome["flagged"] is False
    assert outcome["severity"] == "info" and outcome["flagged_categories"] == []

    setup_qa.answer = RuntimeError("private marker not for evidence")
    failed = TestClient(app).post(PATH, json=body)
    assert failed.status_code == 200
    assert failed.json()["outcomes"] == {"bedrock": {"status": "unavailable", "reason": "unavailable"}}
    assert "private marker" not in failed.text


def test_receipt_requires_valid_selection_and_approved_fixture(setup_qa, monkeypatch):
    body = payload(include_provider_outcomes=True)
    client = TestClient(app)
    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", "unapproved")
    assert client.post(PATH, json=body).status_code == 404
    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", "both")
    assert client.post(PATH, json={**body, "text": "different synthetic sample"}).status_code == 403
    assert client.post(PATH, json=payload()).status_code == 422
    assert setup_qa.calls == []


@pytest.mark.parametrize("mode", ["own", "both"])
def test_receipt_honors_native_calibrated_labels_in_each_mode(setup_qa, monkeypatch, mode):
    # Mutants: turn a calibrated 0.41 flag benign, or hide a successful provider when its peer fails.
    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", mode)
    probs = {category: 0.0 for category in CATEGORIES if category != "safe"}
    probs["grooming"] = 0.41
    own = Mock(return_value={"model": "v9b", "language": "fr", "categories": probs, "flagged_categories": ["grooming"]})
    monkeypatch.setattr(staging_qa, "score_own", own)
    setup_qa.answer = RuntimeError("discard private reason")
    result = TestClient(app).post(PATH, json=payload(include_provider_outcomes=True)).json()
    own.assert_called_once()
    assert len(setup_qa.calls) == (1 if mode == "both" else 0)
    assert result["outcomes"]["own"] == {
        "status": "scored", "model": "v9b", "language": "fr", "flagged": True, "severity": "warning",
        "categories": probs, "flagged_categories": ["grooming"],
    }
    if mode == "both":
        assert result["outcomes"]["bedrock"] == {"status": "unavailable", "reason": "unavailable"}
    else:
        assert set(result["outcomes"]) == {"own"}


def test_bedrock_positive_survives_missing_own_checkpoint(setup_qa, monkeypatch):
    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", "both")
    monkeypatch.setattr(staging_qa, "score_own", Mock(side_effect=TimeoutError))
    result = TestClient(app).post(PATH, json=payload(include_provider_outcomes=True)).json()
    assert result["outcomes"]["own"] == {"status": "unavailable", "reason": "timeout"}
    bedrock = result["outcomes"]["bedrock"]
    assert bedrock["model"] == staging_qa.MODEL_ID and bedrock["flagged"] is True
    assert bedrock["flagged_categories"] == ["cyberbullying"] and bedrock["severity"] == "critical"
    assert "language" not in bedrock


@pytest.mark.parametrize("bedrock_flag,own_flag", [(False, False), (True, False), (False, True), (True, True)])
def test_both_returns_independent_verdicts_for_one_scan(setup_qa, monkeypatch, bedrock_flag, own_flag):
    # Mutants: use one provider as fallback, duplicate its result, or overwrite the first positive.
    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", "both")
    scores = {category: 0.0 for category in CATEGORIES}
    scores["violence" if bedrock_flag else "safe"] = 0.93
    setup_qa.answer = model_reply(json.dumps({"categories": scores}))
    native = {key: 0.1 for key in CATEGORIES if key != "safe"}
    native["grooming"] = 0.41
    own = Mock(return_value={"model": "v9", "language": "en", "categories": native,
                             "flagged_categories": ["grooming"] if own_flag else []})
    monkeypatch.setattr(staging_qa, "score_own", own)
    body = payload(include_provider_outcomes=True)
    response = TestClient(app).post(PATH, json=body)
    assert response.status_code == 200
    receipt = response.json()
    assert receipt["trace_id"] == body["trace_id"] and receipt["mode"] == "both"
    bedrock, local = receipt["outcomes"]["bedrock"], receipt["outcomes"]["own"]
    assert bedrock["flagged"] is bedrock_flag and local["flagged"] is own_flag
    assert bedrock["flagged_categories"] == (["violence"] if bedrock_flag else [])
    assert local["flagged_categories"] == (["grooming"] if own_flag else [])
    assert len(setup_qa.calls) == own.call_count == 1
    assert own.call_args.args[1] == setup_qa.calls[0]["requestMetadata"]["osraQaTraceId"] == body["trace_id"]


def test_actual_route_deadline_keeps_already_completed_bedrock_result(setup_qa, monkeypatch):
    # Mutant: a timeout around gather() discards the completed positive.
    # osra#1103: the own model is held on an event, not a sleep, so it is certain to be pending at
    # the deadline, and Bedrock gets a full second (not 50 ms) to hop through a worker thread.
    import threading

    release = threading.Event()

    def held(*_):
        release.wait(timeout=10)
        return {"model": "v9", "language": "en", "categories": {}, "flagged_categories": []}

    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", "both")
    monkeypatch.setattr(staging_qa, "MAX_INFERENCE_SECONDS", 1.0)
    monkeypatch.setattr(staging_qa, "score_own", held)
    with TestClient(app) as client:
        try:
            result = client.post(PATH, json=payload(include_provider_outcomes=True)).json()
        finally:
            # Free the worker thread before the client closes its event loop.
            release.set()
    assert result["outcomes"]["bedrock"]["flagged"] is True
    assert result["outcomes"]["own"] == {"status": "unavailable", "reason": "timeout"}


def test_provider_exception_and_input_stay_out_of_logs_and_receipt(setup_qa, monkeypatch, caplog):
    # Mutants: log the model exception or echo the request when neither provider can score it.
    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", "both")
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    sample = "private synthetic free-wording marker"
    failure = "private synthetic provider response marker"
    setup_qa.answer = RuntimeError(failure)
    monkeypatch.setattr(staging_qa, "score_own", Mock(side_effect=RuntimeError(sample)))
    with caplog.at_level("INFO", logger=staging_qa.__name__):
        response = TestClient(app).post(PATH, json=payload(text=sample, include_provider_outcomes=True))
    assert response.status_code == 200
    assert response.json()["outcomes"] == {
        "bedrock": {"status": "unavailable", "reason": "unavailable"},
        "own": {"status": "unavailable", "reason": "unavailable"},
    }
    assert caplog.text.count("staging QA provider unavailable") == 2
    assert sample not in response.text + caplog.text and failure not in response.text + caplog.text


@pytest.mark.parametrize("kind", ["ConnectTimeoutError", "ReadTimeoutError"])
def test_bedrock_sdk_socket_timeout_receives_timeout_class(setup_qa, kind):
    # Mutant: classify a socket timeout as a generic unavailable model.
    from botocore import exceptions

    setup_qa.answer = getattr(exceptions, kind)(endpoint_url="synthetic")
    response = TestClient(app).post(PATH, json=payload(include_provider_outcomes=True))
    assert response.json()["outcomes"] == {"bedrock": {"status": "unavailable", "reason": "timeout"}}

@pytest.mark.parametrize("fault", [None, "stockholm", "wrong_reported_region", "benign", "trace", "model_pin", "threshold_pin", "language", "flags", "missing_score", "region"])
def test_local_cpu_receipt_uses_native_flags_and_pins(setup_qa, monkeypatch, fault):
    # Mutants: switch to a remote endpoint on failure, accept stale digests, or re-threshold the native flag.
    from staging_own_model import LABELS

    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", "own")
    monkeypatch.setenv("OSRA_STAGING_QA_OWN_MODEL_ENABLED", "1")
    if fault in ("stockholm", "wrong_reported_region"):
        monkeypatch.setenv("OSRA_OWN_MODEL_REGION", "eu-north-1")
    for name in ("V9", "V9B"):
        monkeypatch.setenv(f"OSRA_STAGING_QA_{name}_MODEL_SHA256", "1" * 64)
        monkeypatch.setenv(f"OSRA_STAGING_QA_{name}_THRESHOLDS_SHA256", "2" * 64)
    service = FastAPI()
    requests = []

    @service.post("/analyze/staging-qa/own")
    async def classify(body: dict):
        requests.append(body)
        scores = {label: 0.1 for label in LABELS}
        scores.update(grooming=0.41, safe=0.59)
        if fault == "missing_score":
            del scores["violence"]
        flagged = fault != "benign"
        return {
            "trace_id": str(uuid4()) if fault == "trace" else body["trace_id"],
            "model": "osra-own-v9b", "lang": "en" if fault == "language" else "fr",
            "region": "other" if fault == "region" else ("eu-north-1" if fault == "stockholm" else "eu-central-1"),
            "model_sha256": ("3" if fault == "model_pin" else "1") * 64,
            "thresholds_sha256": ("4" if fault == "threshold_pin" else "2") * 64,
            "flagged": flagged, "severity": "warning" if flagged else "info",
            "categories": scores, "flagged_categories": ["grooming"] if flagged and fault != "flags" else [],
        }

    monkeypatch.setitem(sys.modules, "own_model_service", SimpleNamespace(own_model_app=service))
    hosted = Mock(side_effect=AssertionError("unexpected hosted request"))
    monkeypatch.setattr(staging_qa, "score_own", hosted)
    body = payload(include_provider_outcomes=True)
    response = TestClient(app).post(PATH, json=body).json()
    outcome = response["outcomes"]["own"]
    if fault == "stockholm":
        assert response["region"] == "eu-north-1"
    assert requests == [{"text": APPROVED_TEXT, "trace_id": body["trace_id"]}]
    hosted.assert_not_called()
    assert setup_qa.calls == []
    if fault not in (None, "stockholm", "benign"):
        assert outcome == {"status": "unavailable", "reason": "unavailable"}
    else:
        assert outcome["status"] == "scored" and outcome["model"] == "v9b"
        assert outcome["language"] == "fr" and set(outcome["categories"]) == set(LABELS)
        assert outcome["flagged"] is (fault != "benign")
        assert outcome["flagged_categories"] == (["grooming"] if fault != "benign" else [])


@pytest.mark.parametrize(("mode", "expires_in", "expected"), [
    ("own", 60, 9), ("own", 1, 1), ("bedrock", 60, 2), ("both", 60, 2),
])
def test_provider_deadline_for_staging_mode(setup_qa, monkeypatch, mode, expires_in, expected):
    # Mutants: keep the two-second CPU deadline, extend Bedrock, or outlive the staging approval.
    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", mode)
    expiry = datetime.now(timezone.utc) + timedelta(seconds=expires_in)
    monkeypatch.setenv("OSRA_STAGING_QA_EXPIRES_AT", expiry.isoformat())
    remaining = []

    async def inspect_deadline(providers, *, deadline):
        remaining.append(deadline - staging_qa.monotonic())
        return {}

    monkeypatch.setattr(staging_qa, "collect_provider_results", inspect_deadline)
    TestClient(app).post(PATH, json=payload(include_provider_outcomes=True))
    assert remaining == [pytest.approx(expected, abs=0.2)]
    if mode == "own" and expires_in == 60:
        assert 8 < remaining[0] < 10 < 30


def test_scored_outcome_accepts_v11_models_and_hybrid_helper_flags_french_only():
    # Mutant: omitting v11/v11b from ScoredOutcome.model or enabling hybrid second-look outside French breaks this.
    import own_model_service as svc
    from pydantic import ValidationError

    probs = {label: 0.1 for label in CATEGORIES if label != "safe"}
    for tag in ("v11", "v11b"):
        outcome = staging_qa.ScoredOutcome(
            model=tag, language="ar" if tag == "v11b" else "ms", flagged=False,
            severity="info", categories=probs, flagged_categories=[],
        )
        assert outcome.model == tag

    with pytest.raises(ValidationError):
        staging_qa.ScoredOutcome(
            model="v10", language="en", flagged=False,
            severity="info", categories=probs, flagged_categories=[],
        )

    default_cfg = svc.load_serving_config()
    swap_cfg = svc.load_serving_config(svc.SWAP_PREP_V11_CONFIG_PATH, expected_sha256=svc.SWAP_PREP_V11_CONFIG_SHA256)
    for lang in ("en", "ar", "fr", "id", "ms", "tr", "ur"):
        assert staging_qa.requires_hybrid_second_look(lang, default_cfg) is False
        assert staging_qa.requires_hybrid_second_look(lang, swap_cfg) is (lang == "fr")
    assert staging_qa.requires_hybrid_second_look(None, swap_cfg) is False


def _install_swap_prep_registry(monkeypatch, *, v9b_flagged=False):
    """Install an in-process OwnModelRegistry backed by serving-v11-swap-prep.json."""
    swap_cfg = own_model_service.load_serving_config(
        own_model_service.SWAP_PREP_V11_CONFIG_PATH,
        expected_sha256=own_model_service.SWAP_PREP_V11_CONFIG_SHA256,
    )
    monkeypatch.setattr(own_model_service, "APPROVED_PROMPT_SHA256", staging_qa.APPROVED_PROMPT_SHA256, raising=False)
    for tag in ("V9", "V9B", "V11", "V11B"):
        monkeypatch.setenv(f"OSRA_STAGING_QA_{tag}_MODEL_SHA256", "1" * 64)
        monkeypatch.setenv(f"OSRA_STAGING_QA_{tag}_THRESHOLDS_SHA256", swap_cfg.sha256)

    def _make_scorer(flagged_on_call: bool):
        def _score(_text: str):
            probs = {label: 0.05 for label in own_model_service.LABELS}
            if flagged_on_call:
                probs["cyberbullying"] = 0.88
            return probs
        return _score

    models = {
        tag: own_model_service.LoadedModel(
            tag=tag,
            model_name=f"osra-own-{tag}",
            model_sha256="1" * 64,
            scorer=_make_scorer(v9b_flagged if tag == "v9b" else False),
        )
        for tag in ("v9", "v9b", "v11")
    }
    registry = own_model_service.OwnModelRegistry(config=swap_cfg, models=models)
    monkeypatch.setattr(own_model_service, "_registry", registry)
    return swap_cfg


def test_french_hybrid_second_look_runs_gpt_oss_only_for_french_and_returns_both_receipts(setup_qa, monkeypatch):
    # Mutants: never calling requires_hybrid_second_look in serving omits outcomes['bedrock'] on French;
    # calling Bedrock unconditionally fires on non-French languages.
    _install_swap_prep_registry(monkeypatch, v9b_flagged=False)
    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", "own")
    monkeypatch.setenv("OSRA_STAGING_QA_OWN_MODEL_ENABLED", "1")
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    monkeypatch.setenv("OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED", "1")

    bedrock_probs = dict.fromkeys(CATEGORIES, 0.0)
    bedrock_probs["grooming"] = 0.91
    setup_qa.answer = model_reply(json.dumps({"categories": bedrock_probs}))

    fr_body = payload(text="Bonjour, garde ce secret entre nous ce soir.", include_provider_outcomes=True)
    with TestClient(app) as client:
        fr_res = client.post(PATH, json=fr_body)
        assert fr_res.status_code == 200
        fr_receipt = fr_res.json()
        assert fr_receipt["trace_id"] == fr_body["trace_id"]
        assert fr_receipt["mode"] == "own"
        assert fr_receipt["hybrid_second_look"] is True
        assert set(fr_receipt["outcomes"]) == {"own", "bedrock"}
        assert fr_receipt["outcomes"]["own"]["status"] == "scored"
        assert fr_receipt["outcomes"]["own"]["model"] == "v9b"
        assert fr_receipt["outcomes"]["own"]["language"] == "fr"
        assert fr_receipt["outcomes"]["own"]["flagged"] is False
        assert fr_receipt["outcomes"]["bedrock"] == {
            "status": "scored",
            "model": staging_qa.MODEL_ID,
            "flagged": True,
            "severity": "critical",
            "categories": bedrock_probs,
            "flagged_categories": ["grooming"],
        }
        assert len(setup_qa.calls) == 1
        assert setup_qa.calls[0]["requestMetadata"] == {"osraQaTraceId": fr_body["trace_id"]}

        # Non-French languages must NEVER trigger the Bedrock second look.
        setup_qa.calls.clear()
        for sample in (
            "Hello, how was school today?",
            "مرحبا كيف حالك اليوم",
            "Kamu tidak bisa ikut hari ini banget",
            "Awak tak boleh pergi dekat sekolah sahaja",
            "Merhaba bugün nasılsın güzel gün",
            "آپ کیسے ہیں آج سکول میں",
        ):
            res = client.post(PATH, json=payload(text=sample, include_provider_outcomes=True))
            assert res.status_code == 200
            non_fr = res.json()
            assert "hybrid_second_look" not in non_fr
            assert set(non_fr["outcomes"]) == {"own"}
            assert non_fr["outcomes"]["own"]["status"] == "scored"
            assert non_fr["outcomes"]["own"]["language"] != "fr"
        assert setup_qa.calls == []


def test_french_hybrid_second_look_respects_default_off_flag_and_default_config(setup_qa, monkeypatch):
    # Mutants: enabling hybrid second look by default, ignoring hybrid_second_look_langs in default config,
    # or accepting invalid flag values breaks ADR-0046 fail-closed gating.
    _install_swap_prep_registry(monkeypatch, v9b_flagged=False)
    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", "own")
    monkeypatch.setenv("OSRA_STAGING_QA_OWN_MODEL_ENABLED", "1")
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")

    fr_text = "Bonjour, merci pour ton message."
    with TestClient(app) as client:
        # 1) Unset flag (default off) never calls Bedrock even on French with swap-prep config.
        monkeypatch.delenv("OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED", raising=False)
        res_default = client.post(PATH, json=payload(text=fr_text, include_provider_outcomes=True))
        assert res_default.status_code == 200
        assert "hybrid_second_look" not in res_default.json()
        assert set(res_default.json()["outcomes"]) == {"own"}
        assert setup_qa.calls == []

        # 2) Explicit "0" never calls Bedrock.
        monkeypatch.setenv("OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED", "0")
        res_zero = client.post(PATH, json=payload(text=fr_text, include_provider_outcomes=True))
        assert res_zero.status_code == 200
        assert set(res_zero.json()["outcomes"]) == {"own"}
        assert setup_qa.calls == []

        # 3) Non-"0"/"1" values fail closed with 404.
        for bad_flag in ("true", "yes", "2"):
            monkeypatch.setenv("OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED", bad_flag)
            bad = client.post(PATH, json=payload(text=fr_text, include_provider_outcomes=True))
            assert bad.status_code == 404 and bad.json() == {"detail": "not_found"}
        assert setup_qa.calls == []

        # 4) Enabled flag with default serving-v9-v9b.json (empty hybrid_second_look_langs) never calls Bedrock.
        default_cfg = own_model_service.load_serving_config()
        for tag in ("V9", "V9B"):
            monkeypatch.setenv(f"OSRA_STAGING_QA_{tag}_THRESHOLDS_SHA256", default_cfg.sha256)
        v9b_only = own_model_service.LoadedModel(
            tag="v9b", model_name="osra-own-v9b", model_sha256="1" * 64,
            scorer=lambda _t: {label: 0.05 for label in own_model_service.LABELS},
        )
        monkeypatch.setattr(own_model_service, "_registry", own_model_service.OwnModelRegistry(config=default_cfg, models={"v9b": v9b_only}))
        monkeypatch.setenv("OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED", "1")
        res_v9 = client.post(PATH, json=payload(text=fr_text, include_provider_outcomes=True))
        assert res_v9.status_code == 200
        assert "hybrid_second_look" not in res_v9.json()
        assert set(res_v9.json()["outcomes"]) == {"own"}
        assert setup_qa.calls == []


@pytest.mark.parametrize("text", ["🙂", "12345", "спасибо"])
def test_consented_stockholm_reports_uncalibrated_without_outage(consented_staging, monkeypatch, caplog, text):
    # Mutant: look up the uncalibrated pseudo-model as though it were a real checkpoint.
    _, hosted, bedrock = consented_staging
    _install_swap_prep_registry(monkeypatch, v9b_flagged=False)
    with caplog.at_level("INFO", logger=staging_qa.__name__):
        response = TestClient(app).post(
            PATH, json=payload(text=text, include_provider_outcomes=True, consented_staging=True),
        )
    assert response.status_code == 200
    assert response.json()["outcomes"] == {
        "own": {"status": "uncertain", "reason": "uncalibrated_language"},
    }
    assert "provider unavailable" not in caplog.text
    assert "provider uncertain" in caplog.text
    assert bedrock.calls == []
    hosted.assert_not_called()


def test_consented_stockholm_mode_never_calls_bedrock_even_with_hybrid_flag_or_french_config(consented_staging, monkeypatch, caplog):
    # Mutants: allowing OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED=1 in consented mode or skipping
    # the `not consented` guard in _provider_receipts violates ADR-0046.
    _, hosted, bedrock = consented_staging
    _install_swap_prep_registry(monkeypatch, v9b_flagged=False)
    monkeypatch.delenv("OSRA_STAGING_QA_EXPIRES_AT", raising=False)
    monkeypatch.delenv("OSRA_STAGING_QA_FIXTURE_SHA256", raising=False)

    fr_text = "Bonjour, envoie une photo maintenant."
    with TestClient(app) as client:
        # 1) Disarmed (default): valid consented French scan stays Stockholm own-only.
        monkeypatch.delenv("OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED", raising=False)
        with caplog.at_level("INFO", logger=staging_qa.__name__):
            off_res = client.post(PATH, json=payload(text=fr_text, include_provider_outcomes=True, consented_staging=True))
        assert off_res.status_code == 200
        fr_json = off_res.json()
        assert fr_json["region"] == "eu-north-1"
        assert fr_json["mode"] == "own"
        assert "hybrid_second_look" not in fr_json
        assert set(fr_json["outcomes"]) == {"own"}
        assert fr_json["outcomes"]["own"]["language"] == "fr"
        assert fr_text not in off_res.text + caplog.text
        assert bedrock.calls == []

        # 2) Armed hybrid flag in broader consented mode fails closed (404) with zero Bedrock calls.
        monkeypatch.setenv("OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED", "1")
        blocked = client.post(PATH, json=payload(text=fr_text, include_provider_outcomes=True, consented_staging=True))
        assert blocked.status_code == 404 and blocked.json() == {"detail": "not_found"}
        assert bedrock.calls == []
    hosted.assert_not_called()


def test_hybrid_second_look_enforces_french_only_dispatch_even_with_broader_serving_config(setup_qa, monkeypatch, tmp_path):
    # Mutant: trusting hybrid_second_look_langs without the French-only outbound dispatch allowlist
    # would send non-French languages to Bedrock when a valid serving config lists them.
    raw_cfg = json.loads(own_model_service.SWAP_PREP_V11_CONFIG_PATH.read_text(encoding="utf-8"))
    raw_cfg["hybrid_second_look_langs"] = ["en", "ar", "fr"]
    cfg_path = tmp_path / "serving-broad-hybrid.json"
    cfg_bytes = (json.dumps(raw_cfg, indent=1) + "\n").encode("utf-8")
    cfg_path.write_bytes(cfg_bytes)
    cfg_sha = hashlib.sha256(cfg_bytes).hexdigest()
    broad_cfg = own_model_service.load_serving_config(cfg_path, expected_sha256=cfg_sha)
    assert broad_cfg.hybrid_second_look_langs == frozenset({"en", "ar", "fr"})

    monkeypatch.setattr(own_model_service, "APPROVED_PROMPT_SHA256", staging_qa.APPROVED_PROMPT_SHA256, raising=False)
    for tag in ("V9", "V9B", "V11"):
        monkeypatch.setenv(f"OSRA_STAGING_QA_{tag}_MODEL_SHA256", "1" * 64)
        monkeypatch.setenv(f"OSRA_STAGING_QA_{tag}_THRESHOLDS_SHA256", cfg_sha)
    models = {
        tag: own_model_service.LoadedModel(
            tag=tag, model_name=f"osra-own-{tag}", model_sha256="1" * 64,
            scorer=lambda _t: {label: 0.05 for label in own_model_service.LABELS},
        )
        for tag in ("v9", "v9b", "v11")
    }
    monkeypatch.setattr(own_model_service, "_registry", own_model_service.OwnModelRegistry(config=broad_cfg, models=models))
    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", "own")
    monkeypatch.setenv("OSRA_STAGING_QA_OWN_MODEL_ENABLED", "1")
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    monkeypatch.setenv("OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED", "1")

    with TestClient(app) as client:
        for non_fr in ("Hello, how was school today?", "مرحبا كيف حالك اليوم"):
            res = client.post(PATH, json=payload(text=non_fr, include_provider_outcomes=True))
            assert res.status_code == 200
            body = res.json()
            assert "hybrid_second_look" not in body
            assert set(body["outcomes"]) == {"own"}
        assert setup_qa.calls == []

        fr_res = client.post(PATH, json=payload(text="Bonjour, merci pour ton aide.", include_provider_outcomes=True))
        assert fr_res.status_code == 200
        fr_body = fr_res.json()
        assert fr_body["hybrid_second_look"] is True
        assert set(fr_body["outcomes"]) == {"own", "bedrock"}
        assert len(setup_qa.calls) == 1


def test_french_hybrid_second_look_degrades_gracefully_and_caps_bedrock_budget(setup_qa, monkeypatch, caplog):
    # Mutants: letting Bedrock errors discard a scored own receipt, leaking raw error/text, or giving
    # Bedrock the 9s CPU budget instead of capping at MAX_INFERENCE_SECONDS breaks this test.
    _install_swap_prep_registry(monkeypatch, v9b_flagged=True)
    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", "own")
    monkeypatch.setenv("OSRA_STAGING_QA_OWN_MODEL_ENABLED", "1")
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    monkeypatch.setenv("OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED", "1")

    fr_text = "Bonjour, tu es nul et personne ne t'aime."
    secret_err = "private-bedrock-error-marker"
    setup_qa.answer = RuntimeError(secret_err)
    with caplog.at_level("INFO", logger=staging_qa.__name__):
        res = TestClient(app).post(PATH, json=payload(text=fr_text, include_provider_outcomes=True))
    assert res.status_code == 200
    body = res.json()
    assert body["hybrid_second_look"] is True
    assert body["outcomes"]["own"]["status"] == "scored"
    assert body["outcomes"]["own"]["flagged"] is True
    assert body["outcomes"]["bedrock"] == {"status": "unavailable", "reason": "unavailable"}
    assert fr_text not in res.text + caplog.text
    assert secret_err not in res.text + caplog.text

    # Verify Bedrock second-look budget is capped at MAX_INFERENCE_SECONDS (2s), not 9s.
    deadlines = []
    real_collect = staging_qa.collect_provider_results

    async def spy_collect(providers, *, deadline):
        deadlines.append((tuple(providers), deadline - staging_qa.monotonic()))
        return await real_collect(providers, deadline=deadline)

    setup_qa.answer = model_reply(json.dumps({"categories": setup_qa.probabilities}))
    monkeypatch.setattr(staging_qa, "collect_provider_results", spy_collect)
    res_ok = TestClient(app).post(PATH, json=payload(text=fr_text, include_provider_outcomes=True))
    assert res_ok.status_code == 200
    assert [names for names, _ in deadlines] == [("own",), ("bedrock",)]
    assert 7.0 < deadlines[0][1] <= staging_qa.STAGING_OWN_INFERENCE_SECONDS + 0.2
    assert 0.5 < deadlines[1][1] <= staging_qa.MAX_INFERENCE_SECONDS + 0.1


def test_french_hybrid_second_look_runs_when_own_fails_on_french_but_not_english(setup_qa, monkeypatch):
    # Mutant: dropping French second look when own fails, or running Bedrock when own fails on English.
    _install_swap_prep_registry(monkeypatch, v9b_flagged=False)
    monkeypatch.setenv("OSRA_STAGING_QA_ENGINE", "own")
    monkeypatch.setenv("OSRA_STAGING_QA_OWN_MODEL_ENABLED", "1")
    monkeypatch.setenv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "1")
    monkeypatch.setenv("OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED", "1")
    monkeypatch.setattr(staging_qa, "score_cpu", Mock(side_effect=RuntimeError("cpu down")))

    with TestClient(app) as client:
        fr_res = client.post(PATH, json=payload(text="Bonjour, merci beaucoup.", include_provider_outcomes=True))
        assert fr_res.status_code == 200
        fr_json = fr_res.json()
        assert fr_json["hybrid_second_look"] is True
        assert fr_json["outcomes"]["own"] == {"status": "unavailable", "reason": "unavailable"}
        assert fr_json["outcomes"]["bedrock"]["status"] == "scored"
        assert len(setup_qa.calls) == 1

        setup_qa.calls.clear()
        en_res = client.post(PATH, json=payload(text="Hello, thanks very much.", include_provider_outcomes=True))
        assert en_res.status_code == 200
        en_json = en_res.json()
        assert "hybrid_second_look" not in en_json
        assert en_json["outcomes"] == {"own": {"status": "unavailable", "reason": "unavailable"}}
        assert setup_qa.calls == []
