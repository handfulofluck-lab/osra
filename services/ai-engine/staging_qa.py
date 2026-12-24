"""Private staging QA collector for the approved model providers."""

import asyncio
import hashlib
import logging
import os
import re
from datetime import datetime, timedelta, timezone
from functools import lru_cache
from time import monotonic
from typing import Literal

from botocore.exceptions import (
    ClientError,
    ConnectTimeoutError,
    CredentialRetrievalError,
    EndpointConnectionError,
    NoCredentialsError,
    ParamValidationError,
    PartialCredentialsError,
    ReadTimeoutError,
    SSLError,
)
from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field, UUID4, ValidationError

from eval.prompt import parse_categories
from model import _severity
from staging_own_model import (
    APPROVED_PROMPT_SHA256,
    MAX_TEXT_CHARS,
    STOCKHOLM_REGION,
    consented_staging_scoring,
    score_cpu,
    score_own,
)
from staging_provider_results import collect_provider_results

MODEL_ID = "openai.gpt-oss-20b-1:0"
REGION = "eu-central-1"
PRIVATE_ENDPOINT_URL = re.compile(
    r"https://vpce-[a-f0-9]+(?:-[a-z0-9]+)?\.bedrock-runtime\."
    rf"{REGION}\.vpce\.amazonaws\.com"
)
# MAX_TEXT_CHARS as JSON with every character escaped to six bytes, and room for the other fields.
MAX_REQUEST_BYTES = 131_072
MAX_FIXTURE_TEXT_BYTES = 1024
MAX_APPROVAL_WINDOW = timedelta(hours=1)
MAX_INFERENCE_SECONDS = 2
STAGING_OWN_INFERENCE_SECONDS = 9

PROVIDER_FAILURE_KINDS = {
    "AccessDeniedException": "access_denied",
    "ModelAccessDeniedException": "access_denied",
    "ValidationException": "provider_validation",
    "ThrottlingException": "throttled",
    "ServiceQuotaExceededException": "throttled",
}

logger = logging.getLogger(__name__)
router = APIRouter()


class StagingQaRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    text: str = Field(min_length=1, max_length=MAX_TEXT_CHARS)
    trace_id: UUID4
    include_provider_outcomes: bool = Field(default=False, strict=True)
    consented_staging: bool = Field(default=False, strict=True)


class StagingQaResponse(BaseModel):
    flagged: bool
    severity: Literal["info", "warning", "critical"]
    categories: dict[str, float]
    model: str
    region: str
    trace_id: UUID4


class ScoredOutcome(BaseModel):
    model_config = ConfigDict(extra="forbid", allow_inf_nan=False)

    status: Literal["scored"] = "scored"
    model: Literal["openai.gpt-oss-20b-1:0", "v9", "v9b", "v9+v9b", "v11", "v11b"]
    language: Literal["en", "id", "ms", "tr", "ur", "ar", "fr", "uncertain"] | None = None
    flagged: bool
    severity: Literal["info", "warning", "critical"]
    categories: dict[str, float]
    flagged_categories: list[str]
    parts_read: int | None = None
    parts_total: int | None = None


def requires_hybrid_second_look(lang: str | None, config=None) -> bool:
    """Return True when the active serving config pairs `lang` with GPT OSS hybrid second-look (e.g. `fr`)."""
    if not lang:
        return False
    if config is None:
        from own_model_service import get_registry

        config = get_registry().get_config()
    return lang in config.hybrid_second_look_langs


class UncertainOutcome(BaseModel):
    status: Literal["uncertain"] = "uncertain"
    reason: Literal["uncalibrated_language"] = "uncalibrated_language"


class UnavailableOutcome(BaseModel):
    model_config = ConfigDict(extra="forbid")

    status: Literal["unavailable"] = "unavailable"
    reason: Literal["timeout", "unavailable"]


HYBRID_SECOND_LOOK_DISPATCH_LANGS: frozenset[str] = frozenset({"fr"})


class ProviderResponse(BaseModel):
    trace_id: UUID4
    mode: Literal["bedrock", "own", "both"]
    region: Literal["eu-central-1", "eu-north-1"] = REGION
    outcomes: dict[Literal["bedrock", "own"], ScoredOutcome | UncertainOutcome | UnavailableOutcome]
    hybrid_second_look: bool | None = None


