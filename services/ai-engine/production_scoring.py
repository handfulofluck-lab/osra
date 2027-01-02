"""Production scoring with OSRA's own models only (ADR-0077, #1963).

Active only when OSRA_DEPLOYMENT_SCOPE=production. In that scope this module, not `model.py`, answers
`/analyze`, `/health` and `/health/ready`, and the staging routes are not mounted.

  * Identity (D2): one release record, pinned by SHA-256, names every archive, all six checkpoint files,
    the serving configuration and the controls. Nothing is loaded that the record does not name.
  * Approval: a second pinned file, outside the image, names that record and the image. Without it the
    engine does not serve, and no setting changes that.
  * Readiness (D3): `/health/ready` answers 503 until every route in the record has passed controls that
    the keyword rules cannot pass, and again whenever a route is lost. It is computed on every request.
  * Runtime loss (D4): a failed call answers 503 with a reason code. It never answers with rules and never
    calls another provider. Controls retry a degraded route in the background until it recovers.
  * No message text in logs, errors or health output (ADR-0033 Decision 4).
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import logging
import os
import re
import threading
from dataclasses import dataclass
from pathlib import Path
from time import monotonic
from typing import Callable, Literal, Mapping

from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field, ValidationError

from gambling_branch import BRANCH_FILE
from own_model_service import (
    MANIFEST_FILES,
    AdapterUnavailable,
    LoadedModel,
    OwnModelRegistry,
    ServingConfig,
    UncertainLanguageError,
    detect_language,
    ensure_model_dir,
    load_hf_cpu_model,
    load_serving_config,
)

RECORD_SCHEMA = "osra-ai-release.v1"
APPROVAL_SCHEMA = "osra-ai-approval.v1"
SUBJECT_SCHEMA = "osra-ai-subject.v1"
PRODUCTION_REGION = "eu-central-1"
RELEASES_DIR = Path(__file__).resolve().parent / "releases"
CONTROL_CASES = ("model_positive", "model_negative", "plain_negative")
# The API gives up after 5 s (AI_TIMEOUT_MS). Answering before that keeps the reason code.
INFERENCE_TIMEOUT_SECONDS = 4.0
CONTROL_TIMEOUT_SECONDS = 30.0
CONTROL_RETRY_SECONDS = 30.0
MAX_CONTROL_FAILURES = 3
APPROVALS = ("independent_verification", "bureau_review", "security_review", "release_authorization")
MAX_REQUEST_BYTES = 65_536
MAX_APPROVAL_BYTES = 65_536

_SHA256 = re.compile(r"[0-9a-f]{64}")
_REVIEW = re.compile(r"https://github\.com/handfulofluck-lab/osra/(?:issues|pull)/\d+#issuecomment-\d+")
_FILE_NAME = re.compile(r"[a-z0-9][a-z0-9.-]*\.json")
# Settings that belong to staging, to the legacy checkpoint or to another provider. Any of them in
# production means the task definition is wrong, so the engine refuses to become ready.
_REFUSED_PREFIXES = ("OSRA_STAGING_", "OSRA_OWN_MODEL_", "BEDROCK_", "AWS_BEARER_TOKEN_BEDROCK", "DEEPSEEK_")
_REFUSED_NAMES = ("MODEL_PATH",)

logger = logging.getLogger(__name__)
router = APIRouter()


def production_scope(env: Mapping[str, str] | None = None) -> bool:
    return (os.environ if env is None else env).get("OSRA_DEPLOYMENT_SCOPE") == "production"


class ReleaseError(RuntimeError):
    """The release cannot be served. The message is a fixed code, never file content."""


class RouteUnavailable(RuntimeError):
    def __init__(self, reason: str) -> None:
        super().__init__(reason)
        self.reason = reason


@dataclass(frozen=True)
class ModelPin:
    archive_key: str
    archive_sha256: str
    manifest: dict[str, str]


@dataclass(frozen=True)
class Release:
    release_id: str
    sha256: str
    config: ServingConfig
    models: dict[str, ModelPin]
    controls: dict[str, dict[str, str]]


def _pinned_json(directory: Path, name: object, sha256: object) -> dict:
    if not isinstance(name, str) or not _FILE_NAME.fullmatch(name):
        raise ReleaseError("release_file_name")
    if not isinstance(sha256, str) or not _SHA256.fullmatch(sha256):
        raise ReleaseError("release_file_unpinned")
    try:
        raw = (directory / name).read_bytes().replace(b"\r\n", b"\n")
    except OSError:
        raise ReleaseError("release_file_missing") from None
    if hashlib.sha256(raw).hexdigest() != sha256:
        raise ReleaseError("release_file_digest")
    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise ReleaseError("release_file_json") from None
    if not isinstance(data, dict):
        raise ReleaseError("release_file_json")
    return data


def rules_flag(text: str) -> bool:
    """The verdict the engine's keyword rules would give on their own."""
    from model import CATEGORIES, FLAG_CUTOFF, _fallback_probabilities, _rules_scores

    probs = _fallback_probabilities(_rules_scores(text)[0])
    return max(probs[name] for name in CATEGORIES if name != "safe") >= FLAG_CUTOFF


