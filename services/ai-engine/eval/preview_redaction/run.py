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
import re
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

# Name: file, digest, pairs. "dates" was written after the first run, so a fix for one missed row is not taken for a
# general improvement. The two sets are run and reported apart.
SETS = {
    "pairs": ("fixtures.json", "f89e7f251fba2aa3982b8b44105f085615af5f8d8f0600672cf01e19febc78aa", 22),
    "dates": ("dates.json", "742cd243ae86ae97c308ef2d6ca8e1a29a5bcac08c5474341a5ca139df4726f8", 12),
}
LABELS = {"grooming", "self_harm", "safe", "disputed"}
URGENCY = ("info", "warning", "critical")


def load_fixtures(name: str = "pairs", folder: Path = Path(__file__).parent) -> list[dict]:
    file, expected_sha256, pairs = SETS[name]
    raw = (folder / file).read_bytes().replace(b"\r\n", b"\n")
    found = hashlib.sha256(raw).hexdigest()
    if found != expected_sha256:
        raise SystemExit(f"fixture digest mismatch: expected {expected_sha256}, found {found}")
    fixtures = json.loads(raw.decode("utf-8"))
    if len(fixtures) != pairs or len({item["id"] for item in fixtures}) != pairs:
        raise SystemExit(f"expected {pairs} different pairs")
    return fixtures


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
    if base["detected_lang"] != lang or resolved != lang:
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


def change(row: dict) -> dict | None:
    """What removal did to an alert's categories and severity. `less_urgent` includes an alert that is gone."""
    a, b = row["original"], row["redacted"]
    if "inconclusive" in (a["judged"], b["judged"]):
        return None  # no reliable verdict to compare; an unstable one still carries its first severity
    if set(a["flagged_categories"]) == set(b["flagged_categories"]) and a["severity"] == b["severity"]:
        return None
    return {
        "id": row["id"],
        "judged": [a["judged"], b["judged"]],
        "categories": [a["flagged_categories"], b["flagged_categories"]],
        "severity": [a["severity"], b["severity"]],
        "less_urgent": URGENCY.index(b["severity"]) < URGENCY.index(a["severity"]),
    }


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
        "changes": [c for c in map(change, rows) if c],
        "inconclusive": [r["id"] for r in rows if "inconclusive" in (r["original"]["judged"], r["redacted"]["judged"])],
        "disputed": [r["id"] for r in rows if r["label"] == "disputed"],
    }


def pins(config: ServingConfig) -> dict:
    return {
        "config_sha256": config.sha256,
        "model_by_lang": {k: config.model_by_lang[k] for k in ("en", "ar")},
        "cutoffs": {k: config.thresholds[k] for k in ("en", "ar")},
    }


def checked_digest(value: object) -> str:
    if not isinstance(value, str) or not re.fullmatch(r"sha256:[0-9a-f]{64}", value):
        raise SystemExit("the image digest is missing or malformed")
    return value


def image_digest(env: Mapping[str, str] | None = None) -> str:
    """The manifest digest of the image this task runs, as the platform reports it. No digest, no run."""
    uri = (os.environ if env is None else env).get("ECS_CONTAINER_METADATA_URI_V4")
    if not uri:
        raise SystemExit("the platform gives no image digest here; this is not a task")
    with urllib.request.urlopen(uri, timeout=5) as answer:  # the platform's own address inside the task
        return checked_digest(json.loads(answer.read()).get("ImageID"))


def evaluate(registry: OwnModelRegistry, reread: Callable[[], ServingConfig], name: str = "pairs") -> tuple[list[dict], dict]:
    fixtures = load_fixtures(name)
    config = registry.get_config()
    before = pins(config)
    models_before = registry.preload_models(sorted({config.model_by_lang["en"], config.model_by_lang["ar"]}))
    rows = run_pairs(registry, fixtures)
    after = pins(reread())
    models_after = registry.loaded_summary()
    if before != after or models_before != models_after:
        raise SystemExit("the serving configuration or a model changed during the run")
    summary = {
        "set": name,
        "fixtures_sha256": SETS[name][1],
        "before": {**before, "models": models_before},
        "after": {**after, "models": models_after},
        **summarise(rows),
    }
    return rows, summary


def run_with_engine_settings(
    expected_image: str, make_registry: Callable[[], OwnModelRegistry] = OwnModelRegistry, name: str = "pairs"
) -> int:
    # Without these the engine falls back to a file in the repository, which may not be what is being served.
    for setting in ("OSRA_OWN_MODEL_SERVING_CONFIG", "OSRA_OWN_MODEL_SERVING_CONFIG_SHA256"):
        if not os.environ.get(setting):
            raise SystemExit(f"{setting} is not set; this is not the engine's own environment")
    if image_digest() != checked_digest(expected_image):
        raise SystemExit("this task does not run the image that was read back from staging")
    rows, summary = evaluate(make_registry(), reread=lambda: make_registry().get_config(), name=name)
    if image_digest() != expected_image:
        raise SystemExit("the image digest changed during the run")
    for row in rows:
        print("PREVIEW_EVAL_ROW " + json.dumps(row, sort_keys=True), flush=True)
    print("PREVIEW_EVAL_SUMMARY " + json.dumps({"image": expected_image, **summary}, sort_keys=True), flush=True)
    return 0


def main(argv: list[str] | None = None, loader: Callable[..., LoadedModel] = load_hf_cpu_model) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--engine-settings", action="store_true")
    parser.add_argument("--set", choices=sorted(SETS), default="pairs")
    parser.add_argument("--image", help="sha256:..., the imageDigest of the running engine task")
    parser.add_argument("--config", type=Path)
    parser.add_argument("--config-sha256")
    parser.add_argument("--manifests", type=Path, help='{"v9b": {"model.safetensors": "<sha256>", ...}, ...}')
    parser.add_argument("--models-dir", type=Path)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args(argv)
    local = [args.config, args.config_sha256, args.manifests, args.models_dir, args.out]
    if args.engine_settings:
        if args.image is None or any(value is not None for value in local):
            parser.error("--engine-settings needs --image and takes no other option")
        return run_with_engine_settings(args.image, name=args.set)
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
    rows, summary = evaluate(OwnModelRegistry(config=config, models=models), reread=read, name=args.set)
    args.out.mkdir(parents=True)
    with open(args.out / "rows.jsonl", "w", encoding="utf-8", newline="\n") as handle:
        for row in rows:
            handle.write(json.dumps(row, sort_keys=True) + "\n")
    (args.out / "summary.json").write_text(json.dumps(summary, indent=1) + "\n", encoding="utf-8")
    print(json.dumps(summary, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