def _hybrid_second_look_enabled() -> bool:
    """Explicit opt-in gate (default off) so ADR-0046 own-only deployments never call Bedrock unexpectedly."""
    raw = os.environ.get("OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED", "0")
    if raw not in ("0", "1"):
        raise HTTPException(status_code=404, detail="not_found")
    return raw == "1"


def _should_run_hybrid_second_look(lang: str | None) -> bool:
    # Enforce the French-only outbound dispatch boundary in code even if a serving config lists extra languages.
    if lang not in HYBRID_SECOND_LOOK_DISPATCH_LANGS:
        return False
    try:
        return requires_hybrid_second_look(lang)
    except Exception:
        return False


def _test_approval() -> tuple[datetime | None, set[str] | None, str]:
    if (
        os.environ.get("OSRA_DEPLOYMENT_SCOPE") != "staging"
        or os.environ.get("OSRA_STAGING_QA_ANALYZER_ENABLED") != "1"
    ):
        raise HTTPException(status_code=404, detail="not_found")
    hybrid_enabled = _hybrid_second_look_enabled()
    # Deployment injects the exact approved bytes from the private task configuration.
    system_prompt = os.environ.get("OSRA_STAGING_QA_SYSTEM_PROMPT", "")
    if consented_staging_scoring(APPROVED_PROMPT_SHA256):
        # ADR-0046 keeps broader consented staging strictly on the Stockholm own model.
        if hybrid_enabled:
            raise HTTPException(status_code=404, detail="not_found")
        # Consent, opt-in and quota checks belong to the staging API, the private service's only caller.
        return None, None, system_prompt
    try:
        expires_at = datetime.fromisoformat(os.environ.get("OSRA_STAGING_QA_EXPIRES_AT", ""))
        prompt_digest = hashlib.sha256(system_prompt.encode("utf-8")).hexdigest()
    except ValueError:
        raise HTTPException(status_code=404, detail="not_found") from None
    now = datetime.now(timezone.utc)
    allow_pair_text = os.environ.get("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", "0")
    if (
        expires_at.utcoffset() != timedelta(0)
        or not now < expires_at <= now + MAX_APPROVAL_WINDOW
        or allow_pair_text not in ("0", "1")
        or prompt_digest != APPROVED_PROMPT_SHA256
    ):
        raise HTTPException(status_code=404, detail="not_found")
    if allow_pair_text == "1":
        # The private caller is the staging API, which binds requests to the synthetic pairing.
        return expires_at, None, system_prompt
    entries = os.environ.get("OSRA_STAGING_QA_FIXTURE_SHA256", "").split(",")
    digests = {entry.strip() for entry in entries}
    if len(entries) > 8 or not all(re.fullmatch(r"[0-9a-f]{64}", digest) for digest in digests):
        raise HTTPException(status_code=404, detail="not_found")
    return expires_at, digests, system_prompt


@lru_cache(maxsize=1)
def _bedrock_client():
    endpoint_url = os.environ.get("OSRA_STAGING_QA_BEDROCK_ENDPOINT_URL", "")
    if not PRIVATE_ENDPOINT_URL.fullmatch(endpoint_url):
        raise ValueError("Frankfurt Bedrock endpoint is invalid")

    import boto3
    from botocore.config import Config

    return boto3.Session().client(
        "bedrock-runtime",
        region_name=REGION,
        endpoint_url=endpoint_url,
        verify=True,
        config=Config(
            signature_version="v4",
            connect_timeout=0.35,
            read_timeout=1.5,
            retries={"total_max_attempts": 1, "mode": "standard"},
            proxies={},
        ),
    )


