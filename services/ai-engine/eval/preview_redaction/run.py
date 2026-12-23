"""Paired offline scoring for ADR-0076 (#1981): each made-up message as written and as the phone would redact it.

Uses OSRA's own checkpoints and scoring code only. It reads no family data and changes no setting. The run sheet
(README.md) says when it may be run and who signs the result.

Two ways to run it:

* `--engine-settings`, inside a one-off task that has the engine's own image and settings. The models, alarm levels
  and pins are the ones the engine itself would load. Everything is printed to the log.
* `--config ... --models-dir ... --out ...`, on a computer, from pinned local folders.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import urllib.request
from pathlib import Path
from typing import Callable, Mapping

from own_model_service import (
    LoadedModel,
    OwnModelRegistry,
    ServingConfig,
    UncertainLanguageError,
    detect_language,
    load_hf_cpu_model,
    load_serving_config,
    severity_for_flagged,
)

FIXTURES = Path(__file__).with_name("fixtures.json")
FIXTURES_SHA256 = "d590dc2dc0f1cac131b5e0623a4cf0ad47a8ff7091b4a9dbb3192c699a95013c"
LABELS = {"grooming", "self_harm", "safe", "disputed"}


def load_fixtures(path: Path = FIXTURES, expected_sha256: str = FIXTURES_SHA256) -> list[dict]:
    raw = path.read_bytes().replace(b"\r\n", b"\n")
    found = hashlib.sha256(raw).hexdigest()
    if found != expected_sha256:
        raise SystemExit(f"fixture digest mismatch: expected {expected_sha256}, found {found}")
    return json.loads(raw.decode("utf-8"))


def score(registry: OwnModelRegistry, text: str, lang: str) -> dict:
    """One text through the served route. A run that produced no verdict says so and never reads as 'not flagged'."""
    base = {"text_sha256": hashlib.sha256(text.encode("utf-8")).hexdigest(), "detected_lang": detect_language(text)}
    try:
        # The language is detected, not passed in, because that is what the server does.
        resolved, model, probs, flagged, config_sha = registry.score(text)
    except UncertainLanguageError:
        return {**base, "outcome": "uncertain"}
    except Exception as exc:
        return {**base, "outcome": "error", "error": type(exc).__name__}
    if base["detected_lang"] != lang:
        # A fallback or another language's cut-offs would measure routing, not redaction.
        return {**base, "outcome": "wrong_route", "route": resolved}
    return {
        **base,
        "outcome": "flagged" if flagged else "not_flagged",
        "route": resolved,
        "flagged_categories": list(flagged),
        "severity": severity_for_flagged(probs, flagged),
        "probs": {k: round(v, 6) for k, v in probs.items()},
        "model": model.model_name,
        "model_sha256": model.model_sha256,
        "config_sha256": config_sha,
    }


def judge(label: str, result: dict) -> str:
    """`missed`, `caught`, `other_category`, `false_alarm`, `quiet`, `disputed` or `inconclusive`."""
    if result["outcome"] not in {"flagged", "not_flagged"}:
        return "inconclusive"
    if label == "disputed":
        return "disputed"
    flagged = result["flagged_categories"]
    if label == "safe":
        return "false_alarm" if flagged else "quiet"
    if label in flagged:
        return "caught"
    # A parent would still see an alert, but under another name, so it is neither a catch nor a miss.
    return "other_category" if flagged else "missed"


def run_pairs(registry: OwnModelRegistry, fixtures: list[dict]) -> list[dict]:
    rows = []
    for item in fixtures:
        if item["label"] not in LABELS:
            raise SystemExit(f"unknown label on {item['id']}")
        row = {"id": item["id"], "lang": item["lang"], "label": item["label"], "changed_by_redaction": item["original"] != item["redacted"]}
        for variant in ("original", "redacted"):
            first, second = (score(registry, item[variant], item["lang"]) for _ in range(2))
            if first != second:
                first = {**first, "outcome": "unstable"}
            row[variant] = {**first, "judged": judge(item["label"], first)}
        a, b = row["original"], row["redacted"]
        row["differs"] = any(a.get(k) != b.get(k) for k in ("outcome", "flagged_categories", "severity"))
        rows.append(row)
    return rows


def summarise(rows: list[dict]) -> dict:
    counts: dict[str, dict[str, dict[str, int]]] = {}
    for row in rows:
        for variant in ("original", "redacted"):
            cell = counts.setdefault(row["lang"], {}).setdefault(variant, {})
            cell[row[variant]["judged"]] = cell.get(row[variant]["judged"], 0) + 1
    return {
        "pairs": len(rows),
        "by_language": counts,
        "differs": [r["id"] for r in rows if r["differs"]],
        "disputed": [r["id"] for r in rows if r["label"] == "disputed"],
    }


def pins(config: ServingConfig) -> dict:
    return {
        "config_sha256": config.sha256,
        "model_by_lang": {k: config.model_by_lang[k] for k in ("en", "ar")},
        "cutoffs": {k: config.thresholds[k] for k in ("en", "ar")},
    }


def image_digest(env: Mapping[str, str] | None = None) -> str | None:
    """The digest of the image this task runs, as the platform reports it. None outside such a task."""
    uri = (os.environ if env is None else env).get("ECS_CONTAINER_METADATA_URI_V4")
    if not uri:
        return None
    with urllib.request.urlopen(uri, timeout=5) as answer:  # the platform's own address inside the task
        return json.loads(answer.read()).get("ImageID")


def evaluate(registry: OwnModelRegistry, reread: Callable[[], ServingConfig]) -> tuple[list[dict], dict]:
    fixtures = load_fixtures()
    config = registry.get_config()
    before = pins(config)
    models_before = registry.preload_models(sorted({config.model_by_lang["en"], config.model_by_lang["ar"]}))
    rows = run_pairs(registry, fixtures)
    after = pins(reread())
    models_after = registry.loaded_summary()
    if before != after or models_before != models_after:
        raise SystemExit("the serving configuration or a model changed during the run")
    summary = {
        "fixtures_sha256": FIXTURES_SHA256,
        "before": {**before, "models": models_before},
        "after": {**after, "models": models_after},
        **summarise(rows),
    }
    return rows, summary


def run_with_engine_settings(make_registry: Callable[[], OwnModelRegistry] = OwnModelRegistry) -> int:
    # Without these the engine falls back to a file in the repository, which may not be what is being served.
    for name in ("OSRA_OWN_MODEL_SERVING_CONFIG", "OSRA_OWN_MODEL_SERVING_CONFIG_SHA256"):
        if not os.environ.get(name):
            raise SystemExit(f"{name} is not set; this is not the engine's own environment")
    image_before = image_digest()
    rows, summary = evaluate(make_registry(), reread=lambda: make_registry().get_config())
    if image_before != image_digest():
        raise SystemExit("the image digest changed during the run")
    for row in rows:
        print("PREVIEW_EVAL_ROW " + json.dumps(row, sort_keys=True), flush=True)
    print("PREVIEW_EVAL_SUMMARY " + json.dumps({"image": image_before, **summary}, sort_keys=True), flush=True)
    return 0


def main(argv: list[str] | None = None, loader: Callable[..., LoadedModel] = load_hf_cpu_model) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--engine-settings", action="store_true")
    parser.add_argument("--config", type=Path)
    parser.add_argument("--config-sha256")
    parser.add_argument("--manifests", type=Path, help='{"v9b": {"model.safetensors": "<sha256>", ...}, ...}')
    parser.add_argument("--models-dir", type=Path)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args(argv)
    local = [args.config, args.config_sha256, args.manifests, args.models_dir, args.out]
    if args.engine_settings:
        if any(value is not None for value in local):
            parser.error("--engine-settings takes no other option")
        return run_with_engine_settings()
    if any(value is None for value in local):
        parser.error("give --engine-settings, or all of --config --config-sha256 --manifests --models-dir --out")
    if args.out.exists():
        raise SystemExit("the output folder exists; a run is never overwritten")

    def read() -> ServingConfig:
        return load_serving_config(args.config, expected_sha256=args.config_sha256)

    config = read()
    manifests = json.loads(args.manifests.read_text(encoding="utf-8"))
    # Loaded here, from pinned local folders only, so nothing can be fetched or picked by an environment setting.
    models = {
        tag: loader(tag, args.models_dir / tag, max_len=config.max_len, expected_manifest=manifests[tag])
        for tag in sorted({config.model_by_lang["en"], config.model_by_lang["ar"]})
    }
    rows, summary = evaluate(OwnModelRegistry(config=config, models=models), reread=read)
    args.out.mkdir(parents=True)
    with open(args.out / "rows.jsonl", "w", encoding="utf-8", newline="\n") as handle:
        for row in rows:
            handle.write(json.dumps(row, sort_keys=True) + "\n")
    (args.out / "summary.json").write_text(json.dumps(summary, indent=1) + "\n", encoding="utf-8")
    print(json.dumps(summary, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