def _control_set(route: str, cases: object) -> dict[str, str]:
    if not isinstance(cases, dict) or set(cases) != set(CONTROL_CASES):
        raise ReleaseError("control_cases")
    if not all(isinstance(text, str) and text.strip() for text in cases.values()):
        raise ReleaseError("control_cases")
    if any(detect_language(text) != route for text in cases.values()):
        raise ReleaseError("control_language")
    # D5: rules must get both model cases wrong and the plain one right. Otherwise readiness could pass
    # without a model.
    if rules_flag(cases["model_positive"]) or not rules_flag(cases["model_negative"]):
        raise ReleaseError("control_rules_can_pass")
    if rules_flag(cases["plain_negative"]):
        raise ReleaseError("control_plain_negative")
    return dict(cases)


def load_release(name: str, sha256: str, directory: Path = RELEASES_DIR) -> Release:
    record = _pinned_json(directory, name, sha256)
    if record.get("schema") != RECORD_SCHEMA:
        raise ReleaseError("release_schema")
    release_id = record.get("release_id")
    if not isinstance(release_id, str) or not re.fullmatch(r"[a-z0-9][a-z0-9.-]{0,63}", release_id):
        raise ReleaseError("release_id")

    config_ref, controls_ref, models_raw = (record.get(key) for key in ("serving_config", "controls", "models"))
    if not all(isinstance(value, dict) for value in (config_ref, controls_ref, models_raw)):
        raise ReleaseError("release_fields")
    _pinned_json(directory, config_ref.get("file"), config_ref.get("sha256"))
    try:
        config = load_serving_config(directory / config_ref["file"], expected_sha256=config_ref["sha256"])
    except AdapterUnavailable:
        raise ReleaseError("serving_config") from None
    if config.hybrid_second_look_langs:
        raise ReleaseError("hybrid_refused")
    if set(models_raw) != set(config.active_tags):
        raise ReleaseError("models_do_not_match_routes")

    models: dict[str, ModelPin] = {}
    for tag, pin in models_raw.items():
        if not isinstance(pin, dict):
            raise ReleaseError("model_pin")
        key, archive_sha, manifest = (pin.get(field) for field in ("archive_key", "archive_sha256", "manifest"))
        if not isinstance(archive_sha, str) or not _SHA256.fullmatch(archive_sha):
            raise ReleaseError("model_pin")
        # The key holds the digest, so a later upload cannot replace what a rollback would fetch.
        if key != f"own-model/{tag}-{archive_sha}.tar.gz":
            raise ReleaseError("archive_key_not_immutable")
        # `sha256sum` lines. As JSON keys, names such as `tokenizer.json` make the secret scanner read their
        # digests as keys, and the scan covers every branch.
        lines = [re.fullmatch(r"([0-9a-f]{64})  (\S+)", line) for line in manifest] if isinstance(manifest, list) and all(
            isinstance(line, str) for line in manifest
        ) else []
        names = sorted(line[2] for line in lines) if all(lines) else []
        # The gambling branch is pinned like the other files, and only where the route serves the eighth class.
        allowed = [sorted(MANIFEST_FILES)]
        if "gambling" in config.labels_for_tag(tag):
            allowed.append(sorted((*MANIFEST_FILES, BRANCH_FILE)))
        if names not in allowed:
            raise ReleaseError("model_manifest")
        models[tag] = ModelPin(key, archive_sha, {line[2]: line[1] for line in lines})

    controls_raw = _pinned_json(directory, controls_ref.get("file"), controls_ref.get("sha256"))
    if set(controls_raw) != set(config.model_by_lang):
        raise ReleaseError("controls_do_not_match_routes")
    controls = {route: _control_set(route, cases) for route, cases in controls_raw.items()}
    return Release(release_id, sha256, config, models, controls)