def _infer(
    text: str,
    trace_id: str,
    system_prompt: str,
    expires_at: datetime,
    deadline: float,
) -> dict[str, float]:
    client = _bedrock_client()
    # Role credentials may take time to load. Re-check the deadline before sending any text.
    if datetime.now(timezone.utc) >= expires_at or monotonic() >= deadline:
        raise TimeoutError("staging QA inference deadline elapsed")
    reply = client.converse(
        modelId=MODEL_ID,
        system=[{"text": system_prompt}],
        messages=[{"role": "user", "content": [{"text": text}]}],
        inferenceConfig={"maxTokens": 1000, "temperature": 0},
        additionalModelRequestFields={"reasoning_effort": "low"},
        requestMetadata={"osraQaTraceId": trace_id},
    )
    if reply["ResponseMetadata"]["HTTPStatusCode"] != 200 or reply["stopReason"] != "end_turn":
        raise ValueError("Bedrock did not complete the classifier reply")
    message = reply["output"]["message"]
    if message["role"] != "assistant":
        raise ValueError("Bedrock did not return an assistant message")
    answer = "".join(block["text"] for block in message["content"] if "text" in block)
    return parse_categories(answer, strict=True)


def _failure_kind(error: Exception) -> str:
    """Keep provider messages, request bodies, and unrecognized codes out of logs."""
    if isinstance(error, ClientError):
        code = error.response.get("Error", {}).get("Code")
        return PROVIDER_FAILURE_KINDS.get(code, "provider_error") if isinstance(code, str) else "provider_error"
    if isinstance(error, ParamValidationError):
        return "sdk_validation"
    if isinstance(error, (NoCredentialsError, PartialCredentialsError, CredentialRetrievalError)):
        return "credentials"
    if isinstance(error, (ConnectTimeoutError, ReadTimeoutError, EndpointConnectionError, SSLError)):
        return "transport"
    if isinstance(error, TimeoutError):
        return "deadline"
    if isinstance(error, (KeyError, TypeError, ValueError)):
        return "invalid_result"
    return "unexpected"


async def _provider_receipts(data, mode, expires_at, system_prompt, started):
    trace = str(data.trace_id)
    budget = STAGING_OWN_INFERENCE_SECONDS if mode == "own" else MAX_INFERENCE_SECONDS
    # A fixture approval limits its provider budget. Consented CPU mode has a per-call bound.
    consented = expires_at is None
    now = datetime.now(timezone.utc)
    if consented:
        expires_at = now + timedelta(seconds=budget)
    remaining = (expires_at - now).total_seconds()
    deadline = min(started + budget, monotonic() + remaining)

    cpu = "1" if consented else os.environ.get("OSRA_STAGING_QA_OWN_MODEL_ENABLED", "0")
    region = REGION
    if consented or (mode == "own" and cpu == "1" and os.environ.get("OSRA_OWN_MODEL_REGION") == STOCKHOLM_REGION):
        region = STOCKHOLM_REGION

    async def bedrock(call_deadline=deadline):
        try:
            categories = await asyncio.to_thread(_infer, data.text, trace, system_prompt, expires_at, call_deadline)
        except (ConnectTimeoutError, ReadTimeoutError) as error:
            raise TimeoutError from error
        harmful = {key: score for key, score in categories.items() if key != "safe"}
        severity, flagged = _severity(max(harmful.values()))
        return ScoredOutcome(model=MODEL_ID, flagged=flagged, severity=severity, categories=categories,
                             flagged_categories=[key for key, score in harmful.items() if _severity(score)[1]])

    async def own():
        if cpu == "1":
            result = await score_cpu(data.text, trace, expires_at, deadline, region)
        elif cpu == "0":
            result = await asyncio.to_thread(score_own, data.text, trace, expires_at, deadline)
        else:
            raise ValueError("Invalid OSRA serving mode")
        if result.get("status") == "uncertain":
            return UncertainOutcome()
        flagged = bool(result["flagged_categories"])
        # OSRA supplies calibrated flags, not severity. Use ordinary warning severity for its alerts.
        return ScoredOutcome(**result, flagged=flagged, severity="warning" if flagged else "info")

    selected = {}
    if mode in ("bedrock", "both"):
        selected["bedrock"] = bedrock
    if mode in ("own", "both"):
        selected["own"] = own
    results = await collect_provider_results(selected, deadline=deadline)

    hybrid_second_look: bool | None = None
    if mode == "own" and not consented and _hybrid_second_look_enabled():
        own_result = results.get("own")
        if own_result is not None and own_result.verdict is not None:
            resolved_lang = own_result.verdict.language if isinstance(own_result.verdict, ScoredOutcome) else None
        else:
            from own_model_service import detect_language
            resolved_lang = detect_language(data.text)
        if _should_run_hybrid_second_look(resolved_lang):
            hybrid_second_look = True
            second_look_deadline = min(deadline, monotonic() + MAX_INFERENCE_SECONDS)
            second_look = await collect_provider_results(
                {"bedrock": lambda: bedrock(second_look_deadline)},
                deadline=second_look_deadline,
            )
            results["bedrock"] = second_look["bedrock"]

    outcomes = {}
    for provider, result in results.items():
        if result.verdict is None:
            outcome = UnavailableOutcome(reason=result.failure)
            logger.warning("staging QA provider unavailable trace_id=%s provider=%s reason=%s",
                           trace, provider, outcome.reason)
        else:
            outcome = result.verdict
            if isinstance(outcome, UncertainOutcome):
                logger.info("staging QA provider uncertain trace_id=%s provider=%s reason=%s",
                            trace, provider, outcome.reason)
            else:
                logger.info("staging QA provider scored trace_id=%s provider=%s model=%s",
                            trace, provider, outcome.model)
        outcomes[provider] = outcome
    return ProviderResponse(
        trace_id=data.trace_id,
        mode=mode,
        region=region,
        outcomes=outcomes,
        hybrid_second_look=hybrid_second_look,
    )


