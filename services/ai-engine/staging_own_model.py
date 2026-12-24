"""Private Frankfurt transport and receipt validation for the OSRA staging checkpoints."""

import hashlib
import json
import math
import os
import re
from datetime import datetime, timezone
from functools import lru_cache
from time import monotonic

import boto3
import httpx
from botocore.config import Config
from botocore.exceptions import ConnectTimeoutError, ReadTimeoutError
from fastapi import HTTPException

REGION = "eu-central-1"
STOCKHOLM_REGION = "eu-north-1"
APPROVED_PROMPT_SHA256 = "813e670c456b1e1dd9863be0ca186b82f18bfea8049f231c9731d2ab132578a8"
_CPU_SCOPE_KEY = "osra.in_process_cpu"
_CPU_SCOPE_MARKER = object()
PRIVATE_RUNTIME = re.compile(r"https://vpce-[a-f0-9]+(?:-[a-z0-9]+)?\.runtime\.sagemaker\.eu-central-1\.vpce\.amazonaws\.com")
SAGEMAKER_VERSIONS = ("v9", "v9b")
ENDPOINTS = {
    "v9": "osra-staging-own-v9",
    "v9b": "osra-staging-own-v9b",
    "v11": "osra-staging-own-v11",
    "v11b": "osra-staging-own-v11b",
}
MODEL_NAMES_TO_TAG = {f"osra-own-{tag}": tag for tag in ENDPOINTS}
LANGUAGES = {"v9": {"en", "id", "ms", "tr", "ur"}, "v9b": {"ar", "fr"}}
# These are the native checkpoint labels pinned by #997. No Bedrock vocabulary or cutoff applies.
LABELS = ("cyberbullying", "self_harm", "grooming", "violence", "sexual_content", "substance_use", "hate_speech")
MAX_REPLY_BYTES = 8192
# A phone stops collecting a screen after 4,000 characters (`MAX_CAPTURE_CHARS`), but its last message is sent whole.
# The CPU models read a long text in parts. The API's limit (`OWN_MODEL_MAX_TEXT_CHARS`) is the same number, but it counts
# UTF-16 units: an emoji is two there and one here. So the API's limit is the tighter one, and what passes it passes here.
MAX_TEXT_CHARS = 16_000


def consented_staging_scoring(approved_prompt_sha256: str) -> bool:
    """Reject an explicit broad-mode request unless it is the private Stockholm CPU configuration."""
    if os.environ.get("OSRA_STAGING_AI_ALL_CHILDREN") != "1":
        return False
    try:
        prompt = os.environ.get("OSRA_STAGING_QA_SYSTEM_PROMPT", "").encode("utf-8")
    except UnicodeEncodeError:
        raise HTTPException(status_code=404, detail="not_found") from None
    if (
        os.environ.get("OSRA_DEPLOYMENT_SCOPE") != "staging"
        or os.environ.get("OSRA_STAGING_QA_ENGINE") != "own"
        or os.environ.get("OSRA_STAGING_QA_ANALYZER_ENABLED") != "1"
        or os.environ.get("OSRA_STAGING_QA_OWN_MODEL_ENABLED") != "1"
        or os.environ.get("OSRA_OWN_MODEL_REGION") != STOCKHOLM_REGION
        or os.environ.get("AWS_REGION", STOCKHOLM_REGION) != STOCKHOLM_REGION
        or hashlib.sha256(prompt).hexdigest() != approved_prompt_sha256
    ):
        raise HTTPException(status_code=404, detail="not_found")
    return True


def is_in_process_cpu_call(scope) -> bool:
    return scope.get(_CPU_SCOPE_KEY) is _CPU_SCOPE_MARKER


@lru_cache(maxsize=1)
def _client():
    url = os.environ.get("OSRA_STAGING_QA_SAGEMAKER_ENDPOINT_URL", "")
    if not PRIVATE_RUNTIME.fullmatch(url):
        raise ValueError("Invalid private staging runtime")
    return boto3.Session().client(
        "sagemaker-runtime", region_name=REGION, endpoint_url=url, verify=True,
        config=Config(signature_version="v4", connect_timeout=0.35, read_timeout=1.5,
                      retries={"total_max_attempts": 1, "mode": "standard"}, proxies={}),
    )