def check_approval(raw: bytes, sha256: str, release_file: str, release: Release) -> None:
    """The pinned approval must be for this release. The deployment check compares the image it names.

    The engine cannot read GitHub, so it checks that four different reviews are named, not who wrote them.
    """
    if hashlib.sha256(raw).hexdigest() != sha256:
        raise ReleaseError("approval_digest")
    try:
        approval = json.loads(raw.decode("utf-8"))
        subject_text, reviews = approval["subject"], approval["reviews"]
        subject = json.loads(subject_text)
        subject_digest = hashlib.sha256(subject_text.encode("utf-8")).hexdigest()
        links = list(reviews.values())
        well_formed = (
            approval["schema"] == APPROVAL_SCHEMA and approval["subject_sha256"] == subject_digest
            and set(reviews) == set(APPROVALS) and all(_REVIEW.fullmatch(link) for link in links)
            and len({link.rsplit("-", 1)[1] for link in links}) == len(APPROVALS)
        )
    except (UnicodeDecodeError, json.JSONDecodeError, AttributeError, KeyError, TypeError):
        raise ReleaseError("approval_format") from None
    if not well_formed or not isinstance(subject, dict):
        raise ReleaseError("approval_format")
    expected = {
        "schema": SUBJECT_SCHEMA, "environment": "production", "region": PRODUCTION_REGION,
        "release_file": release_file, "release_sha256": release.sha256,
        "serving_config_sha256": release.config.sha256,
    }
    if any(subject.get(key) != value for key, value in expected.items()):
        raise ReleaseError("approval_for_another_release")


def fetch_approval(sha256: str) -> bytes:
    import boto3
    from botocore.exceptions import BotoCoreError, ClientError

    bucket = os.environ.get("OSRA_AI_RELEASE_BUCKET", "")
    if not bucket:
        raise ReleaseError("release_bucket")
    try:
        reply = boto3.client("s3", region_name=PRODUCTION_REGION).get_object(
            Bucket=bucket, Key=f"own-model/approvals/{sha256}.json"
        )
        return reply["Body"].read(MAX_APPROVAL_BYTES)
    except (BotoCoreError, ClientError):
        raise ReleaseError("approval_missing") from None


class PinnedRegistry(OwnModelRegistry):
    """Serves only what startup loaded. A missing model is a loss, never a second, unpinned load."""

    def get_model(self, tag: str) -> LoadedModel:
        with self._lock:
            if tag not in self._models:
                raise RouteUnavailable("model_lost")
            return self._models[tag]


def load_pinned_model(tag: str, pin: ModelPin, config: ServingConfig) -> LoadedModel:
    bucket = os.environ.get("OSRA_AI_RELEASE_BUCKET", "")
    if not bucket:
        raise ReleaseError("release_bucket")
    model_dir = ensure_model_dir(
        tag, s3_bucket=bucket, s3_key=pin.archive_key, archive_sha256=pin.archive_sha256,
        s3_region=PRODUCTION_REGION,
    )
    return load_hf_cpu_model(
        tag,
        model_dir,
        max_len=config.max_len,
        labels=config.labels_for_tag(tag),
        expected_manifest=pin.manifest,
    )