@router.post("/analyze/staging-qa", response_model=StagingQaResponse | ProviderResponse,
             response_model_exclude_none=True, include_in_schema=False)
async def analyze_staging_qa(request: Request) -> StagingQaResponse | ProviderResponse:
    expires_at, digests, system_prompt = _test_approval()
    consented = expires_at is None
    # FastAPI's default validation error can echo an invalid request field. Validate privately.
    body = bytearray()
    async for chunk in request.stream():
        if len(body) + len(chunk) > MAX_REQUEST_BYTES:
            raise HTTPException(status_code=413, detail="request_too_large")
        body.extend(chunk)
    try:
        data = StagingQaRequest.model_validate_json(body)
        text_bytes = data.text.encode("utf-8")
    except (ValidationError, UnicodeEncodeError):
        raise HTTPException(status_code=422, detail="invalid_request") from None
    # A caller and collector on different rollout modes must never exchange model results.
    # Only the consented mode, which never leaves our own models, takes a long text.
    if data.consented_staging != consented or (not consented and len(text_bytes) > MAX_FIXTURE_TEXT_BYTES):
        raise HTTPException(status_code=422, detail="invalid_request")
    if digests is not None and hashlib.sha256(text_bytes).hexdigest() not in digests:
        raise HTTPException(status_code=403, detail="fixture_not_approved")

    trace_id = str(data.trace_id)
    started = monotonic()
    mode = "own" if consented else os.environ.get("OSRA_STAGING_QA_ENGINE", "bedrock")
    if mode not in ("bedrock", "own", "both"):
        raise HTTPException(status_code=404, detail="not_found")
    if data.include_provider_outcomes:
        return await _provider_receipts(data, mode, expires_at, system_prompt, started)
    if mode != "bedrock":
        raise HTTPException(status_code=422, detail="provider_outcomes_required")
    deadline = started + MAX_INFERENCE_SECONDS
    try:
        categories = await asyncio.wait_for(
            asyncio.to_thread(_infer, data.text, trace_id, system_prompt, expires_at, deadline),
            timeout=MAX_INFERENCE_SECONDS,
        )
        if datetime.now(timezone.utc) >= expires_at or monotonic() >= deadline:
            raise TimeoutError
    except Exception as error:
        # The route is a fallback boundary. Provider errors may contain the request or reply.
        logger.warning(
            "staging QA model unavailable trace_id=%s model=%s region=%s latency_ms=%d failure_kind=%s",
            trace_id, MODEL_ID, REGION, (monotonic() - started) * 1000, _failure_kind(error),
        )
        raise HTTPException(status_code=502, detail="model_unavailable") from None

    severity, flagged = _severity(max(score for category, score in categories.items() if category != "safe"))
    logger.info(
        "staging QA model completed trace_id=%s model=%s region=%s latency_ms=%d",
        trace_id, MODEL_ID, REGION, (monotonic() - started) * 1000,
    )
    return StagingQaResponse(
        flagged=flagged,
        severity=severity,
        categories=categories,
        model=MODEL_ID,
        region=REGION,
        trace_id=data.trace_id,
    )