def _pins(versions=SAGEMAKER_VERSIONS):
    pins = {}
    for version in versions:
        if version not in ENDPOINTS:
            raise ValueError("Unsupported checkpoint version")
        prefix = f"OSRA_STAGING_QA_{version.upper()}_"
        model = os.environ.get(prefix + "MODEL_SHA256", "")
        thresholds = os.environ.get(prefix + "THRESHOLDS_SHA256", "")
        if not all(re.fullmatch(r"[a-f0-9]{64}", value) for value in (model, thresholds)):
            raise ValueError("Missing approved checkpoint pins")
        pins[version] = model, thresholds
    return pins


def _unique(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("Duplicate model reply field")
    return fields


def _invoke(version, text, trace, language, expires, deadline):
    client = _client()
    request = {"text": text, "trace_id": trace}
    if language is not None:
        request["lang"] = language
    # Credential discovery may block. Never send a second checkpoint request after expiry.
    if datetime.now(timezone.utc) >= expires or monotonic() >= deadline:
        raise TimeoutError
    try:
        response = client.invoke_endpoint(
            EndpointName=ENDPOINTS[version], ContentType="application/json", Accept="application/json",
            Body=json.dumps(request, ensure_ascii=False).encode(),
        )
        body = response["Body"]
        try:
            if response["ResponseMetadata"]["HTTPStatusCode"] != 200 or response.get("ContentType", "").split(";")[0] != "application/json":
                raise ValueError("Invalid checkpoint response")
            raw = body.read(MAX_REPLY_BYTES + 1)
        finally:
            body.close()
    except (ConnectTimeoutError, ReadTimeoutError) as error:
        raise TimeoutError from error
    if len(raw) > MAX_REPLY_BYTES:
        raise ValueError("Oversized checkpoint response")
    if monotonic() >= deadline or datetime.now(timezone.utc) >= expires:
        raise TimeoutError
    result = json.loads(raw, object_pairs_hook=_unique)
    if not isinstance(result, dict) or result.get("trace_id") != trace:
        raise ValueError("Unmatched checkpoint response")
    return result


def _validated(reply, version, pins, expected_language=None, allowed_languages=LANGUAGES, labels=LABELS):
    fields = {"trace_id", "model", "language", "model_sha256", "thresholds_sha256", "probs", "flagged_categories", "verdict"}
    if set(reply) != fields or reply["model"] != version or (reply["model_sha256"], reply["thresholds_sha256"]) != pins[version]:
        raise ValueError("Unverified checkpoint")
    language = reply["language"]
    if language not in allowed_languages[version] | {"uncertain"} or (expected_language is not None and language != expected_language):
        raise ValueError("Unexpected checkpoint language")
    probs, flagged = reply["probs"], reply["flagged_categories"]
    if not isinstance(probs, dict) or set(probs) != set(labels) or not all(
        type(value) in (int, float) and math.isfinite(value) and 0 <= value <= 1 for value in probs.values()
    ):
        raise ValueError("Invalid checkpoint probabilities")
    if not isinstance(flagged, list) or any(label not in labels for label in flagged) or len(set(flagged)) != len(flagged):
        raise ValueError("Invalid checkpoint flags")
    if reply["verdict"] != ("flagged" if flagged else "safe"):
        raise ValueError("Inconsistent checkpoint verdict")
    return {"model": version, "language": language, "categories": probs, "flagged_categories": flagged}


async def score_cpu(text, trace, expires, deadline, expected_region):
    """Call the staging CPU route in this process, without network or provider fallback."""
    import own_model_service

    own_model_app = own_model_service.own_model_app
    get_registry = getattr(own_model_service, "get_registry", None)
    if get_registry is not None:
        cfg = get_registry().get_config()
        active_versions = cfg.active_tags
        allowed_languages = {tag: set(cfg.languages_for_tag(tag)) for tag in active_versions}
        labels_by_version = {tag: cfg.labels_for_tag(tag) for tag in active_versions}
    else:
        active_versions = SAGEMAKER_VERSIONS
        allowed_languages = LANGUAGES
        labels_by_version = {tag: LABELS for tag in active_versions}

    pins = _pins(active_versions)
    if datetime.now(timezone.utc) >= expires or monotonic() >= deadline:
        raise TimeoutError

    # Scope metadata is set by the Python transport, independently of any HTTP headers.
    async def in_process_cpu_app(scope, receive, send):
        await own_model_app({**scope, _CPU_SCOPE_KEY: _CPU_SCOPE_MARKER}, receive, send)

    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=in_process_cpu_app),
                                 base_url="http://in-process.invalid", trust_env=False) as client:
        response = await client.post("/analyze/staging-qa/own", json={"text": text, "trace_id": trace})
    if datetime.now(timezone.utc) >= expires or monotonic() >= deadline:
        raise TimeoutError
    if response.status_code != 200 or len(response.content) > MAX_REPLY_BYTES:
        raise ValueError("CPU scoring unavailable")
    reply = json.loads(response.content, object_pairs_hook=_unique)
    if reply["trace_id"] != trace or reply["region"] != expected_region:
        raise ValueError("Unmatched CPU receipt")
    status = reply.get("status", "scored")
    if status == "uncertain":
        if (
            expected_region != STOCKHOLM_REGION
            or reply.get("model") != "uncalibrated"
            or reply.get("lang") != "unknown"
            or reply.get("flagged") is not False
            or reply.get("severity") != "info"
            or reply.get("categories") != {}
            or reply.get("flagged_categories") != []
            or reply.get("model_sha256") != ""
            or reply.get("thresholds_sha256") not in {thresholds for _, thresholds in pins.values()}
        ):
            raise ValueError("Invalid uncertain CPU receipt")
        return {"status": "uncertain", "reason": "uncalibrated_language"}
    if status != "scored":
        raise ValueError("Invalid CPU receipt status")
    version = MODEL_NAMES_TO_TAG[reply["model"]]
    if version not in allowed_languages or reply["lang"] not in allowed_languages[version]:
        raise ValueError("Unexpected CPU checkpoint language")
    scores = reply["categories"]
    # Seven classes, or eight with gambling (#1637): the serving config decides per checkpoint.
    labels = labels_by_version[version]
    if set(scores) != {*labels, "safe"} or type(reply["flagged"]) is not bool:
        raise ValueError("Invalid CPU receipt")
    # The CPU route adds a derived safe score. Only the native categories enter the receipt.
    native = {"trace_id": trace, "model": version, "language": reply["lang"],
              "model_sha256": reply["model_sha256"], "thresholds_sha256": reply["thresholds_sha256"],
              "probs": {label: scores[label] for label in labels}, "flagged_categories": reply["flagged_categories"],
              "verdict": "flagged" if reply["flagged"] else "safe"}
    result = _validated(native, version, pins, allowed_languages=allowed_languages, labels=labels)
    read, total = reply.get("parts_read", 1), reply.get("parts_total", 1)
    if type(read) is not int or type(total) is not int or not 1 <= read <= total:
        raise ValueError("Invalid CPU receipt parts")
    return {**result, "parts_read": read, "parts_total": total}


def score_own(text, trace, expires, deadline):
    """The serving code owns language and calibration. A failed uncertain comparison has no verdict."""
    pins = _pins()
    first = _invoke("v9", text, trace, None, expires, deadline)
    if set(first) == {"trace_id", "route", "language"}:
        if first["route"] != "v9b" or first["language"] not in LANGUAGES["v9b"]:
            raise ValueError("Unsupported checkpoint route")
        second = _invoke("v9b", text, trace, first["language"], expires, deadline)
        return _validated(second, "v9b", pins, first["language"])
    primary = _validated(first, "v9", pins)
    if primary["language"] != "uncertain":
        return primary
    second = _invoke("v9b", text, trace, "uncertain", expires, deadline)
    secondary = _validated(second, "v9b", pins, "uncertain")
    category_scores = {label: max(primary["categories"][label], secondary["categories"][label]) for label in LABELS}
    flagged = [label for label in LABELS if label in primary["flagged_categories"] or label in secondary["flagged_categories"]]
    return {"model": "v9+v9b", "language": "uncertain", "categories": category_scores, "flagged_categories": flagged}