class ProductionScorer:
    """The state of every route in one release. Both health answers read it on each request."""

    def __init__(
        self, load_model: Callable[[str, ModelPin, ServingConfig], LoadedModel] = load_pinned_model,
        load_approval: Callable[[str], bytes] = fetch_approval,
    ) -> None:
        self._load_model = load_model
        self._load_approval = load_approval
        self._lock = threading.Lock()
        self._registry: PinnedRegistry | None = None
        self.release: Release | None = None
        self._passed = False
        self._failure: str | None = None
        self._degraded: dict[str, str] = {}
        self._control_failures: dict[str, int] = {}
        # Results can finish in another order than their calls began. Every failure and recovery gets the
        # next number, and a call notes the number when it begins, so an older result cannot undo a newer one.
        self._events = 0
        self._last_failure: dict[str, int] = {}
        self._last_recovery: dict[str, int] = {}

    # --- startup -----------------------------------------------------------------------------

    def start(self, directory: Path = RELEASES_DIR, *, serving: bool = True) -> None:
        """Verify, load and prove every route. Any failure leaves the process permanently not ready.

        `serving=False` is for `prove` alone, which has no way to receive a message.
        """
        try:
            for name in os.environ:
                if name in _REFUSED_NAMES or name.startswith(_REFUSED_PREFIXES):
                    raise ReleaseError("refused_setting")
            region = os.environ.get("AWS_REGION", PRODUCTION_REGION)
            if region != PRODUCTION_REGION:
                raise ReleaseError("region")
            release = load_release(
                os.environ.get("OSRA_AI_RELEASE", ""), os.environ.get("OSRA_AI_RELEASE_SHA256", ""), directory
            )
            if serving:
                approval_sha = os.environ.get("OSRA_AI_APPROVAL_SHA256", "")
                if not _SHA256.fullmatch(approval_sha):
                    raise ReleaseError("release_not_approved")
                check_approval(
                    self._load_approval(approval_sha), approval_sha, os.environ["OSRA_AI_RELEASE"], release
                )
            models = {tag: self._load_model(tag, pin, release.config) for tag, pin in release.models.items()}
            with self._lock:
                self.release = release
                self._registry = PinnedRegistry(config=release.config, models=models)
            for route in release.config.model_by_lang:
                self.run_control(route)
        except Exception as error:
            reason = str(error) if isinstance(error, (ReleaseError, RouteUnavailable)) else "model_load"
            with self._lock:
                self._failure = reason
            logger.error("production AI release not ready reason=%s error=%s", reason, type(error).__name__)
            return
        with self._lock:
            self._passed = True
        logger.info("production AI release ready release=%s routes=%s", release.release_id,
                    ",".join(sorted(release.config.model_by_lang)))

    # --- health ------------------------------------------------------------------------------

    def alive(self) -> bool:
        with self._lock:
            return self._alive_locked()

    def _alive_locked(self) -> bool:
        if self._failure is not None:
            return False
        if self._registry is None or self.release is None:
            return True  # still starting
        loaded = self._registry.loaded_summary()
        if any(loaded.get(tag) != pin.manifest["model.safetensors"] for tag, pin in self.release.models.items()):
            return False
        return all(count < MAX_CONTROL_FAILURES for count in self._control_failures.values())

    def status(self) -> dict:
        """Content-free state of every route, read now and never cached (D3 invariant)."""
        with self._lock:
            release = self.release
            return {
                "ok": self._passed and self._alive_locked(),
                "release": release.release_id if release else None,
                "serving_config_sha256": release.config.sha256 if release else None,
                "routes": {} if release is None else {
                    route: self._degraded.get(route, "ok") for route in sorted(release.config.model_by_lang)
                },
            }

    # --- scoring -----------------------------------------------------------------------------

    def score(self, text: str) -> dict:
        with self._lock:
            registry, release = self._registry, self.release
        if registry is None or release is None:
            raise RouteUnavailable("not_ready")
        route = detect_language(text)
        if route is not None and route not in release.config.model_by_lang:
            raise RouteUnavailable("route_not_served")
        try:
            language, model, probs, flagged, config_sha = registry.score(text, route)
        except (UncertainLanguageError, RouteUnavailable):
            raise
        except Exception:
            raise RouteUnavailable("inference_error") from None
        # A verdict is attributed only to the exact model the record names for this language.
        pin = release.models[release.config.model_by_lang[language]]
        if model.tag != release.config.model_by_lang[language] or model.model_sha256 != pin.manifest["model.safetensors"]:
            raise RouteUnavailable("identity_mismatch")
        # The checkpoint supplies calibrated flags, not a severity. A flag is an ordinary warning, as on
        # the staging path (`staging_qa.py`); the API's own rules can still raise it.
        labels = release.config.labels_for_tag(model.tag)
        return {
            "categories": {**{label: round(probs[label], 6) for label in labels},
                           "safe": round(max(0.0, 1.0 - max(probs.values())), 6)},
            "flagged_categories": list(flagged),
            "severity": "warning" if flagged else "info",
            "flagged": bool(flagged),
            "model_version": f"osra-own-{model.tag}@{pin.archive_sha256}",
            "serving_config_sha256": config_sha,
            "release": release.release_id,
            "language": language,
            "path": "own",
        }

    def begin(self) -> int:
        """Call before scoring, and pass the value on with the result."""
        with self._lock:
            return self._events

    def failed(self, route: str, reason: str) -> None:
        if self.release is None or route not in self.release.config.model_by_lang:
            return
        with self._lock:
            self._events += 1
            self._last_failure[route] = self._events
            self._degraded[route] = reason

    def succeeded(self, route: str, began: int) -> None:
        with self._lock:
            if self._last_failure.get(route, 0) > began:
                return  # the route failed after this call began, so this success proves nothing about now
            was = self._degraded.pop(route, None)
            self._control_failures.pop(route, None)
            if was is not None:
                self._events += 1
                self._last_recovery[route] = self._events
            release = self.release
        if was is not None and release is not None:
            tag = release.config.model_by_lang[route]
            logger.info("production AI route recovered route=%s tag=%s sha256=%s", route, tag,
                        release.models[tag].archive_sha256)

    # --- controls ----------------------------------------------------------------------------

    def run_control(self, route: str) -> None:
        """Prove a route on its three synthetic cases. Raises when any of them is wrong."""
        assert self.release is not None
        for case, text in self.release.controls[route].items():
            result = self.score(text)
            if result["language"] != route or result["flagged"] != (case == "model_positive"):
                logger.error("production AI control failed route=%s case=%s", route, case)
                raise RouteUnavailable("control_failed")

    def degraded_routes(self) -> list[str]:
        with self._lock:
            return sorted(self._degraded) if self._passed else []

    def control_failed(self, route: str, began: int) -> None:
        with self._lock:
            # Counts once per control, also while live calls keep failing. A control from before a recovery
            # belongs to an outage that is over.
            if route not in self._degraded or self._last_recovery.get(route, 0) > began:
                return
            self._control_failures[route] = self._control_failures.get(route, 0) + 1
            count = self._control_failures[route]
        logger.warning("production AI recovery control failed route=%s count=%d", route, count)


scorer = ProductionScorer()


def prove(target: ProductionScorer | None = None, directory: Path = RELEASES_DIR) -> int:
    """Run a release that is not approved yet on its own synthetic controls, and print the evidence.

    `python -m production_scoring` in a one-off task. It uses the code, models and controls that serving
    uses, opens no port and reads no input, so no family's message can reach an unapproved release.
    """
    target = target or ProductionScorer()
    target.start(directory, serving=False)
    cases = []
    if target.release is not None and target.status()["ok"]:
        for route, texts in target.release.controls.items():
            labels = target.release.config.labels_for_tag(target.release.config.model_by_lang[route])
            for case, text in texts.items():
                started = monotonic()
                result = target.score(text)
                cases.append({
                    "route": route, "case": case, "flagged": result["flagged"],
                    "top_score": max(result["categories"][label] for label in labels),
                    "model_version": result["model_version"], "latency_ms": round((monotonic() - started) * 1000),
                })
    status = target.status()
    print(json.dumps({"proof": status, "record_sha256": os.environ.get("OSRA_AI_RELEASE_SHA256"),
                      "failure": target._failure, "cases": cases}))
    return 0 if status["ok"] else 1


async def retry_degraded_routes(target: ProductionScorer) -> None:
    for route in target.degraded_routes():
        began = target.begin()
        try:
            await asyncio.wait_for(asyncio.to_thread(target.run_control, route), CONTROL_TIMEOUT_SECONDS)
        except Exception:
            target.control_failed(route, began)
        else:
            target.succeeded(route, began)


async def run_production(target: ProductionScorer) -> None:
    """Start in the background, so the process can say why it is not ready, then keep recovering routes."""
    await asyncio.to_thread(target.start)
    while True:
        await asyncio.sleep(CONTROL_RETRY_SECONDS)
        await retry_degraded_routes(target)


class ProductionAnalyzeRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    text: str = Field(min_length=1)
    context: Literal["message", "search", "web", "chatbot", "bio"] = "message"
    child_age: int | None = None


class ProductionAnalyzeResponse(BaseModel):
    # `model_version` is part of the existing `/analyze` contract.
    model_config = ConfigDict(protected_namespaces=())

    categories: dict[str, float]
    flagged_categories: list[str]
    severity: Literal["info", "warning"]
    flagged: bool
    model_version: str
    serving_config_sha256: str
    release: str
    language: str
    path: Literal["own"]


def _unavailable(reason: str, route: str | None = None) -> JSONResponse:
    # The API clears a degraded language only on a success for that language (D4), so it needs the route.
    return JSONResponse(status_code=503, content={"detail": "model_unavailable", "reason": reason, "route": route})


@router.post("/analyze", response_model=ProductionAnalyzeResponse)
async def analyze(request: Request):
    body = bytearray()
    async for chunk in request.stream():
        if len(body) + len(chunk) > MAX_REQUEST_BYTES:
            raise HTTPException(status_code=413, detail="request_too_large")
        body.extend(chunk)
    try:
        text = ProductionAnalyzeRequest.model_validate_json(bytes(body)).text
        text.encode("utf-8")
    except (ValidationError, UnicodeEncodeError):
        # The framework's own validation error can echo the message.
        raise HTTPException(status_code=422, detail="invalid_request") from None
    if not text.strip():
        raise HTTPException(status_code=422, detail="invalid_request")
    if not scorer.status()["ok"]:
        return _unavailable("not_ready")

    started = monotonic()
    began = scorer.begin()
    route = detect_language(text) or "en"  # undetermined Latin text is served by `en`
    try:
        result = await asyncio.wait_for(asyncio.to_thread(scorer.score, text), INFERENCE_TIMEOUT_SECONDS)
    except UncertainLanguageError:
        # Digits, emoji or a script OSRA has no route for. No model was expected to answer.
        return _unavailable("language_not_determined")
    except Exception as error:
        reason = (error.reason if isinstance(error, RouteUnavailable)
                  else "timeout" if isinstance(error, TimeoutError) else "inference_error")
        if reason != "route_not_served":
            scorer.failed(route, reason)
        logger.warning("production AI unavailable route=%s reason=%s latency_ms=%d", route, reason,
                       (monotonic() - started) * 1000)
        return _unavailable(reason, route)
    scorer.succeeded(result["language"], began)
    return result


@router.get("/health")
def health() -> JSONResponse:
    alive = scorer.alive()
    return JSONResponse(status_code=200 if alive else 503, content={"ok": alive})


@router.get("/health/ready")
def ready() -> JSONResponse:
    status = scorer.status()
    return JSONResponse(status_code=200 if status["ok"] else 503, content=status)


if __name__ == "__main__":
    raise SystemExit(prove())
